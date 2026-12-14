import CryptoKit
import Foundation

/// Repackaged MP4 copies for the player (DEC-0036). A copy is named from the
/// source's resolved path, size and modification date, written to a temporary
/// file and renamed when complete, and only the most recently used copies are
/// kept. Sources are only ever read; the copies are a cache and never sync.
actor RepackagedMediaCache {
    static let shared = RepackagedMediaCache()

    typealias Repackager = @Sendable (_ input: URL, _ output: URL, _ progress: @escaping @Sendable (Double) -> Void, _ isCancelled: @escaping @Sendable () -> Bool) throws -> Void

    private let directory: URL
    private let keepCount: Int
    private let repackager: Repackager
    private var inFlight: [String: Task<URL, Error>] = [:]

    init(
        directory: URL? = nil,
        keepCount: Int = 2,
        repackager: @escaping Repackager = { try FFmpegRepackagingHandler.repackage($0, to: $1, progress: $2, isCancelled: $3) }
    ) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mississipeer", isDirectory: true)
            .appendingPathComponent("RepackagedMedia", isDirectory: true)
        self.keepCount = max(1, keepCount)
        self.repackager = repackager
    }

    /// The cache key for a source: its resolved path, size and modification time.
    static func key(for source: URL) throws -> String {
        let resolved = source.standardizedFileURL.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let stamp = "\(resolved.path)\n\(values.fileSize ?? -1)\n\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        return SHA256.hash(data: Data(stamp.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Returns the MP4 copy of `source`, making it if needed. A second request
    /// for the same file waits for the first. Cancelling the calling task stops
    /// the copy and leaves nothing behind.
    func repackaged(_ source: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let key = try Self.key(for: source)
        let destination = directory.appendingPathComponent(key).appendingPathExtension("mp4")
        if FileManager.default.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        if let existing = inFlight[key] { return try await existing.value }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = directory.appendingPathComponent(key + ".partial").appendingPathExtension("mp4")
        let repackager = self.repackager
        progress(0)
        let task = Task.detached(priority: .userInitiated) { () throws -> URL in
            try? FileManager.default.removeItem(at: partial)
            do {
                try repackager(source, partial, progress, { Task.isCancelled })
                try Task.checkCancellation()
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: partial, to: destination)
                return destination
            } catch {
                try? FileManager.default.removeItem(at: partial)
                if Task.isCancelled { throw MediaFormatError.cancelled }
                throw error
            }
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let url = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        prune(keeping: url)
        return url
    }

    /// Removes every copy. Sources are untouched.
    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Keeps the `keepCount` most recently used finished copies, always
    /// including `current`, and removes the rest.
    private func prune(keeping current: URL) {
        touch(current)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let finished = contents.filter { $0.pathExtension == "mp4" && !$0.lastPathComponent.contains(".partial") }
        let ordered = finished.sorted {
            let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left > right
        }
        var kept = 0
        for url in ordered {
            if url.standardizedFileURL == current.standardizedFileURL || kept < keepCount - 1 {
                if url.standardizedFileURL != current.standardizedFileURL { kept += 1 }
                continue
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
