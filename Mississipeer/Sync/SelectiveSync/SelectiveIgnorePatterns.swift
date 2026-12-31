import Foundation
import PeerSyncKit

/// Builds the Syncthing ignore patterns for a selective folder (DEC-0031,
/// DEC-0032).
///
/// A selective folder has two rule lists. `selected` paths download;
/// `onlineOnly` paths do not, even inside a selected directory. The deepest rule
/// that covers a path decides; a path no rule covers stays online only. Each rule
/// is anchored to the folder root with a leading `/` and has its glob characters
/// escaped, so a file named `*.mp3` matches only itself and `song.mp3` never
/// matches a same-named file in another directory. A directory rule also covers
/// everything inside it.
enum SelectiveIgnorePatterns {
    /// In `selected`: everything downloads unless a rule says otherwise. Used by
    /// folders that had selective sync turned on later (DEC-0060), so files added
    /// here or on another device keep syncing.
    static let wholeFolder = "/"

    /// The complete pattern list for a selective folder. Syncthing uses the first
    /// pattern that matches, so deeper rules come first and the final `*` ignores
    /// whatever no rule chose.
    static func patterns(selectedPaths: [String], onlineOnlyPaths: [String] = []) -> [String] {
        let rules = normalizedRules(selected: selectedPaths, onlineOnly: onlineOnlyPaths)
        let ordered = rules.keys.sorted { lhs, rhs in
            let left = depth(lhs), right = depth(rhs)
            return left != right ? left > right : lhs < rhs
        }
        var lines: [String] = []
        for path in ordered where path != wholeFolder {
            let escaped = escape(path)
            let prefix = rules[path] == true ? "!/" : "/"
            lines.append("\(prefix)\(escaped)")
            lines.append("\(prefix)\(escaped)/**")
        }
        if rules[wholeFolder] != true { lines.append("*") }
        return lines
    }

    /// Chooses paths for download: each path, and everything inside it, is
    /// selected, replacing any narrower rule underneath.
    static func choosing(
        _ paths: [String], selected: [String], onlineOnly: [String]
    ) -> (selected: [String], onlineOnly: [String]) {
        applying(paths, selected: selected, onlineOnly: onlineOnly, value: true)
    }

    /// Makes paths online only: each path, and everything inside it, stops
    /// downloading, replacing any narrower rule underneath.
    static func makingOnlineOnly(
        _ paths: [String], selected: [String], onlineOnly: [String]
    ) -> (selected: [String], onlineOnly: [String]) {
        applying(paths, selected: selected, onlineOnly: onlineOnly, value: false)
    }

    /// Whether `path` downloads: the deepest rule at or above it decides.
    static func isSelected(_ path: String, selected: [String], onlineOnly: [String]) -> Bool {
        state(of: path, in: rules(selected: selected, onlineOnly: onlineOnly))
    }

    /// Whether any online-only rule lies strictly inside `path`.
    static func hasOnlineOnlyInside(_ path: String, onlineOnly: [String]) -> Bool {
        onlineOnly.contains { $0.hasPrefix(path + "/") }
    }

    /// Adds paths to a selection with no online-only rules, dropping invalid
    /// ones, duplicates, and paths already covered by a selected parent.
    static func adding(_ paths: [String], to selected: [String]) -> [String] {
        normalized(selected + paths)
    }

    /// Whether `path` is selected itself or lies inside a selected directory,
    /// ignoring online-only rules.
    static func isSelected(_ path: String, in selected: [String]) -> Bool {
        selected.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// A folder-relative path Mississipeer is willing to write as a pattern:
    /// non-empty components, no `.`/`..`, no line breaks or backslashes, and no
    /// hidden components (Syncthing's own metadata lives there).
    static func isValid(_ path: String) -> Bool {
        guard SelectiveFileIdentity.isSupportedRelativePath(path),
              SyncthingRelativePathSafety.isValid(path) else { return false }
        return !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// Escapes Syncthing glob syntax. On macOS and iOS the backslash is the
    /// escape character.
    static func escape(_ path: String) -> String {
        ProjectFolderRules.escape(path)
    }

    private static func applying(
        _ paths: [String], selected: [String], onlineOnly: [String], value: Bool
    ) -> (selected: [String], onlineOnly: [String]) {
        var current = rules(selected: selected, onlineOnly: onlineOnly)
        for path in Set(paths.filter(isValid)).sorted() {
            current = current.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
            current[path] = value
        }
        let kept = normalized(current)
        return (kept.filter { $0.value }.keys.sorted(), kept.filter { !$0.value }.keys.sorted())
    }

    private static func rules(selected: [String], onlineOnly: [String]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for path in onlineOnly where isValid(path) { result[path] = false }
        // A path in both lists is treated as selected: it never hides a file.
        for path in selected where isValid(path) || path == wholeFolder { result[path] = true }
        return result
    }

    private static func normalizedRules(selected: [String], onlineOnly: [String]) -> [String: Bool] {
        normalized(rules(selected: selected, onlineOnly: onlineOnly))
    }

    /// Drops rules that repeat what the rules above them already say.
    private static func normalized(_ rules: [String: Bool]) -> [String: Bool] {
        var kept: [String: Bool] = [:]
        let ordered = rules.keys.sorted { depth($0) != depth($1) ? depth($0) < depth($1) : $0 < $1 }
        for path in ordered {
            let value = rules[path]!
            if path == wholeFolder || state(of: parent(of: path), in: kept) != value { kept[path] = value }
        }
        return kept
    }

    private static func state(of path: String?, in rules: [String: Bool]) -> Bool {
        var current = path
        while let candidate = current, !candidate.isEmpty {
            if let value = rules[candidate] { return value }
            current = parent(of: candidate)
        }
        return rules[wholeFolder] ?? false
    }

    private static func parent(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        return String(path[..<slash])
    }

    private static func depth(_ path: String) -> Int {
        path == wholeFolder ? 0 : path.reduce(1) { $1 == "/" ? $0 + 1 : $0 }
    }

    private static func normalized(_ paths: [String]) -> [String] {
        let valid = Set(paths.filter(isValid)).sorted()
        var kept: [String] = []
        // Sorted order puts "a" before "a/b", so a covered child is seen after
        // its parent and dropped.
        for path in valid where !isSelected(path, in: kept) {
            kept.append(path)
        }
        return kept
    }
}
