import CryptoKit
import Foundation
import PeerSyncKit
#if os(iOS)
import UIKit
#endif

extension SyncthingCoordinator {
    func listShares() async -> [ManagedShareRecord] {
        (try? await configurationStore.load().shares) ?? []
    }

    nonisolated func validateShareInvite(_ text: String) throws -> ShareInvite {
        try ShareInvite.decode(from: text)
    }

    func createOrReuseShare(at URL: URL) async throws -> ManagedShareRecord {
        let canonicalURL = canonical(URL)
        #if os(iOS)
        // iOS only shares folders it created under the managed root (DEC-0029).
        guard ManagedFolderRoot.contains(canonicalURL) else { throw SyncConfigurationError.unmanagedDestination }
        #endif
        var configuration = try await configurationStore.load()
        var existingFolder = configuration.folders.first(where: {
            !$0.isControlFolder && $0.localURL.map(canonical) == canonicalURL
        })
        if let folder = existingFolder, let shareID = folder.shareID ?? configuration.shares.first(where: { $0.folderRecordID == folder.id })?.id,
           let existing = configuration.shares.first(where: { $0.id == shareID }) {
            return existing
        }
        try validateSourceFolder(canonicalURL)
        if existingFolder == nil { try validateNewFolder(canonicalURL, in: configuration) }
        guard await serviceManager.state() == .running else {
            try await queuePending(.create(canonicalURL))
            throw BackgroundSyncServiceError.notRunning
        }
        if existingFolder == nil {
            try await addFolder(at: canonicalURL, mode: .sendOnly)
            configuration = try await configurationStore.load()
            existingFolder = configuration.folders.first { !$0.isControlFolder && $0.localURL.map(canonical) == canonicalURL }
        }
        guard let registeredFolder = existingFolder else { throw SyncConfigurationError.missingFolder }
        let folderRecordID = registeredFolder.id
        let libraryID = registeredFolder.libraryID
        let localStatus = try await client.systemStatus()
        guard SyncthingDeviceIDValidator.isValid(localStatus.myID) else { throw ShareInviteError.invalidField }
        let identity = try await identityStore.identity()
        let shareID = UUID()
        let displayName = await shareSourceName()
        let syncthingFolderID = registeredFolder.syncthingFolderID
        let folderName = registeredFolder.name
        let readOnlyInvite = try ShareInvite(
            shareID: shareID,
            permission: .readOnly,
            syncthingFolderID: syncthingFolderID,
            folderName: folderName,
            sourceName: displayName,
            sourceInstallationID: identity.id,
            sourceSyncthingDeviceID: localStatus.myID,
            sourcePrivateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        )
        let readWriteInvite = try ShareInvite(
            shareID: shareID,
            permission: .readWrite,
            syncthingFolderID: readOnlyInvite.syncthingFolderID,
            folderName: folderName,
            sourceName: displayName,
            sourceInstallationID: identity.id,
            sourceSyncthingDeviceID: localStatus.myID,
            sourcePrivateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        )
        var folder = registeredFolder
        folder.libraryID = libraryID
        folder.name = folderName
        folder.localURL = canonicalURL
        // A selective folder must be able to download again (DEC-0060).
        if !folder.isSelective { folder.mode = .sendOnly }
        folder.shareID = shareID
        folder.isShareFolder = true
        let share = ManagedShareRecord(
            id: shareID,
            folderRecordID: folderRecordID,
            syncthingFolderID: folder.syncthingFolderID,
            folderName: folder.name,
            sourceName: displayName,
            sourceInstallationID: identity.id,
            sourceSyncthingDeviceID: localStatus.myID,
            readOnlyInvite: readOnlyInvite,
            readWriteInvite: readWriteInvite,
            acceptedInvite: nil,
            activePermission: .readOnly,
            acceptsNewRecipients: true,
            generation: 1,
            revokedSyncthingDeviceIDs: [],
            enrollments: []
        )
        let committed = try await configurationStore.update { latest in
            if let index = latest.folders.firstIndex(where: { $0.id == folder.id }) {
                latest.folders[index] = folder
            } else {
                latest.folders.append(folder)
            }
            if !latest.shares.contains(where: { $0.id == share.id }) {
                latest.shares.append(share)
            }
        }
        configuration = committed
        try await putFolder(folder)
        await refresh()
        return share
    }

