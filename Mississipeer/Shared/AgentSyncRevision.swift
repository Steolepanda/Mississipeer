import CryptoKit
import Darwin
import Foundation

/// DEC-0024. These private records are local coordination data, never signed
/// manifests or peer messages. Public output contains only opaque keys.
struct AgentSyncRevision: Codable, Sendable {
    var schemaVersion = 1
    var folder: UUID
    var binding: String
    var origin: String
    var peers: [String]
    var files: [File]

    struct File: Codable, Equatable, Sendable {
        var path: String
        var version: [String]
        var deleted: Bool
        var size: Int64
        var blocksHash: Data?
        var blockCount: Int = 1

        // The pinned REST API omits block size but reports block count. That
        // count selects the indexed size even when the scanner retained an
        // older size after growth/shrink. One-block candidates hash identically.
        var blockSize: Int? {
            guard size >= 0, blockCount > 0 else { return nil }
            for exponent in 17...24 {
                let candidate = 1 << exponent
                let count: Int64 = size == 0 ? 1 : (size - 1) / Int64(candidate) + 1
                if count == Int64(blockCount) { return candidate }
            }
            return nil
        }
    }

    var id: String { get throws { try AgentSyncKey.digest(JSONEncoder.agentJSON.encode(self)) } }

    func validate() throws {
        guard schemaVersion == 1, !files.isEmpty, files.count <= 256,
              Set(files.map(\.path)).count == files.count,
              Set(peers).count == peers.count,
              ([binding, origin] + peers).allSatisfy(AgentSyncKey.isValid),
              files.allSatisfy({ file in
                  Self.isSafePath(file.path) && file.path.utf8.count <= 4096
                    && !file.version.isEmpty && file.version.count <= 256
                    && Set(file.version).count == file.version.count
                    && file.version.allSatisfy { counter in
                        let parts = counter.split(separator: ":", omittingEmptySubsequences: false)
                        return parts.count == 2 && !parts[0].isEmpty && UInt64(parts[1]) != nil
                    }
                    && file.size >= 0 && file.blockCount >= 0
                    && (file.deleted || (file.blocksHash?.count == 32 && file.blockSize != nil))
              }) else { throw AgentSyncFailure.invalidRevision }
    }

    static func isSafePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.value == 0 }) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }), let first = parts.first else { return false }
        let bytes = Array(first.utf8)
        return !(bytes.count >= 2 && ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0])) && bytes[1] == 58)
    }
}

