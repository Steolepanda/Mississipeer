import Foundation

/// One repository of a project folder and the copies of its history (DEC-0049).
struct GitHistoryStatus: Hashable, Identifiable, Sendable {
    /// Folder-relative path of the repository; "" is the folder itself.
    var repository: String
    /// This device has the repository's own Git data.
    var isHere: Bool
    /// This device's last saved copy.
    var savedAt: Date?
    /// The newest copy any device saved, which is what Restore uses.
    var newestCopyAt: Date?
    var id: String { repository }

    func title(in folderName: String) -> String { repository.isEmpty ? folderName : repository }
}

enum GitHistoryError: LocalizedError, Equatable {
    case gitMissing, failed, busy, shallow, notEnoughSpace, alreadyHere, noCopy, damagedCopy, notEnabled

    var errorDescription: String? {
        switch self {
        case .gitMissing: "Git is not installed on this Mac. Install Xcode or its command line tools first."
        case .failed: "Git could not read this repository's history."
        case .busy: "The repository kept changing. Mississipeer tries again later."
        case .shallow: "This is a shallow clone, so its full history is not on this Mac."
        case .notEnoughSpace: "There is not enough free space to save the Git history."
        case .alreadyHere: "This folder already has Git data. Nothing was changed."
        case .noCopy: "There is no saved Git history for this folder."
        case .damagedCopy: "The saved Git history is incomplete. It may still be syncing. Nothing was changed."
        case .notEnabled: "Turn on Save Git history and save first."
        }
    }
}

#if os(macOS)
/// Saves each repository's history as Git bundles inside the synced folder, and
/// makes the Git data again from them on another Mac (DEC-0049).
///
/// The live `.git` is never synced: copying it while Git writes can leave a
/// corrupt repository. A bundle is a finished file Git itself makes. The first
/// one holds everything; later ones hold only what is new, so a commit sends
/// little. Every device writes only below its own directory, so two devices
/// never edit the same file.
struct GitHistoryStore: Sendable {
    /// How often the running app looks for new commits.
    static let interval: TimeInterval = 900
    /// The first look waits this long, so opening the app stays quick.
    static let firstDelay: TimeInterval = 60
    /// Space left alone when saving.
    static let reservedBytes: Int64 = 2_000_000_000
    static let maximumBundles = 100
    /// Additions may grow this large, or as large as the first bundle, before a
    /// new first bundle replaces them.
    static let additionsLimit: Int64 = 50_000_000

    struct Index: Codable, Equatable {
        static let currentVersion = 1
        struct Ref: Codable, Hashable { var name: String, object: String }
        struct Bundle: Codable, Hashable { var name: String, bytes: Int64 }

        var version = Self.currentVersion
        var repository: String
        var objectFormat: String
        /// `refs/heads/…`, or a commit when no branch is checked out.
        var head: String
        var refs: [Ref]
        var bundles: [Bundle]
        var nextNumber: Int
        var savedAt: Date

        /// The file comes from other devices, so nothing in it is trusted.
        var isValid: Bool {
            version == Self.currentVersion
                && (repository.isEmpty || GitHistoryStore.isSafeRepositoryPath(repository))
                && ["sha1", "sha256"].contains(objectFormat)
                && (GitHistoryStore.isObject(head) || GitHistoryStore.isRef(head, under: "refs/heads/"))
                && refs.allSatisfy { GitHistoryStore.isRef($0.name, under: "refs/") && GitHistoryStore.isObject($0.object) }
                && !bundles.isEmpty && bundles.count <= GitHistoryStore.maximumBundles
                && bundles.allSatisfy { $0.name.range(of: #"^[0-9]{6}\.bundle$"#, options: .regularExpression) != nil }
        }
    }

    enum Outcome: Equatable { case saved, unchanged, empty }

    let root: URL
    /// Short engine ID, which every device that has the folder already knows.
    let deviceID: String
    var skippedPaths: [String] = []

    private var historyDirectory: URL { root.appendingPathComponent(ProjectFolderRules.gitHistoryName, isDirectory: true) }

    // MARK: Finding

    /// Repositories with their own Git data, outside skipped places. A submodule
    /// or linked worktree has a `.git` file and belongs to another repository.
    func repositories() -> [String] {
        var found: [String] = []
        if Self.hasGitData(root) { found.append("") }
        let skipped = Set(skippedPaths)
        ProjectFolderRules.walk(root, maximumDepth: .max, maximumEntries: .max) { url, path, isDirectory in
            guard isDirectory, !ProjectFolderRules.isGenerated(path), path != ProjectFolderRules.gitHistoryName,
                  !skipped.contains(path) else { return .skip }
            if Self.isSafeRepositoryPath(path), Self.hasGitData(url) { found.append(path) }
            return .descend
        }
        return found
    }

    func statuses() -> [GitHistoryStatus] {
        var result: [String: GitHistoryStatus] = [:]
        for repository in repositories() { result[repository] = GitHistoryStatus(repository: repository, isHere: true) }
        for (device, copy) in copies() {
            let repository = copy.index.repository
            var status = result[repository] ?? GitHistoryStatus(
                repository: repository, isHere: Self.hasAnyGit(directory(of: repository))
            )
            if device == deviceID { status.savedAt = copy.index.savedAt }
            status.newestCopyAt = max(status.newestCopyAt ?? .distantPast, copy.index.savedAt)
            result[repository] = status
        }
        return result.values.sorted { $0.repository.localizedStandardCompare($1.repository) == .orderedAscending }
    }

    private func directory(of repository: String) -> URL {
        repository.isEmpty ? root : root.appendingPathComponent(repository, isDirectory: true)
    }

    private static func hasGitData(_ directory: URL) -> Bool {
        let git = directory.appendingPathComponent(ProjectFolderRules.gitName)
        let values = try? git.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
            && FileManager.default.fileExists(atPath: git.appendingPathComponent("HEAD").path)
    }

    /// Also true for a `.git` file or link, which Restore must not replace.
    private static func hasAnyGit(_ directory: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent(ProjectFolderRules.gitName).path)) != nil
    }

