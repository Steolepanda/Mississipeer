import Foundation
import PeerSyncKit

/// The rules for making items online only again: removing this device's copy
/// of files that stay on other devices (DEC-0032).
///
/// The order is what keeps it safe. Every file is checked first: this device's
/// copy must be exactly the version the folder agrees on, with no unsynced
/// change, and a device that keeps the whole folder must be connected and hold that
/// version. Only such devices count, because the engine's holder list also names
/// devices that made the file online only themselves: the share's source, unless it
/// uses selective sync, and devices that say they have a full copy
/// (`FolderCopyAnnouncement`, DEC-0060). Then the paths
/// are ignored, and only once the engine has recorded each file as ignored, which
/// peers see as "not here" rather than "deleted", is the file removed. A file
/// that changes between the check and the removal is kept and chosen again.
enum SelectiveEviction {
    /// At most this many local files are removed in one request.
    static let maximumFiles = 10_000
    /// How long to wait for the engine to record the ignore before giving up
    /// and putting everything back.
    static let confirmationTimeout: Duration = .seconds(30)
    /// How often to ask whether the ignore has been recorded.
    static let confirmationPollInterval: Duration = .milliseconds(500)

    /// One file on this device that a removal would delete.
    struct LocalFile: Hashable, Sendable {
        var relativePath: String
        var url: URL
        var fingerprint: Fingerprint
    }

    /// What must still match at the moment of removal.
    struct Fingerprint: Hashable, Sendable {
        var byteCount: Int64
        var modifiedAt: Date
        var fileNumber: UInt64?
    }