enum AgentSyncKey {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func of(_ value: String) -> String { digest(Data(value.utf8)) }
    static func isValid(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum AgentSyncFailure: String, Error, Codable {
    case usage, unavailable, unknownFolder, unsafePath, invalidRevision, revisionStoreFull
    case unindexedChange, superseded, membershipChanged, noPeers, timeout, cancelled
    case configurationChanged, folderError
    case folderHeld, holdNotFound

    var exitCode: Int32 {
        switch self {
        case .usage: 64
        case .timeout: 2
        case .superseded, .unindexedChange, .holdNotFound: 4
        case .invalidRevision, .unsafePath: 5
        case .cancelled: 130
        default: 3
        }
    }
}

extension JSONEncoder {
    static var agentJSON: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

/// Open each component without following symlinks, then compare Syncthing's
/// v2.1.2 aggregate block hash against actual bytes. Size/mtime alone can miss
/// edits, including edits made with the original timestamp restored.
enum AgentSyncFileBytes {
    static func matches(_ file: AgentSyncRevision.File, under root: URL) throws -> Bool {
        let parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard root.isFileURL, AgentSyncRevision.isSafePath(file.path) else { throw AgentSyncFailure.unsafePath }
        var descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw AgentSyncFailure.unsafePath }
        defer { close(descriptor) }
        for (index, part) in parts.enumerated() {
            let final = index == parts.count - 1
            let next = openat(descriptor, part, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (final ? 0 : O_DIRECTORY))
            if next < 0 {
                if errno == ENOENT { return file.deleted }
                throw AgentSyncFailure.unsafePath
            }
            close(descriptor)
            descriptor = next
        }
        if file.deleted { return false }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw AgentSyncFailure.unsafePath
        }
        guard before.st_size == file.size else { return false }
        guard let blockSize = file.blockSize else { throw AgentSyncFailure.invalidRevision }
        var aggregate = SHA256()
        var remaining = file.size
        if remaining == 0 { aggregate.update(data: Data(SHA256.hash(data: Data()))) }
        while remaining > 0 {
            try Task.checkCancellation()
            var block = Data(count: Int(min(remaining, Int64(blockSize))))
            let count = block.count
            let success = block.withUnsafeMutableBytes { buffer -> Bool in
                var offset = 0
                while offset < count {
                    let n = read(descriptor, buffer.baseAddress!.advanced(by: offset), count - offset)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    offset += n
                }
                return true
            }
            guard success else { return false }
            aggregate.update(data: Data(SHA256.hash(data: block)))
            remaining -= Int64(count)
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0 else { return false }
        return before.st_ino == after.st_ino && before.st_size == after.st_size
            && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
            && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
            && before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec
            && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
            && Data(aggregate.finalize()) == file.blocksHash
    }
}

actor AgentSyncRevisionStore {
    private let directory: URL
    init(directory: URL) { self.directory = directory }

    func requireOutsideSyncedRoots(_ roots: [URL]) throws {
        let tokenPath = directory.standardizedFileURL.resolvingSymlinksInPath().path
        for root in roots {
            let path = root.standardizedFileURL.resolvingSymlinksInPath().path
            let prefix = path.hasSuffix("/") ? path : path + "/"
            guard tokenPath != path, !tokenPath.hasPrefix(prefix) else { throw AgentSyncFailure.unsafePath }
        }
    }

    private func openDirectory() throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw AgentSyncFailure.unsafePath }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw AgentSyncFailure.unsafePath
        }
        return fd
    }

    func save(_ revision: AgentSyncRevision) throws -> String {
        try revision.validate()
        let data = try JSONEncoder.agentJSON.encode(revision)
        guard data.count <= 1024 * 1024 else { throw AgentSyncFailure.invalidRevision }
        let id = try revision.id
        let dir = try openDirectory()
        defer { close(dir) }
        guard flock(dir, LOCK_EX) == 0 else { throw AgentSyncFailure.unavailable }
        defer { _ = flock(dir, LOCK_UN) }
        if faccessat(dir, id + ".json", F_OK, AT_SYMLINK_NOFOLLOW) == 0 {
            guard try load(id).id == id else { throw AgentSyncFailure.invalidRevision }
            return id
        }
        guard try FileManager.default.contentsOfDirectory(atPath: directory.path).count < 512 else {
            throw AgentSyncFailure.revisionStoreFull
        }
        // Publish only a complete record; readers can never see a partial write.
        let temporary = UUID().uuidString + ".tmp"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentSyncFailure.unsafePath }
        defer { close(fd); unlinkat(dir, temporary, 0) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw AgentSyncFailure.unavailable }
                offset += n
            }
        }
        guard fsync(fd) == 0, renameat(dir, temporary, dir, id + ".json") == 0 else {
            throw AgentSyncFailure.unavailable
        }
        return id
    }

    func load(_ id: String) throws -> AgentSyncRevision {
        guard AgentSyncKey.isValid(id) else { throw AgentSyncFailure.invalidRevision }
        let dir = try openDirectory()
        defer { close(dir) }
        let fd = openat(dir, id + ".json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw AgentSyncFailure.invalidRevision }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_size <= 1024 * 1024,
              let data = try handle.readToEnd() else { throw AgentSyncFailure.invalidRevision }
        let revision = try JSONDecoder().decode(AgentSyncRevision.self, from: data)
        try revision.validate()
        guard try revision.id == id else { throw AgentSyncFailure.invalidRevision }
        return revision
    }

    func forget(_ id: String) throws {
        guard AgentSyncKey.isValid(id) else { throw AgentSyncFailure.invalidRevision }
        let dir = try openDirectory()
        defer { close(dir) }
        guard unlinkat(dir, id + ".json", 0) == 0 else { throw AgentSyncFailure.invalidRevision }
    }
}
