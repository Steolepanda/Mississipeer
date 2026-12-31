import Foundation
import PeerSyncKit

/// Turning selective sync on for a folder that downloads everything, and telling
/// the other devices whether this one has a full copy (DEC-0060).
extension SyncthingCoordinator {
    /// After this device stopped promising a full copy, how long until it may
    /// remove files. A connected device hears it within seconds; the wait keeps
    /// two devices from each counting on the other's copy.
    static let selectiveSettlingMilliseconds: Int64 = 30_000

    /// Changes nothing that syncs: every file stays chosen, and new files keep
    /// coming. A Send Only folder becomes Two-Way, because the engine never
    /// downloads into a Send Only folder.
    func turnOnSelectiveSync(folderID: UUID) async throws {
        let record = try await folderRecord(id: folderID)
        guard !record.isControlFolder else { throw SyncConfigurationError.missingFolder }
        guard !record.isSelective else { return }
        guard record.project == nil else { throw SyncConfigurationError.projectFolderCannotBeSelective }
        guard await serviceManager.state() == .running else { throw SyncConfigurationError.syncNotRunning }
        // Selective sync owns the ignore patterns; it must not drop the owner's.
        guard try await client.loadIgnores(folderID: record.syncthingFolderID).ignore.isEmpty else {
            throw SyncConfigurationError.folderHasIgnoreRules
        }
        let saved = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                throw SyncConfigurationError.missingFolder
            }
            guard latest.folders[index].project == nil else { throw SyncConfigurationError.projectFolderCannotBeSelective }
            guard !latest.folders[index].isSelective else { return }
            latest.folders[index].isSelective = true
            latest.folders[index].selectedPaths = [SelectiveIgnorePatterns.wholeFolder]
            latest.folders[index].onlineOnlyPaths = []
            latest.folders[index].pendingOnlineOnlyPaths = []
            latest.folders[index].isRestoringFullCopy = false
            latest.folders[index].selectiveReadyAt = .max
            if latest.folders[index].mode == .sendOnly { latest.folders[index].mode = .sendReceive }
        }
        // Saved is what counts: the refresh repairs a failure from here on.
        if let updated = saved.folders.first(where: { $0.id == folderID }), updated.mode != record.mode {
            try? await putFolder(updated)
        }
        await refresh()
    }

    /// Keeps this device's announcements equal to what is saved. One call at a
    /// time changes the engine; a call that comes meanwhile makes it look again.
    /// Best effort: the next refresh tries again.
    func announceFolderCopies(
        _ configuration: SyncConfiguration,
        existing: [SyncthingFolderConfigurationDTO],
        pending: [SyncthingPendingFolderDTO],
        localDeviceID: String
    ) async {
        guard configuration.folders.contains(where: { $0.isSelective || $0.isRestoringFullCopy })
                || (existing.map(\.id) + pending.map(\.folderID)).contains(where: FolderCopyAnnouncement.isAnnouncement)
        else { return }
        needsCopyAnnouncement = true
        guard !isAnnouncingCopies else { return }
        isAnnouncingCopies = true
        defer { isAnnouncingCopies = false }
        while needsCopyAnnouncement {
            needsCopyAnnouncement = false
            guard let saved = try? await configurationStore.load(),
                  let folders = try? await client.folders(),
                  let devices = try? await client.devices(),
                  let pending = try? await client.pendingFolders() else { return }
            let existing = folders.filter { FolderCopyAnnouncement.isAnnouncement($0.id) }
            var wanted: [String: Set<String>] = [:]
            for record in saved.folders where !record.isControlFolder {
                let peers = Set(devices.map(\.deviceID)).intersection(record.sharedWithSyncthingDeviceIDs).subtracting([localDeviceID])
                guard !peers.isEmpty, let kind = await copyAnnouncement(for: record, in: saved, pending: pending) else { continue }
                wanted[kind.folderID(for: record.syncthingFolderID, deviceID: localDeviceID)] = peers
            }
            // Chosen again meanwhile: decide again before promising anything.
            if needsCopyAnnouncement { continue }
            var kept = Set<String>()
            for folder in existing {
                if folder.paused, folder.label == FolderCopyAnnouncement.label,
                   Set(folder.devices.map(\.deviceID)).subtracting([localDeviceID]) == wanted[folder.id] {
                    kept.insert(folder.id)
                } else if (try? await client.deleteFolder(id: folder.id)) == nil {
                    return
                }
            }
            for (id, peers) in wanted where !kept.contains(id) {
                let folder = SyncthingFolderConfigurationDTO(
                    id: id,
                    label: FolderCopyAnnouncement.label,
                    // The engine wants a path, but never creates it for a paused folder.
                    path: SyncPaths.syncDirectory().appendingPathComponent("Announcements/\(id)", isDirectory: true).path,
                    type: SyncFolderMode.sendOnly.syncthingValue,
                    devices: peers.sorted().map(SyncthingFolderDeviceDTO.init(deviceID:)),
                    paused: true,
                    rescanIntervalS: 0,
                    fsWatcherEnabled: false
                )
                guard (try? await client.putFolder(folder)) != nil else { return }
            }
            if needsCopyAnnouncement { continue }
            await startSettling(saved, localDeviceID: localDeviceID)
        }
    }

    private func copyAnnouncement(
        for record: ManagedSyncFolderRecord, in configuration: SyncConfiguration, pending: [SyncthingPendingFolderDTO]
    ) async -> FolderCopyAnnouncement? {
        // Not a full copy yet after Download Everything.
        if record.isSelective || record.isRestoringFullCopy {
            // A folder joined from a source that keeps everything has that
            // source to count on, so nobody needs to be asked.
            let sources = Self.shareSources(of: record.id, in: configuration)
            return sources.isEmpty || !FolderCopyAnnouncement.trustedHolders(of: record, sources: sources, pending: pending).isSuperset(of: sources)
                ? .partial : nil
        }
        // Answered only when asked, so other folders cost nothing.
        guard record.project == nil, record.localURL != nil,
              !FolderCopyAnnouncement.partial.senders(for: record.syncthingFolderID, in: pending)
                .isDisjoint(with: record.sharedWithSyncthingDeviceIDs),
              // Unknown counts as no: a file skipped here is not a copy.
              let ignores = try? await client.loadIgnores(folderID: record.syncthingFolderID),
              ignores.ignore.isEmpty else { return nil }
        return .full
    }

    static func shareSources(of folderID: UUID, in configuration: SyncConfiguration) -> Set<String> {
        Set(configuration.shares.filter { $0.folderRecordID == folderID && $0.isRecipient }.map(\.sourceSyncthingDeviceID))
    }

    /// Starts the wait for folders whose old promise is now withdrawn.
    private func startSettling(_ configuration: SyncConfiguration, localDeviceID: String) async {
        let waiting = configuration.folders.filter { $0.isSelective && $0.selectiveReadyAt == .max }
        guard !waiting.isEmpty, let folders = try? await client.folders(), !needsCopyAnnouncement else { return }
        let announced = Set(folders.map(\.id))
        let settled = Set(waiting.filter {
            !announced.contains(FolderCopyAnnouncement.full.folderID(for: $0.syncthingFolderID, deviceID: localDeviceID))
        }.map(\.id))
        let readyAt = ShareMemberList.milliseconds(Date()) + Self.selectiveSettlingMilliseconds
        _ = try? await configurationStore.update { latest in
            for index in latest.folders.indices
            where settled.contains(latest.folders[index].id) && latest.folders[index].isSelective && latest.folders[index].selectiveReadyAt == .max {
                latest.folders[index].selectiveReadyAt = readyAt
            }
        }
    }

    /// After Download Everything the engine still lists the old online-only
    /// records as copies until it has scanned, so this device is a full copy only
    /// after a finished scan with nothing left to download. One folder at a time,
    /// off the refresh; a scan that takes too long is tried again.
    func finishRestoringFullCopies(_ configuration: SyncConfiguration) {
        guard !isCheckingFullCopy, configuration.folders.contains(where: \.isRestoringFullCopy) else { return }
        isCheckingFullCopy = true
        Task { [weak self] in await self?.checkRestoredCopies(configuration) }
    }

    private func checkRestoredCopies(_ configuration: SyncConfiguration) async {
        defer { isCheckingFullCopy = false }
        var finished = Set<UUID>()
        for record in configuration.folders where record.isRestoringFullCopy && !record.isPaused {
            let id = record.syncthingFolderID
            guard let ignores = try? await client.loadIgnores(folderID: id) else { continue }
            if !ignores.ignore.isEmpty {
                // Clearing them failed when the owner chose Download Everything.
                _ = try? await client.setIgnores(folderID: id, patterns: [])
                continue
            }
            guard let before = try? await client.folderStatus(id: id), before.needFiles == 0,
                  (try? await client.scan(folderID: id)) != nil,
                  let after = try? await client.folderStatus(id: id), after.needFiles == 0 else { continue }
            finished.insert(record.id)
        }
        guard !finished.isEmpty else { return }
        _ = try? await configurationStore.update { latest in
            for index in latest.folders.indices where finished.contains(latest.folders[index].id) && !latest.folders[index].isSelective {
                latest.folders[index].isRestoringFullCopy = false
            }
        }
        await refresh()
    }
}
