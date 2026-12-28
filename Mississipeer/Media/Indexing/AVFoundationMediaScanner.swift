import AVFoundation
import Foundation
import UniformTypeIdentifiers

struct ExtractedMediaMetadata: Sendable {
    var title: String?
    var artist: String?
    var albumTitle: String?
    var duration: TimeInterval
    var playbackKind: MediaPlaybackKind
}

protocol MediaMetadataExtracting: Sendable {
    /// Decided by the type and the file extension alone, so the scanner asks
    /// once per kind of file (DEC-0053).
    func supports(URL: URL, typeIdentifier: String?) -> Bool
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata
}

struct AVFoundationMetadataExtractor: MediaMetadataExtracting {
    private let supportedTypes = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))

    func supports(URL: URL, typeIdentifier: String?) -> Bool {
        guard let typeIdentifier, let candidate = UTType(typeIdentifier) else { return false }
        if Self.documentKind(for: candidate) != nil { return true }
        return supportedTypes.contains { identifier in
            guard let supported = UTType(identifier) else { return false }
            return candidate == supported || candidate.conforms(to: supported)
        }
    }

    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        if let type = try URL.resourceValues(forKeys: [.contentTypeKey]).contentType,
           let kind = Self.documentKind(for: type) {
            return ExtractedMediaMetadata(duration: 0, playbackKind: kind)
        }
        let asset = AVURLAsset(url: URL)
        async let playable = asset.load(.isPlayable)
        async let duration = asset.load(.duration)
        async let commonMetadata = asset.load(.commonMetadata)
        async let audioTracks = asset.loadTracks(withMediaType: .audio)
        async let videoTracks = asset.loadTracks(withMediaType: .video)

        let values = try await (playable, duration, commonMetadata, audioTracks, videoTracks)
        guard values.0, !values.3.isEmpty || !values.4.isEmpty else {
            throw MediaScanError.notPlayable
        }

        return ExtractedMediaMetadata(
            title: await stringValue(identifier: .commonIdentifierTitle, in: values.2),
            artist: await stringValue(identifier: .commonIdentifierArtist, in: values.2),
            albumTitle: await stringValue(identifier: .commonIdentifierAlbumName, in: values.2),
            duration: values.1.seconds.isFinite ? max(0, values.1.seconds) : 0,
            playbackKind: values.4.isEmpty ? .audio : .video
        )
    }

    static func documentKind(for type: UTType) -> MediaPlaybackKind? {
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .threeDContent) { return .model }
        if type.conforms(to: .text) || type.conforms(to: .rtf)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) { return .document }
        return nil
    }

    private func stringValue(
        identifier: AVMetadataIdentifier,
        in items: [AVMetadataItem]
    ) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
              let value = try? await item.load(.stringValue) else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum MediaScanError: LocalizedError {
    case folderUnavailable
    case enumerationFailed(String)
    case notPlayable

    var errorDescription: String? {
        switch self {
        case .folderUnavailable: "The library folder is unavailable."
        case .enumerationFailed(let path): "The folder could not be read: \(path)"
        case .notPlayable: "AVFoundation cannot play this media file."
        }
    }
}

struct MediaScanResult: Sendable {
    var mediaItems: [MediaItem]
    var skippedFileCount: Int
}

