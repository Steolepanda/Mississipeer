import Foundation
import PeerSyncKit

extension SyncthingCoordinator {
    /// Creates the hidden control folder that carries pairing invitations and
    /// signed manifests, once per installation.
    func ensureControlFolder() async throws {
        guard try await configurationStore.load().controlFolderID == nil else { return }
        let identity = try await identityStore.identity()
        let folderID = "mississipeer-control-\(identity.id.uuidString.lowercased())"
        try FileManager.default.createDirectory(at: SyncPaths.controlDirectory(), withIntermediateDirectories: true)
        _ = try await configurationStore.update { latest in
            guard latest.controlFolderID == nil else { return }
            latest.controlFolderID = folderID
            latest.folders.append(ManagedSyncFolderRecord(
                id: UUID(),
                syncthingFolderID: folderID,
                libraryID: nil,
                name: "Mississipeer Control",
                localURL: SyncPaths.controlDirectory(),
                mode: .sendReceive,
                sharedWithSyncthingDeviceIDs: latest.pairedDevices.compactMap(\.syncthingDeviceID),
                isControlFolder: true,
                createdAt: Date()
            ))
        }
    }

    func reconcileDevices(
        _ configuration: SyncConfiguration,
        existing: [SyncthingDeviceConfigurationDTO]
    ) async throws {
        let existingIDs = Set(existing.map(\.deviceID))
        for paired in configuration.pairedDevices {
            guard let id = paired.syncthingDeviceID,
                  SyncthingDeviceIDValidator.isValid(id),
                  !existingIDs.contains(id) else { continue }
            try await client.putDevice(SyncthingDeviceConfigurationDTO(deviceID: id, name: paired.name))
        }
    }

    func ensureLibraryBindings(configuration: inout SyncConfiguration) async {
        // A batch adds its libraries together at its end (DEC-0048).
        guard folderBatchesInProgress == 0 else { return }
        // Loading a large media index takes seconds, and the folders do not
        // need it. Bindings are settled by one more refresh once it is loaded.
        guard await indexer.hasStarted() else {
            if indexerStart == nil {
                indexerStart = Task { [weak self, indexer] in
                    await indexer.start()
                    await self?.refresh()
                }
            }
            return
        }
        let roots = Dictionary(configuration.folders.compactMap { folder in
            folder.isControlFolder ? nil : folder.localURL.map { (folder.id, canonical($0)) }
        }, uniquingKeysWith: { first, _ in first })
        func byRoot(_ libraries: [Library]) -> [URL: UUID] {
            Dictionary(libraries.compactMap { library in library.rootURL.map { (canonical($0), library.id) } },
                       uniquingKeysWith: { first, _ in first })
        }
        // Reading the whole media index on every refresh takes seconds in a
        // large library, so it is read only when the folders changed.
        var libraries = byRoot(await indexer.loadedLibraries())
        if Set(libraries.keys) != Set(roots.values) { libraries = byRoot(await indexer.currentState().libraries) }
        let missing = Set(roots.values).subtracting(libraries.keys)
        if !missing.isEmpty {
            await indexer.addFolders(at: missing.sorted { $0.path < $1.path })
            libraries = byRoot(await indexer.currentState().libraries)
        }
        var changed = false
        for index in configuration.folders.indices {
            guard let root = roots[configuration.folders[index].id] else { continue }
            if configuration.folders[index].libraryID != libraries[root] {
                configuration.folders[index].libraryID = libraries[root]
                changed = true
            }
        }
        if changed {
            let libraryIDs = Dictionary(
                configuration.folders.map { ($0.id, $0.libraryID) },
                uniquingKeysWith: { first, _ in first }
            )
            if let updated = try? await configurationStore.update({ latest in
                for index in latest.folders.indices {
                    guard let libraryID = libraryIDs[latest.folders[index].id] else { continue }
                    latest.folders[index].libraryID = libraryID
                }
            }) {
                configuration = updated
            }
        }
    }

    func adoptDiscoveredControlInvitationIfNeeded(
        pendingFolders: [SyncthingPendingFolderDTO],
        configuration: inout SyncConfiguration
    ) async {
        guard !configuration.preferences.isHomeHub,
              let controlIndex = configuration.folders.firstIndex(where: \.isControlFolder),
              let invitation = pendingFolders.first(where: { pending in
                  pending.folderID.hasPrefix("mississipeer-control-") &&
                  pending.folderID != configuration.controlFolderID &&
                  pending.offeredBy.keys.contains(where: { offeredBy in
                      configuration.pairedDevices.contains { $0.syncthingDeviceID == offeredBy }
                  })
              }), let offeringDeviceID = invitation.offeredBy.keys.first(where: { offeredBy in
                  configuration.pairedDevices.contains { $0.syncthingDeviceID == offeredBy }
              }) else { return }

        let previousID = configuration.folders[controlIndex].syncthingFolderID
        try? await client.deleteFolder(id: previousID)
        if let updated = try? await configurationStore.update({ latest in
            guard let latestControlIndex = latest.folders.firstIndex(where: \.isControlFolder) else { return }
            latest.folders[latestControlIndex].syncthingFolderID = invitation.folderID
            latest.folders[latestControlIndex].sharedWithSyncthingDeviceIDs = Array(Set(
                latest.folders[latestControlIndex].sharedWithSyncthingDeviceIDs + [offeringDeviceID]
            )).sorted()
            latest.controlFolderID = invitation.folderID
        }) {
            configuration = updated
        }
    }

