import CryptoKit
import Darwin
import Foundation

struct SelectiveManagedLibraryBinding: Sendable, Equatable {
    let folderID: String
    let libraryID: UUID
    let rootURL: URL
    let bindingGeneration: Int64
}

protocol SelectiveManagedLibraryBindingProviding: Sendable {
    func binding(for identity: SelectiveFileIdentity) async throws -> SelectiveManagedLibraryBinding
    func isCurrent(_ binding: SelectiveManagedLibraryBinding) async -> Bool
    func isSourceOriginal(_ identity: SelectiveFileIdentity, binding: SelectiveManagedLibraryBinding) async -> Bool
    /// Reserves the binding against disconnect/repoint and source-origin changes
    /// until the returned lease is released. A Boolean recheck alone cannot
    /// serialize independent configuration writers with a filesystem rename.
    func acquireMutationLease(for identity: SelectiveFileIdentity,
                              binding: SelectiveManagedLibraryBinding) async throws -> SelectiveManagedLibraryMutationLease?
}

final class SelectiveManagedLibraryMutationLease: @unchecked Sendable {
    private let releaseAction: @Sendable () async -> Void
    private let lock = NSLock()
    private var released = false

    init(release: @escaping @Sendable () async -> Void) { releaseAction = release }

    func release() {
        guard claimRelease() else { return }
        let action = releaseAction
        Task { await action() }
    }

    func releaseAndWait() async {
        guard claimRelease() else { return }
        await releaseAction()
    }

    private func claimRelease() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { return false }
        released = true
        return true
    }

    deinit { release() }
}

enum SelectiveCacheFileSafetyError: Error, Equatable {
    case invalidPath
    case unsupportedPathCharacter
    case staleBinding
    case sourceOriginal
    case activeUse
    case partialFile
    case notRegularFile
    case symlinkOrTraversal
    case changedSinceAcquisition
    case unsafeQuarantine
    case crossVolumeQuarantine
    case quarantineMissing
    case destinationExists
    case fileOperationFailed
}

enum SelectiveQuarantinePolicy {
    static let directoryName = ".mississipeer-cache-quarantine"
    static let ignorePattern = "/.mississipeer-cache-quarantine/"

    static func relativeName(for operationID: UUID) -> String {
        "\(directoryName)/item-\(operationID.uuidString.lowercased())"
    }

    static func isSupportedPath(_ path: String) -> Bool {
        SelectiveFileIdentity.isSupportedRelativePath(path)
    }

    static func isSyncthingPartialPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { component in
            component.hasPrefix(".syncthing.") || component.hasPrefix("~syncthing~")
        }
    }
}

