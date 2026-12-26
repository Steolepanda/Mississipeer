#if os(macOS)
import Foundation
import PeerSyncKit

/// Copies of Git history inside project folders (DEC-0049).
extension SyncthingCoordinator {
    /// Looks for new commits every `GitHistoryStore.interval`.
    func startSavingGitHistory() {
        guard gitHistoryTask == nil else { return }
        gitHistoryTask = Task.detached(priority: .utility) { [weak self] in
            var delay = GitHistoryStore.firstDelay
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                delay = GitHistoryStore.interval
                guard !Task.isCancelled, let stores = await self?.gitHistoryStores() else { return }
                for store in stores where !Task.isCancelled { try? await GitHistoryQueue.shared.saveAll(in: store) }
            }
        }
    }

    /// Folders whose history this device saves. A receive-only folder never
    /// does: its additions could not be sent.
    func gitHistoryStores() async -> [GitHistoryStore] {
        guard let configuration = try? await configurationStore.load() else { return [] }
        return configuration.folders.filter(Self.savesGitHistory).compactMap(gitHistoryStore)
    }

    static func savesGitHistory(_ record: ManagedSyncFolderRecord) -> Bool {
        guard let project = record.project, !record.isControlFolder, !record.isSelective else { return false }
        return project.savesGitHistory == true && !project.includesGit && record.mode != .receiveOnly
    }

    private func gitHistoryStore(_ record: ManagedSyncFolderRecord) -> GitHistoryStore? {
        guard let root = record.localURL,
              let device = currentSnapshot.localSyncthingDeviceID?.prefix(7), device.count == 7 else { return nil }
        return GitHistoryStore(root: root, deviceID: String(device), skippedPaths: record.project?.skippedPaths ?? [])
    }

    func gitHistory(folderID: UUID) async -> [GitHistoryStatus] {
        guard let record = try? await folderRecord(id: folderID), let store = gitHistoryStore(record) else { return [] }
        // Not through the queue: saving a large repository can take minutes.
        return await Task.detached(priority: .userInitiated) { store.statuses() }.value
    }

    func saveGitHistory(folderID: UUID) async throws {
        let record = try await folderRecord(id: folderID)
        guard Self.savesGitHistory(record), let store = gitHistoryStore(record) else { throw GitHistoryError.notEnabled }
        try await GitHistoryQueue.shared.saveAll(in: store)
    }

    func restoreGitHistory(folderID: UUID, repository: String) async throws {
        let record = try await folderRecord(id: folderID)
        // Otherwise the restored Git data would itself start syncing.
        guard record.project?.includesGit == false, let store = gitHistoryStore(record) else { throw GitHistoryError.notEnabled }
        try await GitHistoryQueue.shared.restore(repository, in: store)
    }
}
#endif