    /// Every regular file at or under `paths`, with the same visibility rules as
    /// the browser: hidden items (Syncthing's own and its temporary files) and
    /// symbolic links are skipped. Package contents are listed file by file,
    /// because that is how Syncthing tracks them.
    static func localFiles(under paths: [String], root: URL) throws -> [LocalFile] {
        let rootURL = root.standardizedFileURL
        var files: [LocalFile] = []
        var seen = Set<String>()
        for path in paths {
            let url = rootURL.appendingPathComponent(path)
            guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]),
                  values.isSymbolicLink != true else { continue }
            if values.isRegularFile == true {
                if seen.insert(path).inserted, let file = localFile(at: url, relativePath: path) { files.append(file) }
                continue
            }
            guard values.isDirectory == true,
                  let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }
            for case let child as URL in enumerator {
                guard let childValues = try? child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      childValues.isSymbolicLink != true, childValues.isRegularFile == true else { continue }
                let relative = FolderBrowserListing.relativePath(of: child, root: rootURL)
                guard !relative.isEmpty, seen.insert(relative).inserted,
                      let file = localFile(at: child, relativePath: relative) else { continue }
                files.append(file)
                if files.count > maximumFiles { throw SelectiveEvictionError.tooManyFiles }
            }
        }
        return files
    }

    /// The visible items directly in the folder.
    static func topLevelNames(in root: URL?) -> [String] {
        guard let root else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    static func fingerprint(of url: URL) -> Fingerprint? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return Fingerprint(
            byteCount: size.int64Value,
            modifiedAt: modified,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }

    /// Why this file's copy must not be removed, or nil when it is safe.
    /// `trustedHolders` are the devices known to keep full contents.
    static func problem(with file: LocalFile, info: SyncthingFileDTO, localDeviceID: String,
                        trustedHolders: Set<String>) -> SelectiveEvictionError? {
        let name = file.url.lastPathComponent
        guard let global = info.global, global.deleted != true, global.invalid != true,
              let globalVersion = global.version, !globalVersion.isEmpty else {
            return .notOnAnotherDevice(name)
        }
        guard let local = info.local, local.deleted != true, local.ignored != true,
              local.invalid != true, local.mustRescan != true,
              let localVersion = local.version, Set(localVersion) == Set(globalVersion) else {
            return .unsyncedChanges(name)
        }
        // The engine's record must describe the bytes on disk; otherwise an
        // edit has not been scanned yet.
        if let size = local.size, size != file.fingerprint.byteCount { return .unsyncedChanges(name) }
        if let modified = local.modified, abs(modified.timeIntervalSince(file.fingerprint.modifiedAt)) >= 1 {
            return .unsyncedChanges(name)
        }
        // The engine lists connected devices whose record has this version,
        // including ones that only keep it online only, so not all of them count.
        let holders = (info.availability ?? []).filter {
            $0.id != localDeviceID && $0.fromTemporary != true && trustedHolders.contains($0.id)
        }
        return holders.isEmpty ? .notOnAnotherDevice(name) : nil
    }

    /// Splits files into those safe to remove and those to keep, each kept file
    /// with its reason. Removing a whole folder keeps the few files that cannot
    /// go (open, unsynced, or missing on the source) instead of refusing them all.
    static func partition(
        _ files: [LocalFile], folderID: String, localDeviceID: String, trustedHolders: Set<String>,
        daemon: some SelectiveEvictionDaemon
    ) async throws -> (removable: [LocalFile], kept: [(file: LocalFile, reason: SelectiveEvictionError)]) {
        guard !trustedHolders.isEmpty else { throw SelectiveEvictionError.noSource }
        var removable: [LocalFile] = []
        var kept: [(file: LocalFile, reason: SelectiveEvictionError)] = []
        for file in files {
            let info = try await daemon.fileInfo(folderID: folderID, relativePath: file.relativePath)
            if let problem = problem(with: file, info: info, localDeviceID: localDeviceID, trustedHolders: trustedHolders) {
                kept.append((file, problem))
            } else {
                removable.append(file)
            }
        }
        return (removable, kept)
    }

    /// Checks every file against the engine's records; throws the first problem.
    static func verify(
        _ files: [LocalFile], folderID: String, localDeviceID: String, trustedHolders: Set<String>,
        daemon: some SelectiveEvictionDaemon
    ) async throws {
        guard !trustedHolders.isEmpty else { throw SelectiveEvictionError.noSource }
        for file in files {
            let info = try await daemon.fileInfo(folderID: folderID, relativePath: file.relativePath)
            if let problem = problem(with: file, info: info, localDeviceID: localDeviceID, trustedHolders: trustedHolders) {
                throw problem
            }
        }
    }

    /// Scans the changed paths and waits until the engine records every file as
    /// ignored. Throws `notConfirmed` after `confirmationTimeout`.
    static func waitUntilRecordedAsIgnored(
        _ files: [LocalFile], folderID: String, scanPaths: [String], daemon: some SelectiveEvictionDaemon
    ) async throws {
        guard !files.isEmpty else { return }
        try await daemon.scan(folderID: folderID, relativePaths: scanPaths)
        var remaining = files.map(\.relativePath)
        let deadline = ContinuousClock.now + confirmationTimeout
        while true {
            var stillWaiting: [String] = []
            for path in remaining {
                let info = try await daemon.fileInfo(folderID: folderID, relativePath: path)
                if !isRecordedAsIgnored(info) { stillWaiting.append(path) }
            }
            remaining = stillWaiting
            if remaining.isEmpty { return }
            guard ContinuousClock.now < deadline else { throw SelectiveEvictionError.notConfirmed }
            try await Task.sleep(for: confirmationPollInterval)
        }
    }

    /// Whether the engine now records this file as ignored and not deleted, which
    /// is what peers receive: "this device does not have it".
    static func isRecordedAsIgnored(_ info: SyncthingFileDTO) -> Bool {
        guard let local = info.local else { return false }
        return local.ignored == true && local.deleted != true
    }

    /// Removes each file whose fingerprint still matches. Returns the paths that
    /// changed in the meantime and were kept.
    static func removeUnchanged(_ files: [LocalFile]) -> [String] {
        var changed: [String] = []
        for file in files {
            guard fingerprint(of: file.url) == file.fingerprint else {
                changed.append(file.relativePath)
                continue
            }
            do {
                try FileManager.default.removeItem(at: file.url)
            } catch {
                changed.append(file.relativePath)
            }
        }
        return changed
    }

    /// Removes directories under `paths` that are now empty, deepest first. A
    /// directory holding anything, hidden items included, is kept; the folder
    /// root is never removed.
    static func removeEmptyDirectories(under paths: [String], root: URL) {
        let rootURL = root.standardizedFileURL
        var directories: [URL] = []
        for path in paths where !path.isEmpty {
            let url = rootURL.appendingPathComponent(path)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            directories.append(url)
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                for case let child as URL in enumerator {
                    guard let childValues = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                          childValues.isDirectory == true, childValues.isSymbolicLink != true else { continue }
                    directories.append(child)
                }
            }
        }
        for directory in directories.sorted(by: { $0.path.count > $1.path.count }) {
            guard directory.standardizedFileURL.path != rootURL.path,
                  (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true else { continue }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func localFile(at url: URL, relativePath: String) -> LocalFile? {
        fingerprint(of: url).map { LocalFile(relativePath: relativePath, url: url, fingerprint: $0) }
    }
}

/// The engine calls removal needs; the REST client provides them.
protocol SelectiveEvictionDaemon: Sendable {
    func fileInfo(folderID: String, relativePath: String) async throws -> SyncthingFileDTO
    func scan(folderID: String, relativePaths: [String]) async throws
}

extension SyncthingRESTClient: SelectiveEvictionDaemon {}

enum SelectiveEvictionError: LocalizedError, Equatable {
    case notSelective
    case sourceFolder
    case paused
    case busy
    case noSource
    case settling
    case tooManyFiles
    case inUse(String)
    case notOnAnotherDevice(String)
    case unsyncedChanges(String)
    case notConfirmed
    case changedDuringRemoval(Int)
    /// Some downloads were removed; `count` files were kept, the first for `reason`.
    case keptSome(count: Int, reason: String)

    var errorDescription: String? {
        switch self {
        case .notSelective:
            "Only folders with selective sync can make files online only."
        case .sourceFolder:
            "A Send Only folder never downloads, so its files cannot be made online only."
        case .paused:
            "Resume the folder first, then try again."
        case .busy:
            "This folder is already removing downloads. Try again in a moment."
        case .noSource:
            "No other device has said that it keeps this whole folder, so nothing was removed. Open the current version of Mississipeer on a device that has everything, with selective sync off for this folder, then try again."
        case .settling:
            "Selective sync was just turned on. Mississipeer first tells your other devices; try again in half a minute."
        case .tooManyFiles:
            "That is more than \(SelectiveEviction.maximumFiles.formatted()) files. Choose a smaller folder."
        case let .inUse(name):
            "“\(name)” is open. Close it, then try again."
        case let .notOnAnotherDevice(name):
            "“\(name)” can be removed only while a device that keeps this whole folder is connected and has it, so its download was kept."
        case let .unsyncedChanges(name):
            "“\(name)” has changes that have not synced yet, so its download was kept."
        case .notConfirmed:
            "Sync did not confirm the change in time, so nothing was removed."
        case let .changedDuringRemoval(count):
            count == 1
                ? "One file changed while it was being removed, so it was kept."
                : "\(count) files changed while they were being removed, so they were kept."
        case let .keptSome(count, reason):
            (count == 1 ? "The other downloads were removed; one file was kept. " : "The other downloads were removed; \(count.formatted()) files were kept. ") + reason
        }
    }
}