    private struct Copy { var directory: URL, index: Index }

    private func copies() -> [(device: String, copy: Copy)] {
        let devices = Self.directories(in: historyDirectory)
        return devices.flatMap { device in
            Self.directories(in: device).compactMap { directory -> (device: String, copy: Copy)? in
                guard let index = Self.readIndex(in: directory), index.isValid else { return nil }
                return (device.lastPathComponent, Copy(directory: directory, index: index))
            }
        }
    }

    private static func directories(in directory: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return children.filter {
            let values = try? $0.resourceValues(forKeys: Set(keys))
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
    }

    private static func readIndex(in directory: URL) -> Index? {
        let file = directory.appendingPathComponent("index.json")
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max
        guard size < 20_000_000, let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Index.self, from: data)
    }

    // MARK: Saving

    @discardableResult
    func save(_ repository: String, now: Date = Date()) throws -> Outcome {
        let git = try GitCommand(directory: directory(of: repository))
        guard try git.text(["rev-parse", "--is-shallow-repository"]) == "false" else { throw GitHistoryError.shallow }
        let target = historyDirectory.appendingPathComponent(deviceID, isDirectory: true)
            .appendingPathComponent(Self.directoryName(for: repository), isDirectory: true)
        let previous = Self.readIndex(in: target).flatMap { index in
            index.isValid && index.repository == repository && Self.hasBundles(index, in: target) ? index : nil
        }

        // A commit made meanwhile would leave a reference the bundle does not
        // hold, so the references must be the same before and after.
        for _ in 0..<3 {
            let state = try readState(git)
            guard !state.refs.isEmpty || Self.isObject(state.head) else { return .empty }
            if let previous, previous.refs == state.refs, previous.head == state.head { return .unchanged }

            let work = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: root, create: true
            )
            defer { try? FileManager.default.removeItem(at: work) }
            let bundle = work.appendingPathComponent("new.bundle")
            let addition = try previous.flatMap { try makeAddition(to: $0, git: git, at: bundle) }
            if addition == nil {
                try requireSpace(for: git)
                guard git.succeeds(["bundle", "create", "--quiet", bundle.path, "--all"]) else { throw GitHistoryError.failed }
            }
            guard try readState(git) == state else { continue }
            try write(state, repository: repository, previous: previous, addition: addition, bundle: bundle, to: target, now: now)
            return .saved
        }
        throw GitHistoryError.busy
    }

    private struct State: Equatable { var head: String, refs: [Index.Ref], objectFormat: String }

    private func readState(_ git: GitCommand) throws -> State {
        let refs = try git.text(["for-each-ref", "--format=%(objectname) %(refname) %(symref)"])
            .split(separator: "\n").compactMap { line -> Index.Ref? in
                let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                // A symbolic reference points at another one in the list.
                guard parts.count >= 2, parts.dropFirst(2).allSatisfy(\.isEmpty), Self.isRef(parts[1], under: "refs/") else { return nil }
                return Index.Ref(name: parts[1], object: parts[0])
            }
        let head = try (try? git.text(["symbolic-ref", "--quiet", "HEAD"])) ?? git.text(["rev-parse", "HEAD"])
        return State(head: head, refs: refs, objectFormat: try git.text(["rev-parse", "--show-object-format"]))
    }

    private enum Addition { case bundle, nothingNew }

    /// Nil when a new first bundle is needed instead.
    private func makeAddition(to previous: Index, git: GitCommand, at bundle: URL) throws -> Addition? {
        let additions = previous.bundles.dropFirst().reduce(0) { $0 + $1.bytes }
        guard previous.bundles.count < Self.maximumBundles,
              additions <= max(Self.additionsLimit, previous.bundles.first?.bytes ?? 0) else { return nil }
        let known = Set(previous.refs.map(\.object) + (Self.isObject(previous.head) ? [previous.head] : []))
        let input = Data(known.sorted().map { "^\($0)\n" }.joined().utf8)
        // Fails when Git has since thrown away a commit that was rewritten.
        guard let new = try? git.text(["rev-list", "--objects", "--max-count=1", "--all", "--stdin"], input: input) else { return nil }
        if new.isEmpty, try git.text(["rev-list", "--objects", "--all", "--stdin"], input: input).isEmpty { return .nothingNew }
        return git.succeeds(["bundle", "create", "--quiet", bundle.path, "--all", "--stdin"], input: input) ? .bundle : nil
    }

    private func requireSpace(for git: GitCommand) throws {
        let counts = Dictionary(try git.text(["count-objects", "-v"]).split(separator: "\n").compactMap { line -> (String, Int64)? in
            let parts = line.components(separatedBy: ": ")
            return parts.count == 2 ? Int64(parts[1]).map { (parts[0], $0) } : nil
        }, uniquingKeysWith: { first, _ in first })
        let needed = ((counts["size"] ?? 0) + (counts["size-pack"] ?? 0)) * 1_024
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free == 0 || free > needed + Self.reservedBytes else { throw GitHistoryError.notEnoughSpace }
    }

    private func write(
        _ state: State, repository: String, previous: Index?, addition: Addition?, bundle: URL, to target: URL, now: Date
    ) throws {
        let files = FileManager.default
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        // Keeps the copies out of the repository they were made from.
        let ignore = historyDirectory.appendingPathComponent(".gitignore")
        if !files.fileExists(atPath: ignore.path) { try Data("*\n".utf8).write(to: ignore, options: .atomic) }

        var number = previous?.nextNumber ?? Self.nextFreeNumber(in: target)
        var bundles = addition == nil ? [] : previous?.bundles ?? []
        if addition != .nothingNew {
            let name = String(format: "%06d.bundle", number)
            let destination = target.appendingPathComponent(name)
            try? files.removeItem(at: destination)
            try files.moveItem(at: bundle, to: destination)
            bundles.append(Index.Bundle(name: name, bytes: Self.size(of: destination)))
            number += 1
        }
        let index = Index(
            repository: repository, objectFormat: state.objectFormat, head: state.head, refs: state.refs,
            bundles: bundles, nextNumber: number, savedAt: now
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(index).write(to: target.appendingPathComponent("index.json"), options: .atomic)
        // Only once the new list is in place.
        let kept = Set(bundles.map(\.name))
        for file in (try? files.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "bundle" && !kept.contains(file.lastPathComponent) {
            try? files.removeItem(at: file)
        }
    }

    private static func nextFreeNumber(in directory: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return (names.compactMap { Int(($0 as NSString).deletingPathExtension) }.max() ?? 0) + 1
    }

    private static func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    private static func hasBundles(_ index: Index, in directory: URL) -> Bool {
        index.bundles.allSatisfy { size(of: directory.appendingPathComponent($0.name)) == $0.bytes }
    }

    // MARK: Restoring

    /// Makes the Git data again from the newest copy. The working files are not
    /// touched: Git then shows what differs from the last commit.
    func restore(_ repository: String) throws {
        let destination = directory(of: repository)
        guard repository.isEmpty || Self.isSafeRepositoryPath(repository) else { throw GitHistoryError.noCopy }
        // Another device chose the path, so a link must not lead out of the folder.
        let resolvedRoot = root.resolvingSymlinksInPath().path
        guard repository.isEmpty || destination.resolvingSymlinksInPath().path == resolvedRoot + "/" + repository else {
            throw GitHistoryError.noCopy
        }
        guard !Self.hasAnyGit(destination) else { throw GitHistoryError.alreadyHere }
        let candidates = copies().map(\.copy).filter { $0.index.repository == repository }
            .sorted { $0.index.savedAt > $1.index.savedAt }
        guard !candidates.isEmpty else { throw GitHistoryError.noCopy }
        guard let copy = candidates.first(where: { Self.hasBundles($0.index, in: $0.directory) }) else {
            throw GitHistoryError.damagedCopy
        }

        let work = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: root, create: true
        )
        defer { try? FileManager.default.removeItem(at: work) }
        let git = try GitCommand(directory: work)
        guard git.succeeds(["init", "--quiet", "--template=", "--object-format=\(copy.index.objectFormat)", "."]) else {
            throw GitHistoryError.failed
        }
        for bundle in copy.index.bundles {
            guard git.succeeds(["bundle", "unbundle", copy.directory.appendingPathComponent(bundle.name).path]) else {
                throw GitHistoryError.damagedCopy
            }
        }
        let updates = Data(copy.index.refs.map { "create \($0.name) \($0.object)\n" }.joined().utf8)
        guard git.succeeds(["update-ref", "--stdin"], input: updates),
              Self.isObject(copy.index.head)
                ? git.succeeds(["update-ref", "--no-deref", "HEAD", copy.index.head])
                : git.succeeds(["symbolic-ref", "HEAD", copy.index.head]),
              git.succeeds(["fsck", "--connectivity-only", "--no-dangling", "--no-progress"]) else {
            throw GitHistoryError.damagedCopy
        }
        guard !Self.hasAnyGit(destination) else { throw GitHistoryError.alreadyHere }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: work.appendingPathComponent(ProjectFolderRules.gitName),
            to: destination.appendingPathComponent(ProjectFolderRules.gitName)
        )
        // Fills Git's list of files. A branch without commits has none.
        _ = try GitCommand(directory: destination).succeeds(["reset", "--quiet", "--mixed"])
    }

    // MARK: Names

    static func isObject(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isRef(_ value: String, under prefix: String) -> Bool {
        value.hasPrefix(prefix) && value.utf8.count <= 1_024 && !value.contains("..")
            && !value.unicodeScalars.contains { $0.value <= 0x20 || $0.value == 0x7F || "~^:?*[\\".unicodeScalars.contains($0) }
    }

    static func isSafeRepositoryPath(_ path: String) -> Bool {
        ProjectFolderRules.isValidPath(path) && !ProjectFolderRules.isGenerated(path)
            && path.split(separator: "/").first.map(String.init) != ProjectFolderRules.gitHistoryName
    }

    /// Readable, and unique for the path.
    static func directoryName(for repository: String) -> String {
        guard !repository.isEmpty else { return "main" }
        let hash = repository.precomposedStringWithCanonicalMapping.utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        return String((repository as NSString).lastPathComponent.prefix(40)) + "-" + String(format: "%016llx", hash)
    }
}

