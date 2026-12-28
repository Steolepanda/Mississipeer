import Foundation

/// Two versions of one file. The engine keeps one under the file's name and saves
/// the other next to it as a conflict copy (DEC-0055).
struct FolderConflict: Identifiable, Hashable, Sendable {
    struct Version: Hashable, Sendable {
        var url: URL
        var modified: Date
        var size: Int64

        init?(_ url: URL) {
            var url = url
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let modified = values.contentModificationDate else { return nil }
            self.url = url
            self.modified = modified
            size = Int64(values.fileSize ?? 0)
        }
    }

    /// Folder-relative path of the file under its ordinary name.
    var path: String
    var originalURL: URL
    /// Nil when the file itself is gone, for example deleted on another device.
    var current: Version?
    var copy: Version
    /// Short ID of the device whose version became the copy.
    var copyDeviceID: String

    var id: String { copy.url.path }
}

struct ConflictCopyName: Equatable, Sendable {
    var originalName: String
    var deviceID: String

    /// `name.sync-conflict-20261226-125549-N6PQE46.ext`
    init?(_ name: String) {
        guard let match = name.wholeMatch(of: /(.*)\.sync-conflict-\d{8}-\d{6}-([A-Z0-9]{7})(\..*)?/) else { return nil }
        originalName = String(match.1) + String(match.3 ?? "")
        deviceID = String(match.2)
        guard !originalName.isEmpty else { return nil }
    }
}

enum FolderConflictError: LocalizedError, Equatable {
    case changed, notMoved

    var errorDescription: String? {
        switch self {
        case .changed: "The file changed since this list was made. The list is up to date again; nothing was moved."
        case .notMoved: "The file could not be moved. Both versions are still there."
        }
    }
}

enum FolderConflicts {
    static let limit = 1_000

