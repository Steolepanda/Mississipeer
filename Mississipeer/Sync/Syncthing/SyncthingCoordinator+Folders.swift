import Foundation
import PeerSyncKit

extension SyncthingCoordinator {
    func addFolder(at URL: URL, mode: SyncFolderMode = .sendOnly) async throws {
        let canonicalURL = canonical(URL)
        let configuration = try await configurationStore.load()
        try validateNewFolder(canonicalURL, in: configuration)

        var record = ManagedSyncFolderRecord(
            id: UUID(),
            syncthingFolderID: "ms-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())",
            libraryID: nil,
            name: canonicalURL.lastPathComponent,
            localURL: canonicalURL,
            mode: mode,
            sharedWithSyncthingDeviceIDs: [],
            isControlFolder: false,
            createdAt: Date()
        )
        #if os(macOS)
        if ProjectFolderRules.looksLikeProject(canonicalURL) {
            // On disk before the engine knows the folder, so its first scan
            // never announces Git data. If that fails, the folder is not added.
            let settings = ProjectFolderSettings()
            try ProjectFolderRules.writeIgnoreFile(in: canonicalURL, settings: settings)
            record.project = settings
        }
        #endif
        _ = try await configurationStore.update { latest in
            try SyncPathValidator.validate(canonicalURL, against: latest.folders.compactMap { $0.isControlFolder ? nil : $0.localURL })
            latest.folders.append(record)
        }
        // Register app intent before media ingestion. A disabled daemon still
        // owns this folder through persisted configuration and reconciles it
        // when enabled. Never expose a standalone local library.
        await indexer.start()
        await indexer.addFolders(at: [canonicalURL])
        if let library = await indexer.currentState().libraries.first(where: {
            $0.rootURL.map(canonical) == canonicalURL
        }) {
            record.libraryID = library.id
            _ = try await configurationStore.update { latest in
                if let index = latest.folders.firstIndex(where: { $0.id == record.id }) {
                    latest.folders[index].libraryID = library.id
                }
            }
        }
        if await serviceManager.state() == .running {
            // Persistence is authoritative; refresh reconciles a transient
            // REST failure without asking the user to add the folder again.
            try? await putFolder(record)
        }
        await refresh()
    }

    func stopSyncing(folderID: UUID) async throws {
        var configuration = try await configurationStore.load()
        guard let record = configuration.folders.first(where: { $0.id == folderID && !$0.isControlFolder }) else {
            throw SyncConfigurationError.missingFolder
        }
        try await client.deleteFolder(id: record.syncthingFolderID)
        configuration.folders.removeAll { $0.id == folderID }
        configuration = try await configurationStore.update { latest in
            latest.folders.removeAll { $0.id == folderID }
            latest.shares.removeAll { $0.folderRecordID == folderID }
        }
        #if os(iOS)
        // A disconnected folder is no longer listed anywhere in the app, so a
        // private one moves back into the Files app instead of becoming
        // unreachable (DEC-0033). Its files are never deleted.
        if let URL = record.localURL, ManagedFolderRoot.isInPrivateDirectory(URL),
           let target = try? ManagedFolderRoot.relocationTarget(for: URL, toPrivate: false) {
            try? FileManager.default.moveItem(at: URL, to: target)
        }
        #endif
        await refresh()
    }

    func setFolderMode(folderID: UUID, mode: SyncFolderMode) async throws {
        var configuration = try await configurationStore.load()
        guard let index = configuration.folders.firstIndex(where: { $0.id == folderID && !$0.isControlFolder }) else {
            throw SyncConfigurationError.missingFolder
        }
        if configuration.folders[index].isShareFolder, mode == .sendReceive {
            throw SyncConfigurationError.readWriteActivationRequiresConfirmation
        }
        configuration.folders[index].mode = mode
        configuration = try await configurationStore.update { latest in
            guard let latestIndex = latest.folders.firstIndex(where: { $0.id == folderID && !$0.isControlFolder }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[latestIndex].mode = mode
        }
        try await putFolder(configuration.folders[index])
        await refresh()
    }

    func setFolderPaused(folderID: UUID, paused: Bool) async throws {
        let configuration = try await configurationStore.load()
        guard let record = configuration.folders.first(where: { $0.id == folderID }) else {
            throw SyncConfigurationError.missingFolder
        }
        // Persist first: the reconciler treats the stored record as authoritative
        // and would otherwise resume the folder on the next refresh.
        _ = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else { return }
            latest.folders[index].isPaused = paused
        }
        // Resuming a folder an agent holds is the owner's "sync now anyway".
        if !paused { try configurationStore.holds.overrideHolds(on: folderID) }
        var raw = try await rawFolder(for: record)
        raw.paused = paused || configurationStore.holds.isHeld(folderID)
        Self.applyManagedPullOrder(to: &raw)
        try await client.putFolder(raw)
        if !raw.paused { try? configurationStore.holds.finishedResuming(folderID) }
        await refresh()
    }

    func rescanFolder(folderID: UUID) async throws {
        let configuration = try await configurationStore.load()
        guard let record = configuration.folders.first(where: { $0.id == folderID && !$0.isControlFolder }) else {
            throw SyncConfigurationError.missingFolder
        }
        try await client.scan(folderID: record.syncthingFolderID)
        if let libraryID = record.libraryID { await indexer.rescan(libraryID: libraryID) }
        conflictCounts.invalidate(folderID)
        await refresh()
    }

