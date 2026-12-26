import Foundation
import UniformTypeIdentifiers

/// How a folder that holds work in progress syncs (DEC-0040). Device-local: it
/// changes only this device's ignore patterns and watcher delay, and is never
/// sent to peers.
struct ProjectFolderSettings: Codable, Hashable, Sendable {
    /// Git data is skipped by default: copying a repository while Git writes to
    /// it can leave the other copy corrupt.
    var includesGit = false
    /// Folder-relative paths the owner chose to skip as well.
    var skippedPaths: [String] = []
    /// Keeps a copy of each repository's history in the folder, so skipping Git
    /// data does not leave this Mac with the only one (DEC-0049). Absent means
    /// off, as for folders added before this existed.
    var savesGitHistory: Bool?
}

/// Skip rules, detection and suggestions for project folders (DEC-0040).
///
/// The rules live in a marked block at the top of the folder's `.stignore`, so
/// lines the owner wrote there are kept. No rule uses Syncthing's `(?d)` prefix:
/// a skipped item is never deleted because of something another device did.
enum ProjectFolderRules {
    static let gitName = ".git"
    /// Generated directories that can always be made again, at any depth. Names
    /// that can also hold real work, such as `build`, are only suggested.
    static let generatedNames = [
        "node_modules", ".build", "DerivedData", ".next", ".venv", "__pycache__", "xcuserdata",
        ".pnpm-store", ".npm-cache", ".svelte-kit", ".nuxt", ".turbo", ".parcel-cache",
        ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".gradle", ".DS_Store"
    ]
    static let generatedPaths = [".claude/worktrees", ".wrangler/tmp"]
    /// Other virtual environments, such as `.venv311`, and Resilio Sync's
    /// unfinished downloads.
    static let generatedGlobs = [".venv*", "*.!sync"]
    /// Resilio Sync's own data, only ever at the top of a folder it synced.
    static let resilioName = ".sync"
    /// Saved Git history (DEC-0049). It syncs, but it is not the owner's work.
    static let gitHistoryName = ".mississipeer-git"

    static let blockStart = "// Mississipeer project rules: start"
    static let blockEnd = "// Mississipeer project rules: end"
    static let ignoreFileName = ".stignore"

    /// A project folder sends once it has been quiet this long; the engine's
    /// default is 10 s.
    static let watcherDelay: Double = 120
    /// A file that never stops changing is still sent after this long.
    static let watcherTimeout: Double = 1800

    // MARK: Patterns

    static func patterns(_ settings: ProjectFolderSettings) -> [String] {
        (settings.includesGit ? [] : [gitName])
            + generatedNames + generatedPaths + generatedGlobs + ["/" + resilioName]
            + Set(settings.skippedPaths.filter(isValidPath)).sorted().map { "/" + escape($0) }
    }

    /// The folder's ignore lines with the project block replaced, or removed
    /// when `settings` is nil. The first matching pattern wins in Syncthing, so
    /// the block goes first.
    static func merged(existing: [String], settings: ProjectFolderSettings?) -> [String] {
        var kept = existing
        while let start = kept.firstIndex(of: blockStart) {
            if let end = kept[start...].firstIndex(of: blockEnd) {
                kept.removeSubrange(start...end)
            } else {
                kept.remove(at: start)
            }
        }
        kept.removeAll { $0 == blockEnd }
        guard let settings else { return kept }
        return [blockStart] + patterns(settings) + [blockEnd] + kept
    }