    /// The same files that `SyncFolderConflictCounts` counts.
    static func find(in root: URL) -> [FolderConflict] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants, .skipsHiddenFiles]
        ) else { return [] }
        var found: [FolderConflict] = []
        for case let url as URL in enumerator {
            if Task.isCancelled || found.count >= limit { break }
            guard let name = ConflictCopyName(url.lastPathComponent), let copy = FolderConflict.Version(url) else { continue }
            let original = url.deletingLastPathComponent().appendingPathComponent(name.originalName)
            let directory = url.deletingLastPathComponent().standardizedFileURL.pathComponents
                .dropFirst(root.standardizedFileURL.pathComponents.count)
            found.append(FolderConflict(
                path: (directory + [name.originalName]).joined(separator: "/"),
                originalURL: original, current: FolderConflict.Version(original), copy: copy, copyDeviceID: name.deviceID
            ))
        }
        return found.sorted {
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.id > $1.id : order == .orderedAscending
        }
    }

    static func areIdentical(_ conflict: FolderConflict) -> Bool {
        guard let current = conflict.current, current.size == conflict.copy.size else { return false }
        return FileManager.default.contentsEqual(atPath: current.url.path, andPath: conflict.copy.url.path)
    }

    /// Moves a file to the Trash and says where it went.
    typealias Trash = @Sendable (URL) throws -> URL?

    static let systemTrash: Trash = { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// The version under the ordinary name stays; the copy goes to the Trash.
    static func keepCurrent(_ conflict: FolderConflict, trash: Trash = systemTrash) throws {
        try check(conflict)
        do { _ = try trash(conflict.copy.url) } catch { throw FolderConflictError.notMoved }
    }

    /// The copy takes the ordinary name; the version that had it goes to the Trash.
    static func keepCopy(_ conflict: FolderConflict, trash: Trash = systemTrash) throws {
        try check(conflict)
        let files = FileManager.default
        do {
            let trashed = conflict.current == nil ? nil : try trash(conflict.originalURL)
            do {
                try files.moveItem(at: conflict.copy.url, to: conflict.originalURL)
            } catch {
                if let trashed { try? files.moveItem(at: trashed, to: conflict.originalURL) }
                throw error
            }
        } catch { throw FolderConflictError.notMoved }
    }

    /// Both stay: the copy gets an ordinary name of its own.
    @discardableResult
    static func keepBoth(_ conflict: FolderConflict) throws -> URL {
        try check(conflict)
        let target = freeName(for: conflict.originalURL, note: "other version")
        do { try FileManager.default.moveItem(at: conflict.copy.url, to: target) } catch { throw FolderConflictError.notMoved }
        return target
    }

    /// `name (note).ext`, or with a number when that exists.
    static func freeName(for url: URL, note: String) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ending = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var number = 1
        while true {
            let candidate = folder.appendingPathComponent("\(base) (\(note)\(number == 1 ? "" : " \(number)"))\(ending)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Sync keeps running while the owner decides, so what they looked at must still be there.
    private static func check(_ conflict: FolderConflict) throws {
        guard FolderConflict.Version(conflict.copy.url) == conflict.copy,
              FolderConflict.Version(conflict.originalURL) == conflict.current,
              conflict.current != nil || !FileManager.default.fileExists(atPath: conflict.originalURL.path)
        else { throw FolderConflictError.changed }
    }
}

/// The start of two text files, line by line, with the lines that are only in one.
struct TextComparison: Hashable, Sendable {
    struct Line: Hashable, Sendable {
        /// Nil beside a line that only the other version has, and for skipped lines.
        var number: Int?
        var text: String
        var isDifferent: Bool
    }

    static let maximumSize: Int64 = 400_000
    static let maximumLines = 3_000
    /// Equal lines shown around a difference; the rest is left out.
    static let context = 3

    /// Both sides have the same number of lines, so equal lines stand side by side.
    var current: [Line]
    var copy: [Line]

    var differentLines: Int { current.filter(\.isDifferent).count + copy.filter(\.isDifferent).count }

    init(current: String, copy: String) {
        func lines(_ text: String) -> [String] {
            Array(text.split(separator: "\n", omittingEmptySubsequences: false).prefix(Self.maximumLines).map(String.init))
        }
        let left = lines(current), right = lines(copy)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in right.difference(from: left) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var rows: [(left: Line, right: Line)] = []
        let blank = Line(number: nil, text: "", isDifferent: false)
        var i = 0, j = 0
        while i < left.count || j < right.count {
            let isRemoved = removed.contains(i), isInserted = inserted.contains(j)
            // Equal lines come in pairs, so both sides go on together.
            let takesLeft = i < left.count && (isRemoved || !isInserted)
            let takesRight = j < right.count && (isInserted || !isRemoved)
            rows.append((
                takesLeft ? Line(number: i + 1, text: left[i], isDifferent: isRemoved) : blank,
                takesRight ? Line(number: j + 1, text: right[j], isDifferent: isInserted) : blank
            ))
            if takesLeft { i += 1 }
            if takesRight { j += 1 }
        }
        let different = rows.indices.filter { rows[$0].left.isDifferent || rows[$0].right.isDifferent }
        if !different.isEmpty {
            var shown = Set<Int>()
            for index in different { shown.formUnion(max(0, index - Self.context)...min(rows.count - 1, index + Self.context)) }
            let skipped = Line(number: nil, text: "⋯", isDifferent: false)
            var short: [(left: Line, right: Line)] = [], last = -1
            for index in shown.sorted() {
                if index != last + 1 { short.append((skipped, skipped)) }
                short.append(rows[index])
                last = index
            }
            if last != rows.count - 1 { short.append((skipped, skipped)) }
            rows = short
        }
        self.current = rows.map(\.left)
        self.copy = rows.map(\.right)
    }

    /// Nil unless both files are short UTF-8 text.
    static func make(_ conflict: FolderConflict) -> TextComparison? {
        guard let current = conflict.current, max(current.size, conflict.copy.size) <= maximumSize,
              let left = text(current.url), let right = text(conflict.copy.url) else { return nil }
        return TextComparison(current: left, copy: right)
    }

    private static func text(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