/// Descriptor-relative cache file movement. Every component is opened with
/// O_NOFOLLOW; the original file is renamed into a mode-0700 same-volume
/// quarantine with RENAME_EXCL, then its inode and digest are checked again.
/// No pathname-only lstat/unlink sequence is used.
actor SelectiveCacheFileSafety: SelectiveQuarantineBoundary {
    private let bindings: any SelectiveManagedLibraryBindingProviding
    private let leases: SelectiveFileUseLeaseRegistry
    private let quarantineIsIgnored: @Sendable (String) async -> Bool
    private let beforeFinalUnlinkCheck: @Sendable () async -> Void
    private var removalLeases: [UUID: SelectiveFileRemovalLease] = [:]
    private var bindingLeases: [UUID: SelectiveManagedLibraryMutationLease] = [:]

    init(
        bindings: any SelectiveManagedLibraryBindingProviding,
        leases: SelectiveFileUseLeaseRegistry = .shared,
        quarantineIsIgnored: @escaping @Sendable (String) async -> Bool,
        beforeFinalUnlinkCheck: @escaping @Sendable () async -> Void = {}
    ) {
        self.bindings = bindings
        self.leases = leases
        self.quarantineIsIgnored = quarantineIsIgnored
        self.beforeFinalUnlinkCheck = beforeFinalUnlinkCheck
    }

    func quarantine(_ operation: SelectiveCacheOperation) async throws -> String {
        guard operation.fingerprint.isRemovablePeerCache else { throw SelectiveCacheFileSafetyError.changedSinceAcquisition }
        let identity = operation.identity
        guard SelectiveQuarantinePolicy.isSupportedPath(identity.relativePath) else {
            throw identity.relativePath.contains("\n") || identity.relativePath.contains("\r")
                ? SelectiveCacheFileSafetyError.unsupportedPathCharacter
                : SelectiveCacheFileSafetyError.invalidPath
        }
        guard !SelectiveQuarantinePolicy.isSyncthingPartialPath(identity.relativePath) else {
            throw SelectiveCacheFileSafetyError.partialFile
        }
        guard await quarantineIsIgnored(identity.folderID) else { throw SelectiveCacheFileSafetyError.unsafeQuarantine }
        let binding = try await bindings.binding(for: identity)
        try validate(binding, identity: identity)
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        guard let bindingLease = try await bindings.acquireMutationLease(for: identity, binding: binding) else {
            throw SelectiveCacheFileSafetyError.staleBinding
        }
        var movedToQuarantine = false
        defer { if !movedToQuarantine { bindingLease.release() } }
        guard !(await bindings.isSourceOriginal(identity, binding: binding)) else {
            throw SelectiveCacheFileSafetyError.sourceOriginal
        }
        guard let removalLease = await leases.beginRemoval(libraryID: identity.libraryID,
                                                            relativePath: identity.relativePath) else {
            throw SelectiveCacheFileSafetyError.activeUse
        }
        defer { if !movedToQuarantine { removalLease.release() } }

        let rootFD = try openDirectoryChain(binding.rootURL)
        defer { close(rootFD) }
        let segments = identity.relativePath.split(separator: "/").map(String.init)
        guard let leaf = segments.last else { throw SelectiveCacheFileSafetyError.invalidPath }
        let parentFD = try openDirectoryComponents(segments.dropLast(), under: rootFD)
        defer { close(parentFD) }
        let quarantineName = "item-\(operation.id.uuidString.lowercased())"
        guard operation.quarantineName == SelectiveQuarantinePolicy.relativeName(for: operation.id) else {
            throw SelectiveCacheFileSafetyError.unsafeQuarantine
        }

        let sourceFD = openat(parentFD, leaf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if sourceFD < 0, errno == ENOENT {
            let quarantineFD = try openExistingQuarantineDirectory(rootFD: rootFD)
            defer { close(quarantineFD) }
            let quarantinedFD = openat(quarantineFD, quarantineName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard quarantinedFD >= 0 else { throw SelectiveCacheFileSafetyError.quarantineMissing }
            defer { close(quarantinedFD) }
            guard try fingerprint(fd: quarantinedFD, origin: .peerDownload) == operation.fingerprint,
                  await bindings.isCurrent(binding) else {
                throw SelectiveCacheFileSafetyError.changedSinceAcquisition
            }
            movedToQuarantine = true
            removalLeases[operation.id] = removalLease
            bindingLeases[operation.id] = bindingLease
            return SelectiveQuarantinePolicy.relativeName(for: operation.id)
        }
        guard sourceFD >= 0 else {
            throw errno == ELOOP ? SelectiveCacheFileSafetyError.symlinkOrTraversal : SelectiveCacheFileSafetyError.fileOperationFailed
        }
        defer { close(sourceFD) }
        guard try fingerprint(fd: sourceFD, origin: .peerDownload) == operation.fingerprint else {
            throw SelectiveCacheFileSafetyError.changedSinceAcquisition
        }

        let quarantineFD = try openQuarantineDirectory(rootFD: rootFD)
        defer { close(quarantineFD) }
        var rootInfo = stat()
        var quarantineInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, fstat(quarantineFD, &quarantineInfo) == 0 else {
            throw SelectiveCacheFileSafetyError.fileOperationFailed
        }
        guard rootInfo.st_dev == quarantineInfo.st_dev else { throw SelectiveCacheFileSafetyError.crossVolumeQuarantine }
        var existingQuarantine = stat()
        if fstatat(quarantineFD, quarantineName, &existingQuarantine, AT_SYMLINK_NOFOLLOW) == 0 {
            throw SelectiveCacheFileSafetyError.destinationExists
        }
        guard errno == ENOENT else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        let moved = renameatx_np(parentFD, leaf, quarantineFD, quarantineName, UInt32(RENAME_EXCL))
        guard moved == 0 else {
            if errno == EEXIST { throw SelectiveCacheFileSafetyError.destinationExists }
            if errno == ELOOP { throw SelectiveCacheFileSafetyError.symlinkOrTraversal }
            throw SelectiveCacheFileSafetyError.fileOperationFailed
        }
        movedToQuarantine = true
        removalLeases[operation.id] = removalLease
        bindingLeases[operation.id] = bindingLease

        let quarantinedFD = openat(quarantineFD, quarantineName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard quarantinedFD >= 0 else { throw SelectiveCacheFileSafetyError.quarantineMissing }
        defer { close(quarantinedFD) }
        let movedFingerprint = try fingerprint(fd: quarantinedFD, origin: .peerDownload)
        guard movedFingerprint == operation.fingerprint else { throw SelectiveCacheFileSafetyError.changedSinceAcquisition }
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        return "\(SelectiveQuarantinePolicy.directoryName)/\(quarantineName)"
    }

    func unlinkVerifiedQuarantine(_ operation: SelectiveCacheOperation) async throws {
        guard let name = operation.quarantineName,
              name == SelectiveQuarantinePolicy.relativeName(for: operation.id) else {
            throw SelectiveCacheFileSafetyError.quarantineMissing
        }
        let binding = try await bindings.binding(for: operation.identity)
        try validate(binding, identity: operation.identity)
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        try await retainMutationLeases(operation, binding: binding)
        guard await quarantineIsIgnored(operation.identity.folderID) else { throw SelectiveCacheFileSafetyError.unsafeQuarantine }
        let rootFD = try openDirectoryChain(binding.rootURL)
        defer { close(rootFD) }
        let quarantineFD = try openExistingQuarantineDirectory(rootFD: rootFD)
        defer { close(quarantineFD) }
        let leaf = String(name.dropFirst(SelectiveQuarantinePolicy.directoryName.count + 1))
        guard !leaf.isEmpty, !leaf.contains("/") else { throw SelectiveCacheFileSafetyError.invalidPath }
        let itemFD = openat(quarantineFD, leaf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard itemFD >= 0 else { throw SelectiveCacheFileSafetyError.quarantineMissing }
        defer { close(itemFD) }
        guard try fingerprint(fd: itemFD, origin: .peerDownload) == operation.fingerprint else {
            throw SelectiveCacheFileSafetyError.changedSinceAcquisition
        }
        // Test seam deliberately runs before the final named-entry check. The
        // final check and unlink have no suspension point between them.
        await beforeFinalUnlinkCheck()
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        var openedInfo = stat()
        var namedInfo = stat()
        guard fstat(itemFD, &openedInfo) == 0,
              fstatat(quarantineFD, leaf, &namedInfo, AT_SYMLINK_NOFOLLOW) == 0,
              openedInfo.st_dev == namedInfo.st_dev, openedInfo.st_ino == namedInfo.st_ino,
              openedInfo.st_nlink == 1,
              try fingerprint(fd: itemFD, origin: .peerDownload) == operation.fingerprint else {
            throw SelectiveCacheFileSafetyError.changedSinceAcquisition
        }
        guard unlinkat(quarantineFD, leaf, 0) == 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        await releaseMutationLeases(operation.id)
    }

    func restoreWithoutOverwrite(_ operation: SelectiveCacheOperation) async throws {
        guard let name = operation.quarantineName,
              name == SelectiveQuarantinePolicy.relativeName(for: operation.id) else {
            throw SelectiveCacheFileSafetyError.quarantineMissing
        }
        let identity = operation.identity
        let binding = try await bindings.binding(for: identity)
        try validate(binding, identity: identity)
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        try await retainMutationLeases(operation, binding: binding)
        let rootFD = try openDirectoryChain(binding.rootURL)
        defer { close(rootFD) }
        let quarantineLeaf = String(name.dropFirst(SelectiveQuarantinePolicy.directoryName.count + 1))
        let segments = identity.relativePath.split(separator: "/").map(String.init)
        guard let leaf = segments.last else { throw SelectiveCacheFileSafetyError.invalidPath }
        let parentFD = try openDirectoryComponents(segments.dropLast(), under: rootFD)
        defer { close(parentFD) }
        let rawQuarantineFD = openat(rootFD, SelectiveQuarantinePolicy.directoryName,
                                     O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if rawQuarantineFD < 0 {
            guard errno == ENOENT else { throw SelectiveCacheFileSafetyError.unsafeQuarantine }
            try verifyOriginalAt(parentFD: parentFD, leaf: leaf, fingerprint: operation.fingerprint)
            await releaseMutationLeases(operation.id)
            return
        }
        close(rawQuarantineFD)
        let quarantineFD = try openExistingQuarantineDirectory(rootFD: rootFD)
        defer { close(quarantineFD) }
        var destinationInfo = stat()
        guard fstatat(parentFD, leaf, &destinationInfo, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw SelectiveCacheFileSafetyError.destinationExists
        }
        let itemFD = openat(quarantineFD, quarantineLeaf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if itemFD < 0 {
            guard errno == ENOENT else { throw SelectiveCacheFileSafetyError.quarantineMissing }
            try verifyOriginalAt(parentFD: parentFD, leaf: leaf, fingerprint: operation.fingerprint)
            await releaseMutationLeases(operation.id)
            return
        }
        defer { close(itemFD) }
        guard try fingerprint(fd: itemFD, origin: .peerDownload) == operation.fingerprint else {
            throw SelectiveCacheFileSafetyError.changedSinceAcquisition
        }
        guard await bindings.isCurrent(binding) else { throw SelectiveCacheFileSafetyError.staleBinding }
        let result = renameatx_np(quarantineFD, quarantineLeaf, parentFD, leaf, UInt32(RENAME_EXCL))
        guard result == 0 else {
            throw errno == EEXIST ? SelectiveCacheFileSafetyError.destinationExists : SelectiveCacheFileSafetyError.fileOperationFailed
        }
        await releaseMutationLeases(operation.id)
    }

    private func retainMutationLeases(_ operation: SelectiveCacheOperation,
                                      binding: SelectiveManagedLibraryBinding) async throws {
        var acquiredBindingLease = false
        if bindingLeases[operation.id] == nil {
            guard let lease = try await bindings.acquireMutationLease(for: operation.identity, binding: binding) else {
                throw SelectiveCacheFileSafetyError.staleBinding
            }
            bindingLeases[operation.id] = lease
            acquiredBindingLease = true
        }
        if removalLeases[operation.id] == nil {
            guard let lease = await leases.beginRemoval(libraryID: operation.identity.libraryID,
                                                        relativePath: operation.identity.relativePath) else {
                if acquiredBindingLease, let bindingLease = bindingLeases.removeValue(forKey: operation.id) {
                    await bindingLease.releaseAndWait()
                }
                throw SelectiveCacheFileSafetyError.activeUse
            }
            removalLeases[operation.id] = lease
        }
    }

    private func releaseMutationLeases(_ operationID: UUID) async {
        if let lease = removalLeases.removeValue(forKey: operationID) {
            await lease.releaseAndWait()
        }
        if let lease = bindingLeases.removeValue(forKey: operationID) {
            await lease.releaseAndWait()
        }
    }

    func fingerprintForTesting(at fileURL: URL) throws -> SelectiveAcquiredFingerprint {
        let parent = fileURL.deletingLastPathComponent()
        let parentFD = try openDirectoryChain(parent)
        defer { close(parentFD) }
        let fd = openat(parentFD, fileURL.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        defer { close(fd) }
        return try fingerprint(fd: fd, origin: .peerDownload)
    }

    private func validate(_ binding: SelectiveManagedLibraryBinding, identity: SelectiveFileIdentity) throws {
        guard binding.libraryID == identity.libraryID, binding.folderID == identity.folderID,
              binding.rootURL.isFileURL, binding.rootURL.path.hasPrefix("/") else {
            throw SelectiveCacheFileSafetyError.staleBinding
        }
    }

    private func openQuarantineDirectory(rootFD: Int32) throws -> Int32 {
        if mkdirat(rootFD, SelectiveQuarantinePolicy.directoryName, mode_t(0o700)) != 0 && errno != EEXIST {
            throw SelectiveCacheFileSafetyError.fileOperationFailed
        }
        return try openExistingQuarantineDirectory(rootFD: rootFD)
    }

    private func verifyOriginalAt(parentFD: Int32, leaf: String,
                                  fingerprint expected: SelectiveAcquiredFingerprint) throws {
        let originalFD = openat(parentFD, leaf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard originalFD >= 0 else { throw SelectiveCacheFileSafetyError.quarantineMissing }
        defer { close(originalFD) }
        guard try fingerprint(fd: originalFD, origin: .peerDownload) == expected else {
            throw SelectiveCacheFileSafetyError.changedSinceAcquisition
        }
    }

    private func openExistingQuarantineDirectory(rootFD: Int32) throws -> Int32 {
        let fd = openat(rootFD, SelectiveQuarantinePolicy.directoryName, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw SelectiveCacheFileSafetyError.unsafeQuarantine }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (info.st_mode & mode_t(0o777)) == mode_t(0o700), info.st_uid == geteuid() else {
            close(fd)
            throw SelectiveCacheFileSafetyError.unsafeQuarantine
        }
        return fd
    }

    private func openDirectoryChain(_ url: URL) throws -> Int32 {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix("/"), !path.utf8.contains(0), !path.contains("\n"), !path.contains("\r") else {
            throw SelectiveCacheFileSafetyError.invalidPath
        }
        let root = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        var current = root
        let components = path.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return root }
        for component in components {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            if current != root { close(current) }
            guard next >= 0 else {
                let openError = errno
                close(root)
                throw openError == ELOOP ? SelectiveCacheFileSafetyError.symlinkOrTraversal : SelectiveCacheFileSafetyError.fileOperationFailed
            }
            current = next
        }
        close(root)
        return current
    }

    private func openDirectoryComponents<S: Sequence>(_ components: S, under rootFD: Int32) throws -> Int32 where S.Element == String {
        let duplicate = dup(rootFD)
        guard duplicate >= 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        var current = duplicate
        for component in components {
            guard !component.isEmpty, component != ".", component != "..", !component.utf8.contains(0), !component.contains("\\") else {
                close(current)
                throw SelectiveCacheFileSafetyError.invalidPath
            }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            close(current)
            guard next >= 0 else {
                throw errno == ELOOP ? SelectiveCacheFileSafetyError.symlinkOrTraversal : SelectiveCacheFileSafetyError.fileOperationFailed
            }
            current = next
        }
        return current
    }

    private func fingerprint(fd: Int32, origin: SelectiveAcquisitionOrigin) throws -> SelectiveAcquiredFingerprint {
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        guard (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), before.st_nlink == 1 else {
            throw SelectiveCacheFileSafetyError.notRegularFile
        }
        guard lseek(fd, 0, SEEK_SET) >= 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(fd, bytes.baseAddress, bytes.count)
            }
            if count == 0 { break }
            guard count > 0 else { throw SelectiveCacheFileSafetyError.fileOperationFailed }
            hasher.update(data: Data(buffer[0..<count]))
        }
        var after = stat()
        guard fstat(fd, &after) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
            throw SelectiveCacheFileSafetyError.changedSinceAcquisition
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return SelectiveAcquiredFingerprint(
            size: Int64(before.st_size),
            modifiedNanoseconds: Int64(before.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(before.st_mtimespec.tv_nsec),
            device: UInt64(before.st_dev), inode: UInt64(before.st_ino), sha256: digest, origin: origin
        )
    }
}