    func reconcileFolders(
        _ configuration: SyncConfiguration,
        existing: [SyncthingFolderConfigurationDTO]? = nil,
        localDeviceID: String? = nil
    ) async throws {
        let existingFolders: [SyncthingFolderConfigurationDTO]
        if let existing {
            existingFolders = existing
        } else {
            existingFolders = try await client.folders()
        }
        var localID = localDeviceID
        if localID == nil { localID = try? await client.systemStatus().myID }
        let existingByID = Dictionary(
            existingFolders.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for record in configuration.folders {
            guard record.localURL != nil else { continue }
            var desired = folderDTO(record)
            if let current = existingByID[record.syncthingFolderID] {
                Self.preservePendingJoinLabel(of: current, in: &desired)
                if !Self.folderConfigurationNeedsUpdate(current: current, desired: desired, localDeviceID: localID) { continue }
            }
            try await client.putFolder(desired)
        }
    }

    /// Syncthing always lists the local device in a folder's devices, while
    /// Mississipeer records only peers. Comparing without the local device
    /// keeps an unchanged folder from being re-PUT on every refresh, which
    /// otherwise feeds ConfigSaved events back into the event loop.
    static func folderConfigurationNeedsUpdate(
        current: SyncthingFolderConfigurationDTO,
        desired: SyncthingFolderConfigurationDTO,
        localDeviceID: String? = nil
    ) -> Bool {
        var currentDevices = Set(current.devices.map(\.deviceID))
        var desiredDevices = Set(desired.devices.map(\.deviceID))
        if let localDeviceID {
            currentDevices.remove(localDeviceID)
            desiredDevices.remove(localDeviceID)
        }
        return current.path != desired.path ||
            current.type != desired.type ||
            current.paused != desired.paused ||
            currentDevices != desiredDevices ||
            current.order != desired.order ||
            // Absent means the engine's defaults, 10 s and automatic.
            (current.fsWatcherDelayS ?? 10) != (desired.fsWatcherDelayS ?? 10) ||
            (current.fsWatcherTimeoutS ?? 0) != (desired.fsWatcherTimeoutS ?? 0) ||
            // Absent means off. A filter is compared only when Mississipeer sets one.
            (current.sendXattrs ?? false) != (desired.sendXattrs ?? false) ||
            (current.syncXattrs ?? false) != (desired.syncXattrs ?? false) ||
            (desired.xattrFilter != nil && current.xattrFilter != desired.xattrFilter)
    }

    /// Finder tags are scanned and applied by Macs only (DEC-0045). Applied to every managed
    /// folder record except the control folder, so the engine's options follow
    /// the folder's type on each reconcile.
    static func applyFinderTagSync(to folder: inout SyncthingFolderConfigurationDTO) {
        let options = FinderTagSync.options(folderType: folder.type)
        folder.sendXattrs = options.sendXattrs
        folder.syncXattrs = options.syncXattrs
        folder.xattrFilter = SyncthingXattrFilterDTO(
            entries: FinderTagSync.filterEntries.map { SyncthingXattrFilterEntryDTO(match: $0.match, permit: $0.permit) },
            maxSingleEntrySize: FinderTagSync.maximumEntrySize,
            maxTotalSize: FinderTagSync.maximumEntrySize
        )
    }

    /// A recipient's folder label carries its signed join proof until the
    /// source admits it. Rewriting the label to the folder name would strand
    /// the join, so an existing proof label is always kept.
    static func preservePendingJoinLabel(
        of current: SyncthingFolderConfigurationDTO,
        in desired: inout SyncthingFolderConfigurationDTO
    ) {
        if ShareJoinProof.isPendingLabel(current.label) {
            desired.label = current.label
        }
    }

    static func applyManagedPullOrder(to folder: inout SyncthingFolderConfigurationDTO) {
        folder.order = SyncthingFolderConfigurationDTO.smallestFirstOrder
    }

    func putFolder(_ record: ManagedSyncFolderRecord) async throws {
        var desired = folderDTO(record)
        if let current = try? await client.folders().first(where: { $0.id == record.syncthingFolderID }) {
            Self.preservePendingJoinLabel(of: current, in: &desired)
        }
        try await client.putFolder(desired)
    }

    func rawFolder(for record: ManagedSyncFolderRecord) async throws -> SyncthingFolderConfigurationDTO {
        guard let raw = try await client.folders().first(where: { $0.id == record.syncthingFolderID }) else {
            throw SyncConfigurationError.missingFolder
        }
        return raw
    }

    private func folderDTO(_ record: ManagedSyncFolderRecord) -> SyncthingFolderConfigurationDTO {
        var folder = SyncthingFolderConfigurationDTO(
            id: record.syncthingFolderID,
            label: record.name,
            path: record.localURL?.path ?? "",
            type: record.mode.syncthingValue,
            devices: record.sharedWithSyncthingDeviceIDs.map(SyncthingFolderDeviceDTO.init(deviceID:)),
            paused: record.isPaused || configurationStore.holds.isHeld(record.id),
            fsWatcherDelayS: record.project == nil ? nil : ProjectFolderRules.watcherDelay,
            fsWatcherTimeoutS: record.project == nil ? nil : ProjectFolderRules.watcherTimeout
        )
        if !record.isControlFolder { Self.applyFinderTagSync(to: &folder) }
        return folder
    }

    func addDeviceToControlFolder(_ syncthingID: String, configuration: inout SyncConfiguration) {
        guard let index = configuration.folders.firstIndex(where: \.isControlFolder) else { return }
        if !configuration.folders[index].sharedWithSyncthingDeviceIDs.contains(syncthingID) {
            configuration.folders[index].sharedWithSyncthingDeviceIDs.append(syncthingID)
        }
    }

    func pairedIDs(for record: ManagedSyncFolderRecord, configuration: SyncConfiguration) -> [UUID] {
        configuration.pairedDevices.filter {
            guard let id = $0.syncthingDeviceID else { return false }
            return record.sharedWithSyncthingDeviceIDs.contains(id)
        }.map(\.id)
    }
}