    /// Writes the block straight to disk. Used before a folder is registered, so
    /// the engine's first scan already skips Git data, and while no engine runs.
    static func writeIgnoreFile(in root: URL, settings: ProjectFolderSettings?) throws {
        let file = root.appendingPathComponent(ignoreFileName)
        let exists = FileManager.default.fileExists(atPath: file.path)
        if !exists, settings == nil { return }
        // An unreadable file must fail rather than be replaced.
        let text = exists ? try String(contentsOf: file, encoding: .utf8) : ""
        var existing = text.components(separatedBy: .newlines)
        while existing.last?.isEmpty == true { existing.removeLast() }
        let lines = merged(existing: existing, settings: settings)
        guard lines != existing else { return }
        if lines.isEmpty {
            try FileManager.default.removeItem(at: file)
            return
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    }

    static func isValidPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) || $0.value == 0 })
        else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
            && parts[0] != ".stfolder" && parts[0] != ".stignore"
    }

    /// Escapes Syncthing glob syntax; the backslash is its escape character on
    /// macOS and iOS.
    static func escape(_ path: String) -> String {
        var result = ""
        for character in path {
            if "\\*?[]{}".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Whether a file or folder name is one the fixed rules skip at any depth.
    static func isGeneratedName(_ name: String) -> Bool {
        generatedNames.contains(name) || name.hasPrefix(".venv") || name.hasSuffix(".!sync")
    }

    /// Whether the fixed rules already skip this folder-relative path.
    static func isGenerated(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        if parts.first == resilioName || parts.contains(where: { isGeneratedName($0) || $0 == gitName }) { return true }
        return generatedPaths.contains { path == $0 || path.hasSuffix("/" + $0) || path.hasPrefix($0 + "/") || path.contains("/" + $0 + "/") }
    }

    // MARK: Detection

    private static let manifestNames: Set<String> = [
        gitName, "package.json", "Package.swift", "Cargo.toml", "go.mod", "pyproject.toml"
    ]

    /// Whether a folder looks like code: a project file at its top, or a Git
    /// repository within three levels. Bounded so adding a large media folder
    /// stays quick.
    static func looksLikeProject(_ root: URL) -> Bool {
        var found = false
        walk(root, maximumDepth: 3, maximumEntries: 2_000) { url, path, _ in
            let name = url.lastPathComponent
            let isTop = !path.contains("/")
            if name == gitName || (isTop && (manifestNames.contains(name)
                || ["xcodeproj", "xcworkspace"].contains(url.pathExtension))) {
                found = true
                return .stop
            }
            return isGenerated(path) ? .skip : .descend
        }
        return found
    }

    /// Whether the folder is one project itself, rather than a place that holds
    /// several.
    static func isProjectRoot(_ root: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.contains { name in
            manifestNames.contains(name) || ["xcodeproj", "xcworkspace"].contains((name as NSString).pathExtension)
        }
    }

    // MARK: Suggestions

    private static let suggestedNames: Set<String> = [
        "build", "dist", "out", "target", "coverage", "test-results", "playwright-report",
        ".cache", ".turbo", ".gradle", ".pytest_cache", ".mypy_cache", "Pods"
    ]

    /// Items the owner may want to skip: usual output folders, test results, and
    /// plain entries of every `.gitignore` found on the way. Only ever suggested,
    /// because these can be things worth keeping on every device.
    static func suggestions(in root: URL) -> [String] {
        var result = Set<String>()
        // Names each `.gitignore` lists, by the directory they apply below.
        var ignoredNames: [String: Set<String>] = [:]

        func readIgnoreFile(of directory: URL, at path: String) {
            guard ignoredNames.count < 200,
                  let text = try? String(contentsOf: directory.appendingPathComponent(".gitignore"), encoding: .utf8) else { return }
            var names = Set<String>()
            for raw in text.components(separatedBy: .newlines).prefix(500) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("!"),
                      !line.contains(where: { "*?[]\\".contains($0) }) else { continue }
                let isAnchored = line.hasPrefix("/")
                line = line.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let full = path.isEmpty ? line : path + "/" + line
                guard isValidPath(full), !isGenerated(full) else { continue }
                if isAnchored || line.contains("/") {
                    if FileManager.default.fileExists(atPath: root.appendingPathComponent(full).path) { result.insert(full) }
                } else {
                    names.insert(line)
                }
            }
            if !names.isEmpty { ignoredNames[path] = names }
        }

        func isIgnoredName(_ name: String, at path: String) -> Bool {
            var directory = path
            while !directory.isEmpty {
                directory = directory.contains("/") ? (directory as NSString).deletingLastPathComponent : ""
                if ignoredNames[directory]?.contains(name) == true { return true }
            }
            return false
        }

        readIgnoreFile(of: root, at: "")
        walk(root, maximumDepth: 6, maximumEntries: 50_000) { url, path, isDirectory in
            if isGenerated(path) || path == gitHistoryName || result.contains(path) { return .skip }
            let name = url.lastPathComponent
            if isValidPath(path), isOutputName(name, isDirectory: isDirectory) || isIgnoredName(name, at: path) {
                result.insert(path)
                return result.count >= 200 ? .stop : .skip
            }
            if isDirectory { readIgnoreFile(of: url, at: path) }
            return .descend
        }
        // A folder listed later by path can hold items found before it.
        return result.filter { path in
            var parent = path
            while parent.contains("/") {
                parent = (parent as NSString).deletingLastPathComponent
                if result.contains(parent) { return false }
            }
            return true
        }.sorted()
    }

    private static func isOutputName(_ name: String, isDirectory: Bool) -> Bool {
        suggestedNames.contains(name) || (isDirectory && (name as NSString).pathExtension == "xcresult")
    }

    /// A suggestion with what the owner needs to decide on it.
    struct Suggestion: Hashable, Identifiable, Sendable {
        /// Something inside that cannot be made again.
        enum Caution: Hashable, Sendable {
            case gitRepository, appArchives, recordings(Int)

            var label: String {
                switch self {
                case .gitRepository: "Contains a Git repository"
                case .appArchives: "Contains app archives"
                case let .recordings(count): count == 1 ? "Contains 1 audio or video file" : "Contains \(count) audio or video files"
                }
            }
        }

        var path: String
        var bytes: Int64 = 0
        var files = 0
        var caution: Caution?
        /// A usual build or test output folder with nothing in it to be careful about.
        var isPlainOutput = false
        var id: String { path }
    }

    /// The suggestions with their sizes, largest first.
    static func measuredSuggestions(in root: URL) -> [Suggestion] {
        suggestions(in: root).map { measure($0, in: root) }.sorted {
            $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path
        }
    }

    static func measure(_ path: String, in root: URL) -> Suggestion {
        let item = root.appendingPathComponent(path)
        var suggestion = Suggestion(path: path)
        var recordings = 0, hasRepository = false, hasArchives = false
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .totalFileAllocatedSizeKey]

        func count(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: keys) else { return }
            if values.isDirectory == true {
                if url.pathExtension == "xcarchive" { hasArchives = true }
            } else if values.isRegularFile == true {
                suggestion.files += 1
                suggestion.bytes += Int64(values.totalFileAllocatedSize ?? 0)
                // The system takes TypeScript's `.ts` for a video stream.
                let type = url.pathExtension.lowercased()
                if type != "ts", type != "mts",
                   UTType(filenameExtension: type)?.conforms(to: .audiovisualContent) == true { recordings += 1 }
            }
        }

        count(item)
        if let enumerator = FileManager.default.enumerator(at: item, includingPropertiesForKeys: Array(keys)) {
            while let url = enumerator.nextObject() as? URL {
                let name = url.lastPathComponent
                if name == gitName { hasRepository = true }
                if name == gitName || isGeneratedName(name) {
                    // On a file this would skip the rest of its parent.
                    if (try? url.resourceValues(forKeys: keys))?.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
                count(url)
            }
        }
        suggestion.caution = hasRepository ? .gitRepository : hasArchives ? .appArchives
            : recordings > 0 ? .recordings(recordings) : nil
        suggestion.isPlainOutput = suggestion.caution == nil
            && isOutputName(item.lastPathComponent, isDirectory: (try? item.resourceValues(forKeys: keys))?.isDirectory == true)
        return suggestion
    }

    /// Build and test output that a whole batch of projects can skip at once.
    static func plainOutputPaths(in root: URL) -> [String] {
        suggestions(in: root)
            .filter { isOutputName(($0 as NSString).lastPathComponent, isDirectory: true) }
            .map { measure($0, in: root) }
            .filter(\.isPlainOutput).map(\.path)
    }

    // MARK: Quiet check

    /// A change inside the last `period`, or nil when the folder is quiet.
    /// Skipped items are left out: a build server rewriting its cache does not
    /// keep a finished folder waiting.
    static func recentChange(in root: URL, period: TimeInterval, now: Date) -> Date? {
        var recent: Date?
        walk(root, maximumDepth: .max, maximumEntries: .max) { url, path, _ in
            if isGenerated(path) || path == gitHistoryName { return .skip }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let date = values?.contentModificationDate, date <= now, now.timeIntervalSince(date) < period {
                recent = date
                return .stop
            }
            return .descend
        }
        return recent
    }

    // MARK: Walking

    enum Step { case descend, skip, stop }

    /// Breadth first, so the entry limit never spends itself inside one deep
    /// directory. Never follows symbolic links or opens bundles.
    static func walk(
        _ root: URL, maximumDepth: Int, maximumEntries: Int,
        _ visit: (_ url: URL, _ path: String, _ isDirectory: Bool) -> Step
    ) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .contentModificationDateKey]
        var queue: [(url: URL, path: String, depth: Int)] = [(root, "", 0)]
        var next = 0
        var seen = 0
        while next < queue.count {
            let directory = queue[next]
            next += 1
            let children = (try? FileManager.default.contentsOfDirectory(at: directory.url, includingPropertiesForKeys: keys)) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                seen += 1
                if seen > maximumEntries { return }
                let values = try? child.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory == true && values?.isSymbolicLink != true
                let path = directory.path.isEmpty ? child.lastPathComponent : directory.path + "/" + child.lastPathComponent
                switch visit(child, path, isDirectory) {
                case .stop: return
                case .skip: continue
                case .descend:
                    if isDirectory, values?.isPackage != true, directory.depth + 1 < maximumDepth {
                        queue.append((child, path, directory.depth + 1))
                    }
                }
            }
        }
    }
}
