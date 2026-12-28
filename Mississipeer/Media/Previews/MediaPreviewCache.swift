import CryptoKit
import Foundation
import ImageIO

struct MediaPreviewState: Sendable {
    var enabledLibraryIDs: Set<UUID> = []
    var readyKeys: [UUID: String] = [:]
    var cacheEpoch = 0
    var isGenerating = false
    var errorMessage: String?
}

/// Owns disposable preview images only. It never writes media, playback data,
/// sync configuration, or anything in a watched/shared library folder.
actor MediaPreviewCache {
    private struct Bundle: Codable {
        var version: Int
        var key: String
        var frames: [VideoPreviewFrame]
    }

    private let directory: URL
    private let access: SecurityScopedLibraryAccess
    private let generator: any VideoPreviewGenerating
    private let preferences: UserDefaults?
    private let fileUseLeases: SelectiveFileUseLeaseRegistry
    private let maximumCacheBytes: Int
    private let preferenceKey = "videoPreviewEnabledLibraryIDs"
    private var state: MediaPreviewState
    private var libraries: [UUID: Library] = [:]
    private var items: [UUID: MediaItem] = [:]
    private var attemptedKeys: Set<String> = []
    private var suppressedKeys: Set<String> = []
    private var generation = 0
    private var worker: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<MediaPreviewState>.Continuation] = [:]

    init(
        directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mississipeer/VideoPreviews-v1", isDirectory: true),
        access: SecurityScopedLibraryAccess,
        generator: any VideoPreviewGenerating = AVFoundationVideoPreviewGenerator(),
        preferences: UserDefaults? = .standard,
        fileUseLeases: SelectiveFileUseLeaseRegistry = .shared,
        maximumCacheBytes: Int = VideoPreviewPolicy.maximumCacheBytes
    ) {
        self.directory = directory
        self.access = access
        self.generator = generator
        self.preferences = preferences
        self.fileUseLeases = fileUseLeases
        self.maximumCacheBytes = maximumCacheBytes
        self.state = MediaPreviewState(enabledLibraryIDs: Set(
            (preferences?.stringArray(forKey: preferenceKey) ?? []).compactMap(UUID.init(uuidString:))
        ))
    }

    func currentState() -> MediaPreviewState { state }

    func updates() -> AsyncStream<MediaPreviewState> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    func updateCatalogue(libraries: [Library], items: [MediaItem]) {
        self.libraries = Dictionary(uniqueKeysWithValues: libraries.map { ($0.id, $0) })
        self.items = Dictionary(uniqueKeysWithValues: items.filter {
            $0.source != .demo && $0.playbackKind == .video && $0.isAvailableLocally && $0.localURL?.isFileURL == true
        }.map { ($0.id, $0) })
        state.readyKeys = state.readyKeys.filter { id, key in
            guard let item = self.items[id], isEnabled(item) else { return false }
            return Self.key(for: item) == key
        }
        // Each key is a hash, so none is made while there is nothing to forget.
        if !attemptedKeys.isEmpty || !suppressedKeys.isEmpty {
            let currentKeys = Set(self.items.values.map(Self.key))
            attemptedKeys.formIntersection(currentKeys)
            suppressedKeys.formIntersection(currentKeys)
        }
        discoverCachedPreviews()
        schedule()
        publish()
    }

    func setEnabled(_ enabled: Bool, libraryID: UUID) {
        guard libraries[libraryID]?.source != .demo, libraries[libraryID] != nil else { return }
        if enabled { state.enabledLibraryIDs.insert(libraryID) }
        else { state.enabledLibraryIDs.remove(libraryID) }
        preferences?.set(state.enabledLibraryIDs.map(\.uuidString).sorted(), forKey: preferenceKey)
        cancelWorker()
        attemptedKeys.removeAll()
        if enabled {
            for item in items.values where item.libraryID == libraryID {
                suppressedKeys.remove(Self.key(for: item))
            }
        }
        state.readyKeys = state.readyKeys.filter { id, _ in
            items[id].map(isEnabled) ?? false
        }
        state.errorMessage = nil
        discoverCachedPreviews()
        schedule()
        publish()
    }

    func clearCache() {
        cancelWorker()
        state.cacheEpoch += 1
        state.readyKeys.removeAll()
        attemptedKeys.removeAll()
        // Do not immediately refill a cache the user just cleared. Explicit
        // preview requests or re-enabling a folder can generate it again.
        suppressedKeys = Set(items.values.map(Self.key))
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            state.errorMessage = nil
        } catch {
            state.errorMessage = "The video preview cache could not be cleared."
        }
        publish()
    }

    func cachedFrames(for item: MediaItem) -> [VideoPreviewFrame] {
        guard isEnabled(item), state.readyKeys[item.id] == Self.key(for: item) else { return [] }
        do {
            let frames = try read(key: Self.key(for: item)).frames
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: URL(for: Self.key(for: item)).path)
            return frames
        } catch {
            state.readyKeys.removeValue(forKey: item.id)
            publish()
            return []
        }
    }

    func requestPreview(for itemID: UUID) {
        guard let item = items[itemID], isEnabled(item) else { return }
        let key = Self.key(for: item)
        suppressedKeys.remove(key)
        attemptedKeys.remove(key)
        if (try? read(key: key)) == nil { state.readyKeys.removeValue(forKey: itemID) }
        schedule()
        publish()
    }

    private func discoverCachedPreviews() {
        for item in items.values where isEnabled(item) {
            let key = Self.key(for: item)
            if state.readyKeys[item.id] == nil, !suppressedKeys.contains(key), (try? read(key: key)) != nil {
                state.readyKeys[item.id] = key
            }
        }
    }

    private func isEnabled(_ item: MediaItem) -> Bool {
        item.libraryID.map { state.enabledLibraryIDs.contains($0) } ?? false
    }

    private func nextItem() -> MediaItem? {
        guard !state.enabledLibraryIDs.isEmpty else { return nil }
        return items.values.filter(isEnabled).sorted { $0.id.uuidString < $1.id.uuidString }.first {
            let key = Self.key(for: $0)
            return state.readyKeys[$0.id] != key
                && !attemptedKeys.contains(key) && !suppressedKeys.contains(key)
        }
    }

    private func schedule() {
        guard worker == nil, nextItem() != nil else { return }
        let currentGeneration = generation
        state.isGenerating = true
        worker = Task { await self.processQueue(generation: currentGeneration) }
    }

    private func processQueue(generation expectedGeneration: Int) async {
        defer {
            worker = nil
            state.isGenerating = false
            schedule()
            publish()
        }
        while generation == expectedGeneration, !Task.isCancelled, let item = nextItem() {
            let key = Self.key(for: item)
            attemptedKeys.insert(key)
            do {
                let frames = try await generate(item)
                guard generation == expectedGeneration, !Task.isCancelled else { return }
                guard let current = items[item.id], Self.key(for: current) == key, isEnabled(current) else { continue }
                let data = try JSONEncoder().encode(Bundle(version: 1, key: key, frames: frames))
                guard data.count <= VideoPreviewPolicy.maximumBundleBytes, data.count <= maximumCacheBytes else {
                    throw VideoPreviewError.invalidCache
                }
                try validate(frames)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try trimCache(keeping: key, incomingBytes: data.count)
                try data.write(to: URL(for: key), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: URL(for: key).path)
                state.readyKeys[item.id] = key
                publish()
            } catch {
                guard generation == expectedGeneration, !Task.isCancelled else { return }
                // A per-file failure leaves the movie and library untouched.
                state.errorMessage = "Some video previews could not be generated. You can retry from the media row."
                publish()
            }
        }
    }

    private func generate(_ item: MediaItem) async throws -> [VideoPreviewFrame] {
        guard let libraryID = item.libraryID, let library = libraries[libraryID], let file = item.localURL else {
            throw VideoPreviewError.unavailable
        }
        let fileUseLease = await fileUseLeases.acquire(
            libraryID: libraryID,
            relativePath: item.relativePath,
            kind: .videoPreviewGeneration
        )
        defer { fileUseLease.release() }
        let root = try await access.acquire(libraryID: libraryID)
        do {
            guard file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else {
                throw VideoPreviewError.unavailable
            }
            try checkSource(file, item: item)
            let frames = try await generator.frames(for: file)
            try Task.checkCancellation()
            try checkSource(file, item: item)
            await access.release(libraryID: library.id)
            return frames
        } catch {
            await access.release(libraryID: library.id)
            throw error
        }
    }

    private func checkSource(_ file: URL, item: MediaItem) throws {
        var verificationURL = file
        verificationURL.removeAllCachedResourceValues()
        let values = try verificationURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? 0) == item.fileSize,
              item.fileModificationDate == nil || values.contentModificationDate == item.fileModificationDate else {
            throw VideoPreviewError.unavailable
        }
    }

    private func read(key: String) throws -> Bundle {
        let file = URL(for: key)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= VideoPreviewPolicy.maximumBundleBytes else { throw VideoPreviewError.invalidCache }
        let bundle = try JSONDecoder().decode(Bundle.self, from: Data(contentsOf: file))
        guard bundle.version == 1, bundle.key == key else { throw VideoPreviewError.invalidCache }
        try validate(bundle.frames)
        return bundle
    }

    private func validate(_ frames: [VideoPreviewFrame]) throws {
        guard frames.map(\.percent) == VideoPreviewPolicy.percentages else { throw VideoPreviewError.invalidCache }
        for frame in frames {
            guard frame.seconds.isFinite, frame.seconds > 0,
                  !frame.jpeg.isEmpty, frame.jpeg.count <= VideoPreviewPolicy.maximumFrameBytes,
                  let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0,
                  max(width, height) <= VideoPreviewPolicy.maximumDimension else {
                throw VideoPreviewError.invalidCache
            }
        }
    }

    private func trimCache(keeping key: String, incomingBytes: Int) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
            .filter { $0.pathExtension == "json" }
        let entries = try files.map { file -> (URL, Int, Date) in
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = entries.filter { $0.0 != URL(for: key) }.reduce(incomingBytes) { $0 + $1.1 }
        for (file, size, _) in entries where total > maximumCacheBytes && file != URL(for: key) {
            try FileManager.default.removeItem(at: file)
            total -= size
            let removedKey = file.deletingPathExtension().lastPathComponent
            state.readyKeys = state.readyKeys.filter { $0.value != removedKey }
            // Avoid a generation/eviction loop when the library exceeds budget.
            suppressedKeys.insert(removedKey)
        }
    }

    private func URL(for key: String) -> URL { directory.appendingPathComponent(key + ".json") }

    private static func key(for item: MediaItem) -> String {
        let signature = "v1:\(item.id):\(item.localURL?.absoluteString ?? ""):\(item.fileSize):\(item.fileModificationDate?.timeIntervalSince1970 ?? 0):\(item.duration):\(item.contentHash ?? "")"
        return SHA256.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func cancelWorker() {
        generation += 1
        worker?.cancel()
        state.isGenerating = false
    }

    private func publish() {
        for continuation in continuations.values { continuation.yield(state) }
    }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }
}
