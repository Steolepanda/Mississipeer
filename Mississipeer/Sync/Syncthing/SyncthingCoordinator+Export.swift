import CryptoKit
import Foundation
import PeerSyncKit

/// Several folders' share keys in one file, and joining from it (DEC-0051).
extension SyncthingCoordinator {
    func exportFolders(
        _ folderIDs: [UUID],
        named name: String,
        permission: SharePermission
    ) async throws -> FolderExportResult {
        guard await waitUntilRunning() else { throw FolderExportError.syncNotRunning }
        let localDeviceID = try await client.systemStatus().myID
        guard SyncthingDeviceIDValidator.isValid(localDeviceID) else { throw FolderExportError.failed }
        let identity = try await identityStore.identity()
        let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        let sourceName = await shareSourceName()
        let before = try await configurationStore.load()

        // One save for all of them, from what is saved at that moment.
        let saved = try await configurationStore.update { latest in
            for index in latest.folders.indices
            where folderIDs.contains(latest.folders[index].id) && !latest.folders[index].isControlFolder {
                try Self.prepareForExport(
                    folderAt: index, in: &latest, permission: permission, localDeviceID: localDeviceID,
                    installationID: identity.id, sourceName: sourceName, signingKey: signingKey
                )
            }
        }

        var file = FolderExportFile(name: name, folders: [])
        var skipped: [FolderBatchFailure] = []
        var expiresAt = Date.distantFuture
        for id in folderIDs {
            guard let folder = saved.folders.first(where: { $0.id == id && !$0.isControlFolder }) else { continue }
            let share = saved.shares.first { $0.folderRecordID == id }
            if let problem = FolderExportFile.problem(mode: folder.mode, share: share) {
                skipped.append(FolderBatchFailure(name: folder.name, message: problem))
                continue
            }
            guard let invite = share?.invite(for: permission), let key = try? invite.encodedURL().absoluteString else {
                skipped.append(FolderBatchFailure(name: folder.name, message: "Its key could not be made."))
                continue
            }
            expiresAt = min(expiresAt, invite.expiresAt)
            file.folders.append(FolderExportFile.Folder(
                key: key,
                color: try? FolderColorAnnouncement(record: folder, groups: saved.folderGroups)?.label(),
                isProject: folder.project != nil
            ))
        }

        // The refresh repairs any of these that the engine did not take.
        let modes = Dictionary(before.folders.map { ($0.id, $0.mode) }, uniquingKeysWith: { first, _ in first })
        for folder in saved.folders where folderIDs.contains(folder.id) && modes[folder.id] != folder.mode {
            try? await putFolder(folder)
        }
        await refresh()
        guard !file.folders.isEmpty else { throw FolderExportError.nothingToExport }
        return FolderExportResult(file: file, expiresAt: expiresAt, skipped: skipped)
    }

    /// Makes the share where there is none, opens it for the permission, and
    /// replaces keys that are about to expire. A folder that cannot be exported
    /// is left exactly as it is.
    private static func prepareForExport(
        folderAt index: Int,
        in configuration: inout SyncConfiguration,
        permission: SharePermission,
        localDeviceID: String,
        installationID: UUID,
        sourceName: String,
        signingKey: Curve25519.Signing.PrivateKey
    ) throws {
        let folder = configuration.folders[index]
        let existing = configuration.shares.firstIndex { $0.folderRecordID == folder.id }
        guard FolderExportFile.problem(mode: folder.mode, share: existing.map { configuration.shares[$0] }) == nil else { return }

        func invite(_ permission: SharePermission, for share: ManagedShareRecord) throws -> ShareInvite {
            try ShareInvite(
                shareID: share.id, permission: permission, syncthingFolderID: share.syncthingFolderID,
                folderName: share.folderName, sourceName: share.sourceName,
                sourceInstallationID: share.sourceInstallationID,
                sourceSyncthingDeviceID: share.sourceSyncthingDeviceID, sourcePrivateKey: signingKey
            )
        }

        var share = existing.map { configuration.shares[$0] } ?? ManagedShareRecord(
            id: UUID(),
            folderRecordID: folder.id,
            syncthingFolderID: folder.syncthingFolderID,
            folderName: folder.name,
            sourceName: sourceName,
            sourceInstallationID: installationID,
            sourceSyncthingDeviceID: localDeviceID,
            readOnlyInvite: nil,
            readWriteInvite: nil,
            acceptedInvite: nil,
            // A folder that is already Two-Way stays so.
            activePermission: folder.mode == .sendReceive ? .readWrite : .readOnly,
            acceptsNewRecipients: true,
            generation: 0,
            revokedSyncthingDeviceIDs: [],
            enrollments: []
        )
        let expiry = share.invite(for: permission)?.expiresAt ?? .distantPast
        if expiry.timeIntervalSinceNow < FolderExportFile.minimumKeyLifetime {
            // Both together, as Rotate Keys does. Devices that joined stay.
            share.readOnlyInvite = try invite(.readOnly, for: share)
            share.readWriteInvite = try invite(.readWrite, for: share)
            share.generation += 1
        }
        if permission == .readWrite {
            share.activePermission = .readWrite
            configuration.folders[index].mode = .sendReceive
        }
        configuration.folders[index].shareID = share.id
        configuration.folders[index].isShareFolder = true
        if let existing {
            configuration.shares[existing] = share
        } else {
            configuration.shares.append(share)
        }
    }

    func importFolders(
        _ joins: [FolderImportJoin],
        progress: @escaping @Sendable (Int) -> Void
    ) async -> [FolderBatchFailure] {
        guard await waitUntilRunning() else {
            return joins.map { FolderBatchFailure(name: $0.item.name, message: FolderExportError.syncNotRunning.errorDescription ?? "") }
        }
        var failures: [FolderBatchFailure] = []
        var added: [URL] = []
        folderBatchesInProgress += 1
        for (index, join) in joins.enumerated() {
            do { added.append(try await importFolder(join)) } catch {
                failures.append(FolderBatchFailure(name: join.item.name, message: Self.importMessage(error)))
            }
            progress(index + 1)
        }
        folderBatchesInProgress -= 1
        await indexThenRefresh(added)
        return failures
    }

    private func importFolder(_ join: FolderImportJoin) async throws -> URL {
        #if os(iOS)
        let destination = try ManagedFolderRoot.makeDestination(named: join.item.name)
        let isNew = true
        #else
        guard let destination = join.destination else { throw SyncConfigurationError.destinationMissing }
        let isNew = !FileManager.default.fileExists(atPath: destination.path)
        if isNew { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false) }
        #endif
        let content: JoinContent = if join.usesExistingFiles {
            .existingFiles(isProject: join.item.isProject)
        } else if join.downloadsEverything {
            .everything(isProject: join.item.isProject)
        } else {
            .chosenItems
        }
        do {
            _ = try await self.join(join.item.invite, at: destination, content: content, color: join.item.color, queues: false)
        } catch {
            if isNew { Self.removeUnusedDirectory(destination) }
            throw error
        }
        return canonical(destination)
    }

    private static func importMessage(_ error: Error) -> String {
        if case SyncthingFolderIDError.alreadyManaged = error { return "It is already synced on this device." }
        return (error as? ShareInviteError)?.errorDescription ?? batchMessage(error)
    }

    /// A file can be opened before the engine has started, because opening it
    /// starts the app.
    private func waitUntilRunning() async -> Bool {
        for _ in 0..<60 {
            if await serviceManager.state() == .running { return true }
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return false }
        }
        return false
    }
}