actor AVFoundationMediaScanner {
    private struct Candidate: Sendable {
        var URL: URL
        var relativePath: String
        var fileSize: Int64
        var modificationDate: Date?
        var existing: MediaItem?
    }

    private let extractor: any MediaMetadataExtracting
    private let maximumConcurrentExtractions: Int
    private struct FileKind: Hashable {
        var typeIdentifier: String?
        var pathExtension: String
    }
    private var supportedKinds: [FileKind: Bool] = [:]

    init(
        extractor: any MediaMetadataExtracting = MediaFormatRegistry.standard,
        maximumConcurrentExtractions: Int = 4
    ) {
        self.extractor = extractor
        self.maximumConcurrentExtractions = max(1, maximumConcurrentExtractions)
    }

    func scan(library: Library, rootURL: URL, existing: [MediaItem]) async throws -> MediaScanResult {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw MediaScanError.folderUnavailable
        }

        let existingByPath = Dictionary(uniqueKeysWithValues: existing.map { ($0.relativePath, $0) })
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            .contentModificationDateKey, .typeIdentifierKey
        ]
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, error in
                enumerationError = error
                return true
            }
        ) else { throw MediaScanError.enumerationFailed(rootURL.path) }

        var reusable: [MediaItem] = []
        var candidates: [Candidate] = []
        while let URL = enumerator.nextObject() as? URL {
            // Package and build caches hold thousands of images that are not media (DEC-0040).
            if ProjectFolderRules.isGeneratedName(URL.lastPathComponent) {
                // On a file this would skip the rest of its parent.
                if (try? URL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            guard let values = try? URL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  supports(URL, typeIdentifier: values.typeIdentifier) else { continue }

            let relativePath = Self.relativePath(for: URL, rootURL: rootURL)
            let fileSize = Int64(values.fileSize ?? 0)
            let modificationDate = values.contentModificationDate
            let old = existingByPath[relativePath]
            if var old,
               old.fileSize == fileSize,
               old.fileModificationDate == modificationDate {
                old.localURL = URL
                old.isAvailableLocally = true
                old.mediaKind = old.playbackKind.mediaKind
                reusable.append(old)
            } else {
                candidates.append(Candidate(
                    URL: URL,
                    relativePath: relativePath,
                    fileSize: fileSize,
                    modificationDate: modificationDate,
                    existing: old
                ))
            }
        }
        if let enumerationError, candidates.isEmpty && reusable.isEmpty {
            throw MediaScanError.enumerationFailed(enumerationError.localizedDescription)
        }

        let extracted = await extract(candidates, libraryID: library.id)
        var extractedItems = extracted.items
        let returnedPaths = Set(extractedItems.map(\.relativePath))
        for candidate in candidates where !returnedPaths.contains(candidate.relativePath) {
            if var old = candidate.existing {
                old.localURL = candidate.URL
                old.isAvailableLocally = true
                extractedItems.append(old)
            }
        }
        // Items made online only (DEC-0032) keep their row, and with it their
        // playback position, while the file is away. A file that comes back
        // with the same path is matched to the same row above.
        let found = Set((reusable + extractedItems).map(\.relativePath))
        let onlineOnly = existing.filter { !$0.isAvailableLocally && !found.contains($0.relativePath) }
        let items = (reusable + extractedItems + onlineOnly).sorted {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        return MediaScanResult(mediaItems: items, skippedFileCount: extracted.skipped)
    }

    /// Comparing a type with every playable one took most of a scan's time.
    private func supports(_ URL: URL, typeIdentifier: String?) -> Bool {
        let kind = FileKind(typeIdentifier: typeIdentifier, pathExtension: URL.pathExtension)
        if let known = supportedKinds[kind] { return known }
        let isSupported = extractor.supports(URL: URL, typeIdentifier: typeIdentifier)
        supportedKinds[kind] = isSupported
        return isSupported
    }

    private func extract(
        _ candidates: [Candidate],
        libraryID: UUID
    ) async -> (items: [MediaItem], skipped: Int) {
        guard !candidates.isEmpty else { return ([], 0) }
        var nextCandidateIndex = 0
        let extractor = self.extractor
        return await withTaskGroup(
            of: (Candidate, ExtractedMediaMetadata?).self,
            returning: ([MediaItem], Int).self
        ) { group in
            for _ in 0..<min(maximumConcurrentExtractions, candidates.count) {
                add(candidates[nextCandidateIndex], extractor: extractor, to: &group)
                nextCandidateIndex += 1
            }

            var items: [MediaItem] = []
            var skipped = 0
            while let (candidate, metadata) = await group.next() {
                if let metadata {
                    items.append(Self.makeItem(candidate, metadata: metadata, libraryID: libraryID))
                } else if var old = candidate.existing {
                    old.localURL = candidate.URL
                    old.isAvailableLocally = true
                    items.append(old)
                    skipped += 1
                } else {
                    skipped += 1
                }
                if nextCandidateIndex < candidates.count {
                    add(candidates[nextCandidateIndex], extractor: extractor, to: &group)
                    nextCandidateIndex += 1
                }
            }
            return (items, skipped)
        }
    }

    private func add(
        _ candidate: Candidate,
        extractor: any MediaMetadataExtracting,
        to group: inout TaskGroup<(Candidate, ExtractedMediaMetadata?)>
    ) {
        group.addTask {
            let metadata = try? await extractor.metadata(for: candidate.URL)
            return (candidate, metadata)
        }
    }

    private static func makeItem(
        _ candidate: Candidate,
        metadata: ExtractedMediaMetadata,
        libraryID: UUID
    ) -> MediaItem {
        let title = metadata.title?.isEmpty == false
            ? metadata.title!
            : candidate.URL.deletingPathExtension().lastPathComponent
        return MediaItem(
            id: candidate.existing?.id ?? UUID(),
            libraryID: libraryID,
            source: .localFolder,
            title: title,
            artist: metadata.artist,
            albumTitle: metadata.albumTitle,
            fileName: candidate.URL.lastPathComponent,
            relativePath: candidate.relativePath,
            mediaKind: metadata.playbackKind.mediaKind,
            playbackKind: metadata.playbackKind,
            duration: metadata.duration,
            fileSize: candidate.fileSize,
            fileModificationDate: candidate.modificationDate,
            contentHash: nil,
            localURL: candidate.URL,
            remoteURL: nil,
            artworkURL: nil,
            isAvailableLocally: true,
            hostedByDeviceIDs: [],
            lastPlayedAt: candidate.existing?.lastPlayedAt,
            playbackPosition: candidate.existing?.playbackPosition ?? 0
        )
    }

    private static func relativePath(for URL: URL, rootURL: URL) -> String {
        let resolvedURL = URL.resolvingSymlinksInPath()
        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        return resolvedURL.pathComponents.dropFirst(resolvedRoot.pathComponents.count).joined(separator: "/")
    }
}