    func shareSourceName() async -> String {
        #if os(macOS)
        return Host.current().localizedName ?? "This Mac"
        #elseif os(iOS)
        // The device kind, never the owner's device name (DEC-0027).
        return await MainActor.run { UIDevice.current.userInterfaceIdiom == .pad } ? "iPad" : "iPhone"
        #else
        return "This device"
        #endif
    }

    func joinShare(_ invite: ShareInvite, at URL: URL) async throws -> ManagedShareRecord {
        try await joinShare(invite, at: URL, usingExistingFiles: false)
    }

    /// `usingExistingFiles` is the owner's answer that the destination already
    /// holds a copy of this folder (DEC-0048). Everything then syncs, because a
    /// folder that starts with files cannot start selective.
    func joinShare(_ invite: ShareInvite, at URL: URL, usingExistingFiles: Bool) async throws -> ManagedShareRecord {
        let (share, isNew) = try await join(
            invite, at: URL, content: usingExistingFiles ? .existingFiles(isProject: false) : .chosenItems
        )
        if isNew { await refresh() }
        return share
    }

    enum JoinContent {
        /// Starts empty and downloads what is chosen (DEC-0031).
        case chosenItems
        /// Starts empty and downloads everything (DEC-0051).
        case everything(isProject: Bool)
        /// Starts from a copy that is already there (DEC-0048).
        case existingFiles(isProject: Bool)
    }