/// Runs the system's Git without the owner's settings, hooks or network.
private struct GitCommand {
    private static let candidates = [
        "/var/db/xcode_select_link/usr/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"
    ]
    private let executable: URL
    private let directory: URL

    init(directory: URL) throws {
        // `/usr/bin/git` is avoided: without the tools it opens an install window.
        guard let path = Self.candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw GitHistoryError.gitMissing
        }
        executable = URL(fileURLWithPath: path)
        self.directory = directory
    }

    func succeeds(_ arguments: [String], input: Data? = nil) -> Bool { (try? run(arguments, input: input)) != nil }

    func text(_ arguments: [String], input: Data? = nil) throws -> String {
        String(decoding: try run(arguments, input: input), as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func run(_ arguments: [String], input: Data?) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "gc.auto=0",
            "-c", "maintenance.auto=false", "-c", "pack.threads=2", "-c", "core.quotePath=false"
        ] + arguments
        process.currentDirectoryURL = directory
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1",
            // Never climbs into a repository that merely contains this folder.
            "GIT_CEILING_DIRECTORIES": directory.deletingLastPathComponent().path
        ]
        process.qualityOfService = .utility
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A file rather than a pipe: no writer can block while output waits.
        var inputFile: URL?
        defer { inputFile.map { try? FileManager.default.removeItem(at: $0) } }
        if let input {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try input.write(to: file)
            inputFile = file
            process.standardInput = try FileHandle(forReadingFrom: file)
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GitHistoryError.failed }
        return data
    }
}

/// One Git history job at a time, off the coordinator.
actor GitHistoryQueue {
    static let shared = GitHistoryQueue()

    /// Saves every repository that has something new. One that fails does not
    /// stop the others; the first failure is reported at the end.
    func saveAll(in store: GitHistoryStore) throws {
        var failure: Error?
        for repository in store.repositories() where !Task.isCancelled {
            do { try store.save(repository) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    func restore(_ repository: String, in store: GitHistoryStore) throws { try store.restore(repository) }
}
#endif