    func shareFolder(folderID: UUID, with deviceID: UUID, shared: Bool) async throws {
        var configuration = try await configurationStore.load()
        guard let folderIndex = configuration.folders.firstIndex(where: { $0.id == folderID }),
              let syncthingDeviceID = configuration.pairedDevices.first(where: { $0.id == deviceID })?.syncthingDeviceID else {
            throw SyncConfigurationError.missingDevice
        }
        if shared {
            if !configuration.folders[folderIndex].sharedWithSyncthingDeviceIDs.contains(syncthingDeviceID) {
                configuration.folders[folderIndex].sharedWithSyncthingDeviceIDs.append(syncthingDeviceID)
            }
        } else {
            configuration.folders[folderIndex].sharedWithSyncthingDeviceIDs.removeAll { $0 == syncthingDeviceID }
        }
        configuration = try await configurationStore.update { latest in
            guard let latestIndex = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[latestIndex].sharedWithSyncthingDeviceIDs = configuration.folders[folderIndex].sharedWithSyncthingDeviceIDs
        }
        try await putFolder(configuration.folders[folderIndex])
        await refresh()
    }

    func acceptFolder(
        _ syncthingFolderID: String,
        from deviceID: String,
        at URL: URL,
        mode: SyncFolderMode = .receiveOnly
    ) async throws {
        #if !os(macOS)
        throw SyncConfigurationError.macOnly
        #else
        let canonicalURL = canonical(URL)
        var configuration = try await configurationStore.load()
        try SyncthingFolderIDValidator.validateAvailable(
            syncthingFolderID,
            among: configuration.folders.map(\.syncthingFolderID)
        )
        try validateNewFolder(canonicalURL, in: configuration)
        let pending = try await client.pendingFolders().first { $0.folderID == syncthingFolderID }
        var record = ManagedSyncFolderRecord(
            id: UUID(),
            syncthingFolderID: syncthingFolderID,
            libraryID: nil,
            name: pending?.offeredBy[deviceID]?.label ?? canonicalURL.lastPathComponent,
            localURL: canonicalURL,
            mode: mode,
            sharedWithSyncthingDeviceIDs: [deviceID],
            isControlFolder: false,
            createdAt: Date()
        )
        configuration.folders.append(record)
        configuration = try await configurationStore.update { latest in
            try SyncthingFolderIDValidator.validateAvailable(syncthingFolderID, among: latest.folders.map(\.syncthingFolderID))
            try SyncPathValidator.validate(canonicalURL, against: latest.folders.compactMap { $0.isControlFolder ? nil : $0.localURL })
            if !latest.folders.contains(where: { $0.id == record.id }) { latest.folders.append(record) }
        }
        await indexer.start()
        await indexer.addFolders(at: [canonicalURL])
        if let library = await indexer.currentState().libraries.first(where: { $0.rootURL.map(canonical) == canonicalURL }) {
            record.libraryID = library.id
            _ = try await configurationStore.update { latest in
                if let index = latest.folders.firstIndex(where: { $0.id == record.id }) { latest.folders[index].libraryID = library.id }
            }
        }
        try await putFolder(record)
        await refresh()
        #endif
    }

    func rejectPendingFolder(_ folder: PendingFolder) async throws {
        try await client.rejectPendingFolder(
            id: folder.syncthingFolderID,
            deviceID: folder.offeredBySyncthingDeviceID
        )
        await refresh()
    }

    /// Keeps each project folder's rules in place, so a hand edit, a restart or
    /// a rewritten `.stignore` cannot start syncing Git data (DEC-0040). Lines
    /// outside Mississipeer's block are the owner's and stay.
    func reconcileProjectIgnores(_ configuration: SyncConfiguration) async {
        for record in configuration.folders where !record.isControlFolder && !record.isSelective {
            guard let settings = record.project,
                  let current = try? await client.loadIgnores(folderID: record.syncthingFolderID) else { continue }
            let expected = ProjectFolderRules.merged(existing: current.ignore, settings: settings)
            guard current.ignore != expected else { continue }
            _ = try? await client.setIgnores(folderID: record.syncthingFolderID, patterns: expected)
        }
    }

    func setProjectSettings(folderID: UUID, settings: ProjectFolderSettings?) async throws {
        #if !os(macOS)
        throw SyncConfigurationError.macOnly
        #else
        let record = try await folderRecord(id: folderID)
        guard !record.isSelective else { throw SyncConfigurationError.selectiveProjectFolder }
        guard record.project != settings else { return }
        // Saved first when rules stay on, so a failure below is repaired by the
        // next refresh. Turning them off changes the engine first: a failure
        // then leaves the folder a project instead of leaving stray rules.
        if settings != nil { try await saveProject(settings, folderID: folderID) }
        if await serviceManager.state() == .running {
            let current = try await client.loadIgnores(folderID: record.syncthingFolderID)
            _ = try await client.setIgnores(
                folderID: record.syncthingFolderID,
                patterns: ProjectFolderRules.merged(existing: current.ignore, settings: settings)
            )
        } else if let root = record.localURL {
            try ProjectFolderRules.writeIgnoreFile(in: root, settings: settings)
        }
        if settings == nil { try await saveProject(nil, folderID: folderID) }
        await refresh()
        #endif
    }

    private func saveProject(_ settings: ProjectFolderSettings?, folderID: UUID) async throws {
        _ = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[index].project = settings
        }
    }

    func validateNewFolder(_ URL: URL, in configuration: SyncConfiguration) throws {
        try SyncPathValidator.validate(URL, against: configuration.folders.compactMap { $0.isControlFolder ? nil : $0.localURL })
    }

    func validateSourceFolder(_ URL: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: URL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SyncConfigurationError.sourceFolderMissing
        }
    }

    func canonical(_ URL: URL) -> URL {
        SyncPathValidator.canonical(URL)
    }
}