    /// Joins without the refresh that shows it, so a batch refreshes once.
    /// `queues: false` fails while the engine is stopped instead of queueing.
    func join(
        _ invite: ShareInvite,
        at URL: URL,
        content: JoinContent,
        color: FolderColorAnnouncement? = nil,
        queues: Bool = true
    ) async throws -> (share: ManagedShareRecord, isNew: Bool) {
        let usingExistingFiles: Bool, syncsEverything: Bool, isProject: Bool
        switch content {
        case .chosenItems: (usingExistingFiles, syncsEverything, isProject) = (false, false, false)
        case let .everything(project): (usingExistingFiles, syncsEverything, isProject) = (false, true, project)
        case let .existingFiles(project): (usingExistingFiles, syncsEverything, isProject) = (true, true, project)
        }
        try invite.validateForJoining()
        let canonicalURL = canonical(URL)
        #if os(iOS)
        // iOS never syncs into a user-chosen path (DEC-0025).
        guard ManagedFolderRoot.contains(canonicalURL) else { throw SyncConfigurationError.unmanagedDestination }
        #endif
        let configuration = try await configurationStore.load()
        if let existing = configuration.shares.first(where: { $0.id == invite.shareID }),
           let folder = configuration.folders.first(where: { $0.id == existing.folderRecordID }),
           folder.localURL.map(canonical) == canonicalURL {
            return (existing, false)
        }
        try SyncthingFolderIDValidator.validateAvailable(
            invite.syncthingFolderID,
            among: configuration.folders.map(\.syncthingFolderID)
        )
        #if os(iOS)
        guard !usingExistingFiles else { throw SyncConfigurationError.macOnly }
        #endif
        if usingExistingFiles {
            try validateSourceFolder(canonicalURL)
            try SyncPathValidator.validate(canonicalURL, against: configuration.folders.compactMap { $0.localURL })
        } else {
            try SyncPathValidator.validateDestination(canonicalURL, against: configuration.folders.compactMap { $0.localURL })
        }
        guard await serviceManager.state() == .running else {
            // A queued join would not remember the owner's answer.
            guard queues, !syncsEverything else { throw SyncConfigurationError.syncNotRunning }
            try await queuePending(.join(invite, canonicalURL))
            throw BackgroundSyncServiceError.notRunning
        }
        let identity = try await identityStore.identity()
        let localStatus = try await client.systemStatus()
        guard SyncthingDeviceIDValidator.isValid(localStatus.myID) else { throw ShareJoinProofError.invalidPayload }
        let proof = try ShareJoinProof.make(
            invite: invite,
            recipientInstallationID: identity.id,
            recipientSyncthingDeviceID: localStatus.myID,
            recipientPrivateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        )
        let folderRecordID = UUID()
        var folder = ManagedSyncFolderRecord(
            id: folderRecordID,
            syncthingFolderID: invite.syncthingFolderID,
            libraryID: nil,
            name: invite.folderName,
            localURL: canonicalURL,
            mode: invite.permission == .readOnly ? .receiveOnly : .sendReceive,
            sharedWithSyncthingDeviceIDs: [invite.sourceSyncthingDeviceID],
            isControlFolder: false,
            createdAt: Date(),
            shareID: invite.shareID,
            isShareFolder: true,
            // Joined folders start selective: browse everything, download only
            // what is chosen (DEC-0015, DEC-0031). The destination is empty, so
            // no file here can be re-ignored.
            isSelective: !syncsEverything
        )
        let localShare = ManagedShareRecord(
            id: invite.shareID,
            folderRecordID: folderRecordID,
            syncthingFolderID: invite.syncthingFolderID,
            folderName: invite.folderName,
            sourceName: invite.sourceName,
            sourceInstallationID: invite.sourceInstallationID,
            sourceSyncthingDeviceID: invite.sourceSyncthingDeviceID,
            readOnlyInvite: nil,
            readWriteInvite: nil,
            acceptedInvite: invite,
            activePermission: invite.permission,
            acceptsNewRecipients: false,
            generation: 1,
            revokedSyncthingDeviceIDs: [],
            enrollments: []
        )
        // This is the bounded two-stage bootstrap: the source device is provisional and
        // receives no control-folder membership or folders until the helper verifies the
        // proof embedded in this pending label.
        try await client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: invite.sourceSyncthingDeviceID,
            name: invite.sourceName
        ))
        var pendingDTO = SyncthingFolderConfigurationDTO(
            id: invite.syncthingFolderID,
            label: try proof.encodedPendingLabel(),
            path: canonicalURL.path,
            type: SharePolicy.recipientFolderMode(for: invite.permission),
            devices: [SyncthingFolderDeviceDTO(deviceID: invite.sourceSyncthingDeviceID)]
        )
        Self.applyFinderTagSync(to: &pendingDTO)
        if syncsEverything {
            #if os(macOS)
            folder.project = try await writeProjectRules(in: canonicalURL, always: isProject)
            if folder.project != nil {
                pendingDTO.fsWatcherDelayS = ProjectFolderRules.watcherDelay
                pendingDTO.fsWatcherTimeoutS = ProjectFolderRules.watcherTimeout
            }
            #endif
            do {
                try await client.putFolder(pendingDTO)
                try await saveJoined(folder, localShare, color: color)
            } catch {
                try? await client.deleteFolder(id: invite.syncthingFolderID)
                if folder.project != nil { try? ProjectFolderRules.writeIgnoreFile(in: canonicalURL, settings: nil) }
                throw error
            }
            return (localShare, true)
        }
        // Written before the daemon first sees the folder, so it never starts
        // pulling the whole folder before the patterns are in place.
        let ignoreFile = canonicalURL.appendingPathComponent(".stignore")
        let selectivePatterns = SelectiveIgnorePatterns.patterns(selectedPaths: [])
        try Data((selectivePatterns.joined(separator: "\n") + "\n").utf8).write(to: ignoreFile, options: .atomic)
        do {
            try await client.putFolder(pendingDTO)
            _ = try await client.setIgnores(folderID: invite.syncthingFolderID, patterns: selectivePatterns)
        } catch {
            try? await client.deleteFolder(id: invite.syncthingFolderID)
            try? FileManager.default.removeItem(at: ignoreFile)
            throw error
        }

        // The record is saved only after the daemon holds the proof label. A
        // refresh loads the configuration before it lists the daemon's folders,
        // so any refresh that sees this record also sees the proof label and
        // keeps it. Saving first let an interleaved refresh re-PUT the folder
        // with its plain name, and the source never admitted the join.
        do {
            try await saveJoined(folder, localShare, color: color)
        } catch {
            try? await client.deleteFolder(id: invite.syncthingFolderID)
            try? FileManager.default.removeItem(at: ignoreFile)
            throw error
        }
        return (localShare, true)
    }

    private func saveJoined(
        _ folder: ManagedSyncFolderRecord,
        _ share: ManagedShareRecord,
        color: FolderColorAnnouncement?
    ) async throws {
        _ = try await configurationStore.update { latest in
            if !latest.shares.contains(where: { $0.id == share.id }) {
                latest.folders.append(folder)
                latest.shares.append(share)
                // The same rules as a color the source announces (DEC-0043).
                if let color { _ = latest.merge(color, from: share.sourceSyncthingDeviceID) }
            }
        }
    }

    func activateReadWriteShare(shareID: UUID) async throws {
        var configuration = try await configurationStore.load()
        guard let shareIndex = configuration.shares.firstIndex(where: { $0.id == shareID }),
              !configuration.shares[shareIndex].isRecipient else {
            throw SyncConfigurationError.shareNotFound
        }
        configuration = try await configurationStore.update { latest in
            guard let latestShareIndex = latest.shares.firstIndex(where: { $0.id == shareID }),
                  let latestFolderIndex = latest.folders.firstIndex(where: { $0.id == latest.shares[latestShareIndex].folderRecordID }) else {
                throw SyncConfigurationError.shareNotFound
            }
            latest.shares[latestShareIndex].activePermission = .readWrite
            latest.folders[latestFolderIndex].mode = .sendReceive
        }
        guard let folderIndex = configuration.folders.firstIndex(where: { $0.id == configuration.shares.first(where: { $0.id == shareID })?.folderRecordID }) else {
            throw SyncConfigurationError.shareNotFound
        }
        try await putFolder(configuration.folders[folderIndex])
        await refresh()
    }

    func setShareAcceptingNewRecipients(shareID: UUID, accepting: Bool) async throws {
        var configuration = try await configurationStore.load()
        guard configuration.shares.contains(where: { $0.id == shareID }) else {
            throw SyncConfigurationError.shareNotFound
        }
        configuration = try await configurationStore.update { latest in
            guard let latestIndex = latest.shares.firstIndex(where: { $0.id == shareID }) else {
                throw SyncConfigurationError.shareNotFound
            }
            latest.shares[latestIndex].acceptsNewRecipients = accepting
        }
    }

    func stopAcceptingShareRecipients(shareID: UUID) async throws {
        try await setShareAcceptingNewRecipients(shareID: shareID, accepting: false)
    }

    func revokeShareRecipient(shareID: UUID, enrollmentID: UUID) async throws {
        var configuration = try await configurationStore.load()
        guard let shareIndex = configuration.shares.firstIndex(where: { $0.id == shareID }),
              let enrollmentIndex = configuration.shares[shareIndex].enrollments.firstIndex(where: { $0.id == enrollmentID }) else {
            throw SyncConfigurationError.shareNotFound
        }
        let deviceID = configuration.shares[shareIndex].enrollments[enrollmentIndex].recipientSyncthingDeviceID
        configuration = try await configurationStore.update { latest in
            guard let latestShareIndex = latest.shares.firstIndex(where: { $0.id == shareID }),
                  let latestEnrollmentIndex = latest.shares[latestShareIndex].enrollments.firstIndex(where: { $0.id == enrollmentID }),
                  let latestFolderIndex = latest.folders.firstIndex(where: { $0.id == latest.shares[latestShareIndex].folderRecordID }) else {
                throw SyncConfigurationError.shareNotFound
            }
            latest.shares[latestShareIndex].enrollments[latestEnrollmentIndex].state = .revoked
            latest.shares[latestShareIndex].enrollments[latestEnrollmentIndex].revokedAt = Date()
            if !latest.shares[latestShareIndex].revokedSyncthingDeviceIDs.contains(deviceID) {
                latest.shares[latestShareIndex].revokedSyncthingDeviceIDs.append(deviceID)
            }
            latest.folders[latestFolderIndex].sharedWithSyncthingDeviceIDs.removeAll { $0 == deviceID }
            latest.provisionalShareDevices.removeAll { $0.syncthingDeviceID == deviceID }
        }
        guard let folderIndex = configuration.folders.firstIndex(where: { $0.id == configuration.shares.first(where: { $0.id == shareID })?.folderRecordID }) else {
            throw SyncConfigurationError.shareNotFound
        }
        try await putFolder(configuration.folders[folderIndex])
        let usedElsewhere = configuration.pairedDevices.contains { $0.syncthingDeviceID == deviceID }
            || configuration.shares.contains { otherShare in
                guard otherShare.id != shareID else { return false }
                if otherShare.enrollments.contains(where: {
                    $0.recipientSyncthingDeviceID == deviceID && ($0.state == .active || $0.state == .pending)
                }) { return true }
                return configuration.folders.first(where: { $0.id == otherShare.folderRecordID })?.sharedWithSyncthingDeviceIDs.contains(deviceID) == true
            }
        if !usedElsewhere { try? await client.deleteDevice(id: deviceID) }
        await refresh()
    }

    func rotateShareKeys(shareID: UUID) async throws -> ManagedShareRecord {
        var configuration = try await configurationStore.load()
        guard let shareIndex = configuration.shares.firstIndex(where: { $0.id == shareID }),
              !configuration.shares[shareIndex].isRecipient else { throw SyncConfigurationError.shareNotFound }
        let old = configuration.shares[shareIndex]
        let identity = try await identityStore.identity()
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        let readOnly = try ShareInvite(
            shareID: old.id, permission: .readOnly, syncthingFolderID: old.syncthingFolderID,
            folderName: old.folderName, sourceName: old.sourceName,
            sourceInstallationID: old.sourceInstallationID,
            sourceSyncthingDeviceID: old.sourceSyncthingDeviceID, sourcePrivateKey: privateKey
        )
        let readWrite = try ShareInvite(
            shareID: old.id, permission: .readWrite, syncthingFolderID: old.syncthingFolderID,
            folderName: old.folderName, sourceName: old.sourceName,
            sourceInstallationID: old.sourceInstallationID,
            sourceSyncthingDeviceID: old.sourceSyncthingDeviceID, sourcePrivateKey: privateKey
        )
        configuration = try await configurationStore.update { latest in
            guard let latestIndex = latest.shares.firstIndex(where: { $0.id == shareID }) else {
                throw SyncConfigurationError.shareNotFound
            }
            latest.shares[latestIndex].readOnlyInvite = readOnly
            latest.shares[latestIndex].readWriteInvite = readWrite
            latest.shares[latestIndex].generation += 1
        }
        await refresh()
        return configuration.shares.first(where: { $0.id == shareID })!
    }

    func resumePendingShareOperations() async {
        guard !isResumingPendingShareOperations else { return }
        isResumingPendingShareOperations = true
        defer { isResumingPendingShareOperations = false }
        guard await serviceManager.state() == .running,
              let configuration = try? await configurationStore.load(),
              !configuration.pendingShareOperations.isEmpty else { return }
        for operation in configuration.pendingShareOperations {
            do {
                switch operation {
                case let .create(URL): _ = try await createOrReuseShare(at: URL)
                case let .join(invite, URL): _ = try await joinShare(invite, at: URL)
                }
                _ = try await configurationStore.update { latest in
                    latest.pendingShareOperations.removeAll { $0.id == operation.id }
                    latest.pendingShareOperationErrors.removeValue(forKey: operation.id)
                }
            } catch {
                _ = try? await configurationStore.update { latest in
                    guard latest.pendingShareOperations.contains(where: { $0.id == operation.id }) else { return }
                    latest.pendingShareOperationErrors[operation.id] = redactedPendingError(error, for: operation)
                }
            }
        }
        await refresh()
    }

    func pendingShareOperationSummaries() async -> [PendingShareOperationSummary] {
        guard let configuration = try? await configurationStore.load() else { return [] }
        return pendingOperationSummaries(configuration)
    }

    func cancelPendingShareOperation(id: String) async throws {
        _ = try await configurationStore.update { configuration in
            guard let operation = configuration.pendingShareOperations.first(where: { $0.id == id || $0.redactedID == id }) else {
                throw SyncConfigurationError.shareNotFound
            }
            configuration.pendingShareOperations.removeAll { $0.id == operation.id }
            configuration.pendingShareOperationErrors.removeValue(forKey: operation.id)
        }
        await refresh()
    }

    func retryPendingShareOperation(id: String) async throws {
        let configuration = try await configurationStore.update { configuration in
            guard let operation = configuration.pendingShareOperations.first(where: { $0.id == id || $0.redactedID == id }) else {
                throw SyncConfigurationError.shareNotFound
            }
            configuration.pendingShareOperationErrors.removeValue(forKey: operation.id)
        }
        guard configuration.pendingShareOperations.contains(where: { $0.id == id || $0.redactedID == id }) else {
            throw SyncConfigurationError.shareNotFound
        }
        await resumePendingShareOperations()
    }

    #if os(iOS)
    /// The same passes, in the same order and at the same 5 s interval, as the
    /// Mac helper's supervision loop. Nothing here runs once the app leaves the
    /// foreground. A pass cut short leaves its durable pending enrollment for the
    /// next launch.
    func enrollmentLoop() async {
        let manager = serviceManager
        let engine = ShareEnrollmentEngine(
            access: CoordinatorEnrollmentAccess(store: configurationStore, identityStore: identityStore),
            rest: URLSessionShareEnrollmentREST(session: enrollmentSession) {
                let runtime = try await manager.runtime()
                return (runtime.apiBaseURL, runtime.apiKey)
            }
        )
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            guard await manager.state() == .running else { continue }
            try? await engine.reconcileRevokedSharePeers()
            try? await engine.processPendingShareEnrollments()
            try? await engine.reconcileShareMembers()
            try? await engine.refreshRecipientProofs()
            let announced = announcedDeviceNames
            announcedDeviceNames = [:]
            try? await engine.relabelShareRecipients(announcedNames: announced)
            await refreshNotAdmittedFolders()
        }
    }

    /// Held here at the loop's 5 s pace, because refresh runs on every event and
    /// must not query each joined folder's completion during a transfer.
    private func refreshNotAdmittedFolders() async {
        guard let configuration = try? await configurationStore.load() else { return }
        var notAdmitted = Set<String>()
        for share in configuration.shares where share.isRecipient {
            let completion = try? await client.completion(
                folderID: share.syncthingFolderID,
                deviceID: share.sourceSyncthingDeviceID
            )
            if completion?.remoteState == "notSharing" { notAdmitted.insert(share.syncthingFolderID) }
        }
        guard !Task.isCancelled, notAdmitted != notAdmittedFolderIDs else { return }
        notAdmittedFolderIDs = notAdmitted
        await refresh()
    }

    /// Names from the event loop's own stream, so enrollment needs no second
    /// event subscription.
    func noteAnnouncedDeviceNames(in events: [SyncthingEventDTO]) {
        for event in events where event.type == "DeviceConnected" {
            guard case let .object(data)? = event.data,
                  case let .string(id)? = data["id"],
                  case let .string(name)? = data["deviceName"] else { continue }
            announcedDeviceNames[id] = name
        }
    }
    #endif

    private func queuePending(_ operation: SharePendingOperation) async throws {
        _ = try await configurationStore.update { configuration in
            if !configuration.pendingShareOperations.contains(where: { $0.id == operation.id }) {
                configuration.pendingShareOperations.append(operation)
            }
            configuration.pendingShareOperationErrors.removeValue(forKey: operation.id)
        }
        // Publish from the coordinator so callers observe the queued state in
        // the same session, even though the persisted operation stays private.
        await refresh()
    }

    func pendingOperationSummaries(_ configuration: SyncConfiguration) -> [PendingShareOperationSummary] {
        PendingShareOperationSummary.make(
            from: configuration.pendingShareOperations,
            errors: configuration.pendingShareOperationErrors
        )
    }

    private func redactedPendingError(_ error: Error, for operation: SharePendingOperation) -> String {
        _ = operation
        return SyncDiagnosticRedactor.safePendingShareMessage(ignoring: error)
    }
}

