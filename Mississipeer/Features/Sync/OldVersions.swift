import Foundation

/// A file that another device replaced or deleted, kept by the engine in the
/// folder's hidden `.stversions` (DEC-0056). One per path: the newest.
struct OldVersion: Identifiable, Hashable, Sendable {
    /// Folder-relative path the file had.
    var path: String
    var url: URL
    var size: Int64
    /// The engine sets the modification date to the time it put the file away.
    var putAwayAt: Date
    /// A file with this path exists now, so this version was replaced, not deleted.
    var isReplaced: Bool

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

enum OldVersions {
    static let directoryName = ".stversions"
    static let limit = 5_000

    static func directory(in root: URL) -> URL { root.appendingPathComponent(directoryName, isDirectory: true) }

    /// Newest first.
    static func list(in root: URL) -> [OldVersion] {
        let directory = directory(in: root).standardizedFileURL
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else { return [] }
        let depth = directory.pathComponents.count
        var versions: [OldVersion] = []
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  url.lastPathComponent != ".DS_Store" else { continue }
            let path = url.standardizedFileURL.pathComponents.dropFirst(depth).joined(separator: "/")
            versions.append(OldVersion(
                path: path, url: url, size: Int64(values.fileSize ?? 0),
                putAwayAt: values.contentModificationDate ?? .distantPast,
                isReplaced: FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
            ))
        }
        return Array(versions.sorted { $0.putAwayAt > $1.putAwayAt }.prefix(limit))
    }

    /// Puts a deleted file back where it was. When a file is there now, the old
    /// version goes next to it under a name of its own; nothing is overwritten.
    @discardableResult
    static func restore(_ version: OldVersion, in root: URL) throws -> URL {
        let files = FileManager.default
        var target = root.appendingPathComponent(version.path)
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: target.path) { target = FolderConflicts.freeName(for: target, note: "old version") }
        try files.moveItem(at: version.url, to: target)
        // Its date was the time it was put away.
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
        return target
    }
}
