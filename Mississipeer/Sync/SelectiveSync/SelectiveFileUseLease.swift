import Foundation

enum SelectiveFileUseKind: String, Sendable {
    case playback
    case documentPreview
    case videoPreviewGeneration
}

struct SelectiveFileUseKey: Hashable, Sendable {
    let libraryID: UUID
    let relativePath: String
}

/// Shared read lease registry. Cache-removal policy checks this actor before
/// moving a file; callers hold a lease for the complete AVPlayer/Quick Look or
/// preview-generation lifetime, including paused playback.
actor SelectiveFileUseLeaseRegistry {
    static let shared = SelectiveFileUseLeaseRegistry()

    private struct Entry: Sendable {
        let key: SelectiveFileUseKey
        let kind: SelectiveFileUseKind
    }

    private var entries: [UUID: Entry] = [:]
    private var removals: [SelectiveFileUseKey: UUID] = [:]
    private var waitingReaders: [SelectiveFileUseKey: [Waiter]] = [:]

    private struct Waiter {
        let id: UUID
        let key: SelectiveFileUseKey
        let kind: SelectiveFileUseKind
        let continuation: CheckedContinuation<Void, Never>
    }

    func acquire(libraryID: UUID, relativePath: String, kind: SelectiveFileUseKind) async -> SelectiveFileUseLease {
        let id = UUID()
        let key = SelectiveFileUseKey(libraryID: libraryID, relativePath: relativePath)
        if removals[key] != nil {
            await withCheckedContinuation { continuation in
                waitingReaders[key, default: []].append(Waiter(id: id, key: key, kind: kind, continuation: continuation))
            }
        } else {
            entries[id] = Entry(key: key, kind: kind)
        }
        return SelectiveFileUseLease(id: id, owner: self)
    }

    func beginRemoval(libraryID: UUID, relativePath: String) -> SelectiveFileRemovalLease? {
        let key = SelectiveFileUseKey(libraryID: libraryID, relativePath: relativePath)
        guard removals[key] == nil, !entries.values.contains(where: { $0.key == key }) else { return nil }
        let id = UUID()
        removals[key] = id
        return SelectiveFileRemovalLease(id: id, key: key, owner: self)
    }

    func isInUse(libraryID: UUID, relativePath: String) -> Bool {
        let key = SelectiveFileUseKey(libraryID: libraryID, relativePath: relativePath)
        return entries.values.contains { $0.key == key }
    }

    func activeUseCount(libraryID: UUID, relativePath: String) -> Int {
        let key = SelectiveFileUseKey(libraryID: libraryID, relativePath: relativePath)
        return entries.values.filter { $0.key == key }.count
    }

    fileprivate func release(_ id: UUID) {
        entries.removeValue(forKey: id)
    }

    fileprivate func endRemoval(_ id: UUID, key: SelectiveFileUseKey) {
        guard removals[key] == id else { return }
        removals.removeValue(forKey: key)
        let waiters = waitingReaders.removeValue(forKey: key) ?? []
        for waiter in waiters {
            entries[waiter.id] = Entry(key: waiter.key, kind: waiter.kind)
            waiter.continuation.resume()
        }
    }
}

final class SelectiveFileRemovalLease: @unchecked Sendable {
    private let id: UUID
    private let key: SelectiveFileUseKey
    private let owner: SelectiveFileUseLeaseRegistry
    private let lock = NSLock()
    private var released = false

    fileprivate init(id: UUID, key: SelectiveFileUseKey, owner: SelectiveFileUseLeaseRegistry) {
        self.id = id
        self.key = key
        self.owner = owner
    }

    func release() {
        guard claimRelease() else { return }
        let owner = self.owner
        let id = self.id
        let key = self.key
        Task { await owner.endRemoval(id, key: key) }
    }

    func releaseAndWait() async {
        guard claimRelease() else { return }
        await owner.endRemoval(id, key: key)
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

/// A small idempotent handle so cancellation, view disappearance, explicit
/// release, and deallocation all converge on the same actor-owned lease entry.
final class SelectiveFileUseLease: @unchecked Sendable {
    private let id: UUID
    private let owner: SelectiveFileUseLeaseRegistry
    private let lock = NSLock()
    private var released = false

    fileprivate init(id: UUID, owner: SelectiveFileUseLeaseRegistry) {
        self.id = id
        self.owner = owner
    }

    func release() {
        guard claimRelease() else { return }
        let owner = self.owner
        let id = self.id
        Task { await owner.release(id) }
    }

    func releaseAndWait() async {
        guard claimRelease() else { return }
        await owner.release(id)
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
