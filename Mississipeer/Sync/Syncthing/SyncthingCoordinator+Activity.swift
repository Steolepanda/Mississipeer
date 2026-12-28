import Foundation
import PeerSyncKit

/// Recent changes (DEC-0057), old versions (DEC-0056) and drives (DEC-0054).
extension SyncthingCoordinator {
    func recentChanges() async -> [SyncChange] { changeLog?.changes ?? [] }

    func noteChanges(in events: [SyncthingEventDTO]) async {
        guard !events.isEmpty, let configuration = try? await configurationStore.load() else { return }
        var names: [String: String] = [:]
        func note(_ id: String?, _ name: String) {
            if let id, !name.isEmpty { names[String(id.prefix(7))] = name }
        }
        // Names this app gave a device win over the name the engine learned.
        for device in (try? await client.devices()) ?? [] { note(device.deviceID, device.name) }
        for device in configuration.provisionalShareDevices { note(device.syncthingDeviceID, device.name) }
        for device in configuration.pairedDevices { note(device.syncthingDeviceID, device.name) }
        let changes = SyncChange.changes(
            in: events,
            folderIDs: Set(configuration.folders.filter { !$0.isControlFolder }.map(\.syncthingFolderID)),
            localDeviceID: currentSnapshot.localSyncthingDeviceID,
            deviceNames: names
        )
        if changeLog?.add(changes) == true { scheduleChangeLogSave() }
    }

    func oldVersionsSettingChanged() async { await refresh() }

    /// Once per engine start and per change of the setting. The engine's default
    /// is set first: it fills in whatever a later replacement of a folder's
    /// settings leaves out, so no other code has to know about old versions.
    func reconcileOldVersions(_ configuration: SyncConfiguration, engineRestarted: Bool) async {
        if engineRestarted { appliedOldVersionsDays = nil }
        guard let days = oldVersionsDays?(), days != appliedOldVersionsDays else { return }
        let engine = EngineOldVersions(session: enrollmentSession) { [serviceManager] in try await serviceManager.runtime() }
        let folderIDs = Set(configuration.folders.filter { !$0.isControlFolder }.map(\.syncthingFolderID))
        // Not remembered after a failure, so the next refresh tries again.
        do { try await engine.apply(days: days, to: folderIDs) } catch { return }
        appliedOldVersionsDays = days
    }

    /// The engine looks at a missing folder again only now and then, so a drive
    /// that comes back is checked at once.
    func drivesChanged(connected volume: String?) async {
        if let volume, currentSnapshot.serviceState == .running {
            for folder in currentSnapshot.folders
            where !folder.isRemoteOnly && !folder.isPaused && DriveConnection.volumePath(of: folder.localURL) == volume {
                try? await client.scan(folderID: folder.syncthingFolderID)
                if let libraryID = folder.libraryID { await indexer.rescan(libraryID: libraryID) }
            }
        }
        await refresh()
    }
}