// The Mac helper has its own document. Debug lets the Mac tests use this one.
#if os(iOS) || DEBUG
extension SyncConfiguration: ShareEnrollmentDocument {
    var pairedSyncthingDeviceIDs: Set<String> { Set(pairedDevices.compactMap(\.syncthingDeviceID)) }

    func shareFolderFacts(recordID: UUID) -> ShareEnrollmentFolderFacts? {
        guard let folder = folders.first(where: { $0.id == recordID }) else { return nil }
        return ShareEnrollmentFolderFacts(
            name: folder.name,
            path: folder.localURL?.path ?? "",
            syncthingType: folder.mode == .sendReceive ? "sendreceive" : "sendonly",
            sharedWithSyncthingDeviceIDs: folder.sharedWithSyncthingDeviceIDs
        )
    }

    mutating func addShareMember(_ deviceID: String, toFolderRecordID recordID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == recordID }),
              !folders[index].sharedWithSyncthingDeviceIDs.contains(deviceID) else { return }
        folders[index].sharedWithSyncthingDeviceIDs.append(deviceID)
    }

    mutating func removeShareMember(_ deviceID: String, fromFolderRecordID recordID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == recordID }) else { return }
        folders[index].sharedWithSyncthingDeviceIDs.removeAll { $0 == deviceID }
    }
}

struct CoordinatorEnrollmentAccess: ShareEnrollmentConfigurationAccess {
    let store: SyncConfigurationStore
    let identityStore: DeviceIdentityStore

    func load() async -> SyncConfiguration? { try? await store.load() }

    func mutate<Result: Sendable>(
        _ body: @escaping @Sendable (inout SyncConfiguration) throws -> Result
    ) async throws -> Result {
        // The store's closure runs synchronously inside its own actor.
        let box = EnrollmentResultBox<Result>()
        _ = try await store.update { latest in box.value = try body(&latest) }
        guard let value = box.value else { throw SyncConfigurationError.shareNotFound }
        return value
    }

    func signingIdentity() async throws -> ShareSigningIdentity? {
        let identity = try await identityStore.identity()
        return ShareSigningIdentity(
            installationID: identity.id,
            privateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: identity.privateKey)
        )
    }
}

private final class EnrollmentResultBox<Value>: @unchecked Sendable {
    var value: Value?
}
#endif
