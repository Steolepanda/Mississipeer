import Foundation
import PeerSyncKit

/// Color groups (DEC-0042). They live in this device's configuration and the
/// snapshot, and each folder's color is announced to the devices that have the
/// folder (DEC-0043).
extension SyncthingCoordinator {
    func setFolderGroup(folderID: UUID, groupID: UUID?) async throws {
        let saved = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID && !$0.isControlFolder }) else {
                throw SyncConfigurationError.missingFolder
            }
            // A group removed in another window meanwhile counts as no group.
            let groupID = latest.folderGroups.contains { $0.id == groupID } ? groupID : nil
            Self.assign(groupID, to: &latest.folders[index])
        }
        await showGroups(from: saved)
    }

    func setFolderGroups(_ groups: [SyncFolderGroup]) async throws {
        let saved = try await configurationStore.update { latest in
            let previous = Dictionary(latest.folderGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            latest.folderGroups = groups.map { group in
                var group = group
                let old = previous[group.id]
                group.changedAt = old?.changedAt
                if old?.name != group.name || old?.colorHex != group.colorHex {
                    group.changedAt = FolderColorAnnouncement.stamp(after: old?.changedAt)
                }
                return group
            }
            let known = Set(groups.map(\.id))
            for index in latest.folders.indices {
                guard let groupID = latest.folders[index].groupID, !known.contains(groupID) else { continue }
                Self.assign(nil, to: &latest.folders[index])
            }
        }
        await showGroups(from: saved)
    }

    static func assign(_ groupID: UUID?, to record: inout ManagedSyncFolderRecord) {
        guard record.groupID != groupID else { return }
        record.groupID = groupID
        record.groupChangedAt = FolderColorAnnouncement.stamp(after: record.groupChangedAt)
    }

    /// Shows the change at once, even while the engine is slow or stopped. The
    /// refresh then replaces anything an older refresh still in flight published,
    /// and announces the change.
    private func showGroups(from configuration: SyncConfiguration) async {
        let groupIDs = Dictionary(configuration.folders.map { ($0.id, $0.groupID) }, uniquingKeysWith: { first, _ in first })
        currentSnapshot.folderGroups = configuration.folderGroups
        for index in currentSnapshot.folders.indices where !currentSnapshot.folders[index].isRemoteOnly {
            currentSnapshot.folders[index].groupID = groupIDs[currentSnapshot.folders[index].id] ?? nil
        }
        publish()
        await refresh()
    }

    // MARK: Between devices (DEC-0043)

    /// Saves the newer colors other devices announced. They stay in the engine's
    /// list of offers, so nothing is lost while the app is closed.
    func adoptAnnouncedColors(
        pendingFolders: [SyncthingPendingFolderDTO],
        configuration: inout SyncConfiguration
    ) async {
        let received = pendingFolders
            .filter { $0.folderID.hasPrefix(FolderColorAnnouncement.folderIDPrefix) }
            .flatMap { folder in
                folder.offeredBy.compactMap { sender, offer in
                    FolderColorAnnouncement(label: offer.label).map { (sender: sender, announcement: $0) }
                }
            }
        var preview = configuration
        guard received.map({ preview.merge($0.announcement, from: $0.sender) }).contains(true) else { return }
        if let updated = try? await configurationStore.update({ latest in
            for item in received { _ = latest.merge(item.announcement, from: item.sender) }
        }) {
            configuration = updated
        }
    }

    /// Keeps one announcement per colored folder that has peers. Best effort: the
    /// next refresh tries again.
    ///
    /// The engine does not tell peers about a new label on an existing folder, so
    /// a changed announcement is removed and added again. Two refreshes doing that
    /// at once could end in remove, remove, add, add, and the last label would
    /// never be sent. So one call at a time changes the engine, from what is saved
    /// at that moment, and a call that comes meanwhile makes it look again.
    func announceColors(
        _ configuration: SyncConfiguration,
        existing: [SyncthingFolderConfigurationDTO],
        engineDeviceIDs: Set<String>,
        localDeviceID: String
    ) async {
        guard !ColorAnnouncementChanges(configuration, existing, engineDeviceIDs, localDeviceID).isEmpty else { return }
        needsColorAnnouncement = true
        guard !isAnnouncingColors else { return }
        isAnnouncingColors = true
        defer { isAnnouncingColors = false }
        while needsColorAnnouncement {
            needsColorAnnouncement = false
            guard let saved = try? await configurationStore.load(), let folders = try? await client.folders() else { return }
            let changes = ColorAnnouncementChanges(saved, folders, engineDeviceIDs, localDeviceID)
            for id in changes.removed {
                guard (try? await client.deleteFolder(id: id)) != nil else { return }
            }
            for folder in changes.added { try? await client.putFolder(folder) }
        }
    }
}

private struct ColorAnnouncementChanges {
    var removed: [String] = []
    var added: [SyncthingFolderConfigurationDTO] = []
    var isEmpty: Bool { removed.isEmpty && added.isEmpty }

    init(
        _ configuration: SyncConfiguration,
        _ existing: [SyncthingFolderConfigurationDTO],
        _ engineDeviceIDs: Set<String>,
        _ localDeviceID: String
    ) {
        let current = existing.filter {
            // Member lists and copy announcements share the prefix (DEC-0047, DEC-0060).
            $0.id.hasPrefix(FolderColorAnnouncement.folderIDPrefix) && !$0.id.hasPrefix(ShareMemberList.folderIDPrefix)
                && !FolderCopyAnnouncement.isAnnouncement($0.id)
        }
        var unchanged = Set<String>()
        for record in configuration.folders {
            // A device the engine does not have would be dropped from the folder,
            // and the announcement would look changed on every refresh.
            let devices = engineDeviceIDs.intersection(record.sharedWithSyncthingDeviceIDs).subtracting([localDeviceID])
            guard !devices.isEmpty,
                  let label = try? FolderColorAnnouncement(record: record, groups: configuration.folderGroups)?.label()
            else { continue }
            let id = FolderColorAnnouncement.folderID(for: record.syncthingFolderID, localDeviceID: localDeviceID)
            if current.contains(where: {
                $0.id == id && $0.paused && $0.label == label
                    && Set($0.devices.map(\.deviceID)).subtracting([localDeviceID]) == devices
            }) {
                unchanged.insert(id)
                continue
            }
            added.append(SyncthingFolderConfigurationDTO(
                id: id,
                label: label,
                // The engine wants a path, but never creates it for a paused folder.
                path: SyncPaths.syncDirectory().appendingPathComponent("Announcements/\(id)", isDirectory: true).path,
                type: SyncFolderMode.sendOnly.syncthingValue,
                devices: devices.sorted().map(SyncthingFolderDeviceDTO.init(deviceID:)),
                paused: true,
                rescanIntervalS: 0,
                fsWatcherEnabled: false
            ))
        }
        removed = current.map(\.id).filter { !unchanged.contains($0) }
    }
}
