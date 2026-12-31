import Foundation
import PeerSyncKit

extension SyncthingCoordinator {
    func refresh() async {
        let generation = snapshotGeneration
        var configuration: SyncConfiguration
        do {
            configuration = try await configurationStore.load()
        } catch {
            guard generation == snapshotGeneration else { return }
            currentSnapshot.errorMessage = SyncDiagnosticRedactor.safeRefreshMessage(ignoring: error)
            currentSnapshot.updatedAt = Date()
            publish()
            return
        }

        await ensureLibraryBindings(configuration: &configuration)
        guard generation == snapshotGeneration else { return }

        // Relaunches the app-session helper if it exited; a no-op elsewhere.
        _ = await serviceManager.ensureAppSessionRuntime()
        let serviceState = await serviceManager.state()
        let backgroundApprovalRequired = await serviceManager.backgroundRegistrationRequiresApproval()
        guard generation == snapshotGeneration else { return }
        let becameRunning = serviceState == .running && lastObservedServiceState != .running
        lastObservedServiceState = serviceState
        if becameRunning {
            Task { [weak self] in await self?.resumePendingShareOperations() }
        }
        guard serviceState == .running else {
            guard generation == snapshotGeneration else { return }
            currentSnapshot = SyncSnapshot(
                serviceState: serviceState,
                backgroundSyncEnabled: configuration.preferences.backgroundSyncEnabled,
                isHomeHub: configuration.preferences.isHomeHub,
                overallStatus: .offline,
                localSyncthingDeviceID: nil,
                syncthingVersion: nil,
                folders: configuration.folders.filter { !$0.isControlFolder }.map { record in
                    SyncFolder(
                        id: record.id,
                        syncthingFolderID: record.syncthingFolderID,
                        libraryID: record.libraryID,
                        name: record.name,
                        localURL: record.localURL,
                        mode: record.mode,
                        health: .unavailable(serviceState.label),
                        progress: 0,
                        totalBytes: 0,
                        totalItems: 0,
                        sharedWithDeviceIDs: pairedIDs(for: record, configuration: configuration),
                        conflictCount: 0,
                        isPaused: false,
                        isRemoteOnly: false,
                        isShareFolder: record.isShareFolder,
                        lastUpdatedAt: nil,
                        peerCounts: SyncFolderPeerCounts(
                            sharedWith: record.sharedWithSyncthingDeviceIDs,
                            localDeviceID: currentSnapshot.localSyncthingDeviceID,
                            connectedDeviceIDs: []
                        ),
                        isSelective: record.isSelective,
                        selectedPaths: record.selectedPaths,
                        onlineOnlyPaths: record.onlineOnlyPaths,
                        // Without it a stopped engine would show private
                        // folders while private mode is locked (DEC-0033).
                        isPrivate: record.isPrivate,
                        groupID: record.groupID
                    )
                },
                devices: configuration.pairedDevices,
                pendingDevices: [],
                pendingFolders: [],
                provisionalShareDevices: configuration.provisionalShareDevices,
                pendingShareOperations: pendingOperationSummaries(configuration),
                backgroundApprovalRequired: backgroundApprovalRequired,
                errorMessage: serviceState == .requiresApproval ? "Allow Mississipeer in Login Items to start background sync." : nil,
                updatedAt: Date(),
                folderGroups: configuration.folderGroups
            )
            publish()
            return
        }

        do {
            async let systemStatus = client.systemStatus()
            async let version = client.version()
            async let rawDevices = client.devices()
            async let rawFolders = client.folders()
            async let connections = client.connections()
            async let pendingDevices = client.pendingDevices()
            async let pendingFolders = client.pendingFolders()
            let base = try await (
                systemStatus, version, rawDevices, rawFolders, connections, pendingDevices, pendingFolders
            )
            guard generation == snapshotGeneration else { return }

            noteDaemonInstance(base.0)
            #if os(iOS)
            // Off the refresh path so no suspension lands between the generation
            // check and the snapshot it guards.
            let (localID, devices) = (base.0.myID, base.2)
            Task { await self.announceDeviceKind(localID: localID, devices: devices) }
            #endif

            await adoptDiscoveredControlInvitationIfNeeded(pendingFolders: base.6, configuration: &configuration)
            guard generation == snapshotGeneration else { return }
            await adoptAnnouncedColors(pendingFolders: base.6, configuration: &configuration)
            guard generation == snapshotGeneration else { return }
            try await reconcileDevices(configuration, existing: base.2)
            guard generation == snapshotGeneration else { return }
            await reconcileOldVersions(configuration, engineRestarted: becameRunning)
            guard generation == snapshotGeneration else { return }
            try await reconcileFolders(configuration, existing: base.3, localDeviceID: base.0.myID)
            guard generation == snapshotGeneration else { return }
            await announceColors(
                configuration,
                existing: base.3,
                engineDeviceIDs: Set(base.2.map(\.deviceID)),
                localDeviceID: base.0.myID
            )
            guard generation == snapshotGeneration else { return }
            await announceFolderCopies(configuration, existing: base.3, pending: base.6, localDeviceID: base.0.myID)
            guard generation == snapshotGeneration else { return }
            finishRestoringFullCopies(configuration)
            await reconcileSelectiveIgnores(configuration)
            guard generation == snapshotGeneration else { return }
            await reconcileProjectIgnores(configuration)
            guard generation == snapshotGeneration else { return }
            noteInboundBytes(base.4)

            let peerTransports = base.4.connections
                .filter { $0.value.connected && $0.key != base.0.myID }
                .mapValues { PeerTransport.classify(address: $0.address, type: $0.type, isLocal: $0.isLocal) }
            var pairedDevices = configuration.pairedDevices
            for index in pairedDevices.indices {
                guard let syncthingID = pairedDevices[index].syncthingDeviceID else { continue }
                pairedDevices[index].connectionType = nil
                pairedDevices[index].isLocalConnection = nil
                pairedDevices[index].cableTransport = nil
                if let connection = base.4.connections[syncthingID] {
                    pairedDevices[index].connectionState = connection.paused == true ? .paused : connection.connected ? .online : .offline
                    pairedDevices[index].connectionType = connection.connected ? connection.type : nil
                    pairedDevices[index].isLocalConnection = connection.connected ? connection.isLocal : nil
                    pairedDevices[index].cableTransport = connection.connected
                        ? CablePlanner.cableTransportLabel(address: connection.address) : nil
                    if connection.connected { pairedDevices[index].lastSeen = connection.at ?? Date() }
                }
            }

            var folders: [SyncFolder] = []
            let agentHolds = (try? configurationStore.holds.load())?.holds ?? []
            for record in configuration.folders where !record.isControlFolder {
                let holding = agentHolds.filter { $0.folder == record.id }.map(\.agent)
                let raw = base.3.first { $0.id == record.syncthingFolderID }
                let status = try? await client.folderStatus(id: record.syncthingFolderID)
                guard generation == snapshotGeneration else { return }
                let errors = (try? await client.folderErrors(id: record.syncthingFolderID)) ?? []
                guard generation == snapshotGeneration else { return }
                let localBytes = record.isSelective && status != nil ? await localBytes(of: record.syncthingFolderID) : nil
                guard generation == snapshotGeneration else { return }
                let total = status?.globalBytes ?? 0
                let inSync = status?.inSyncBytes ?? 0
                let progress = total > 0 ? min(1, Double(inSync) / Double(total)) : 1
                let totalItems = (status?.globalFiles ?? 0) + (status?.globalDirectories ?? 0)
                let activity = activityTracker.activity(
                    folder: record.syncthingFolderID,
                    state: status?.state,
                    isPaused: raw?.paused ?? false,
                    globalItems: totalItems,
                    needBytes: status?.needBytes ?? 0
                )
                let health = folderHealth(raw: raw, status: status, errors: errors, devices: pairedDevices, record: record)
                let sourceWait = sourceWait(
                    record: record,
                    configuration: configuration,
                    connections: base.4
                )
                folders.append(SyncFolder(
                    id: record.id,
                    syncthingFolderID: record.syncthingFolderID,
                    libraryID: record.libraryID,
                    name: record.name,
                    localURL: record.localURL,
                    mode: record.mode,
                    health: health,
                    progress: progress,
                    totalBytes: total,
                    totalItems: totalItems,
                    sharedWithDeviceIDs: pairedIDs(for: record, configuration: configuration),
                    conflictCount: cachedConflictCount(for: record),
                    isPaused: raw?.paused ?? false,
                    isRemoteOnly: false,
                    isShareFolder: record.isShareFolder,
                    lastUpdatedAt: Date(),
                    peerCounts: SyncFolderPeerCounts(
                        sharedWith: record.sharedWithSyncthingDeviceIDs,
                        localDeviceID: base.0.myID,
                        connections: peerTransports
                    ),
                    sourceWait: sourceWait,
                    isSelective: record.isSelective,
                    selectedPaths: record.selectedPaths,
                    onlineOnlyPaths: record.onlineOnlyPaths,
                    needBytes: status?.needBytes ?? 0,
                    localBytes: localBytes,
                    needFiles: status?.needFiles ?? 0,
                    isPrivate: record.isPrivate,
                    activity: activity,
                    project: record.project,
                    agentHold: holding.isEmpty ? nil : SyncFolderAgentHold(agents: holding, isPausedByOwner: record.isPaused),
                    groupID: record.groupID,
                    isDriveDisconnected: DriveConnection.isDisconnected(record.localURL)
                ))
            }
            activityTracker.finishRefresh()

            let localIdentityID = try? await identityStore.identity().id
            guard generation == snapshotGeneration else { return }
            // uniquingKeysWith: duplicate ids must not trap. Colliding records
            // are a recoverable state (see the manifest reconciliation below),
            // and crashing the app would be strictly worse than picking one.
            let pinnedKeys = Dictionary(
                pairedDevices.compactMap { device in device.publicKey.map { (device.id, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
            let manifests = await manifestRepository.readValidManifests(
                localInstallationID: localIdentityID,
                pinnedKeys: pinnedKeys
            )
            guard generation == snapshotGeneration else { return }
            var didPinIdentity = false
            for signed in manifests {
                guard Date().timeIntervalSince(signed.manifest.emittedAt) < 180 else { continue }
                // Match on the Syncthing device ID only. It is the one identifier
                // the daemon itself enforces for this peer. Matching on the
                // manifest's self-declared installation ID as well would let a
                // manifest select which local record it binds to.
                guard let index = pairedDevices.firstIndex(where: {
                    $0.syncthingDeviceID != nil &&
                    $0.syncthingDeviceID == signed.manifest.syncthingDeviceID
                }) else { continue }
                // Only ever fill an empty key. Replacing a pinned key would let a
                // peer evict a trusted device by publishing a manifest under its
                // device ID.
                guard pairedDevices[index].publicKey == nil else { continue }
                // Never let a manifest claim an installation identity that another
                // record already represents.
                guard !pairedDevices.contains(where: {
                    $0.id != pairedDevices[index].id &&
                    ($0.id == signed.manifest.installationID || $0.remoteInstallationID == signed.manifest.installationID)
                }) else { continue }
                pairedDevices[index].publicKey = signed.manifest.publicKey
                pairedDevices[index].publicKeyFingerprint = DeviceIdentityStore.fingerprint(for: signed.manifest.publicKey)
                pairedDevices[index].remoteInstallationID = signed.manifest.installationID
                let recordID = pairedDevices[index].id
                if let configurationIndex = configuration.pairedDevices.firstIndex(where: { $0.id == recordID }) {
                    configuration.pairedDevices[configurationIndex] = pairedDevices[index]
                    didPinIdentity = true
                }
            }
            if didPinIdentity {
                let latestPairedDevices = configuration.pairedDevices
                _ = try? await configurationStore.update { latest in
                    for device in latestPairedDevices {
                        guard let index = latest.pairedDevices.firstIndex(where: { $0.id == device.id }) else { continue }
                        latest.pairedDevices[index] = device
                    }
                }
                guard generation == snapshotGeneration else { return }
            }
            let localFolderIDs = Set(folders.map(\.syncthingFolderID))
            for signed in manifests {
                // Bind on the daemon-enforced device ID plus the pinned key. The
                // record's local id is not required to equal the peer's own
                // installation id, because devices admitted by local discovery are
                // keyed locally until their first manifest arrives.
                guard let sourceDevice = pairedDevices.first(where: {
                    $0.syncthingDeviceID != nil &&
                    $0.syncthingDeviceID == signed.manifest.syncthingDeviceID &&
                    $0.publicKey == signed.manifest.publicKey
                }) else { continue }
                let manifestIsStale = Date().timeIntervalSince(signed.manifest.emittedAt) >= 180
                for remote in signed.manifest.folders where !localFolderIDs.contains(remote.syncthingFolderID) {
                    if let index = folders.firstIndex(where: { $0.isRemoteOnly && $0.syncthingFolderID == remote.syncthingFolderID }) {
                        if !folders[index].sharedWithDeviceIDs.contains(sourceDevice.id) {
                            folders[index].sharedWithDeviceIDs.append(sourceDevice.id)
                        }
                        folders[index].totalBytes = max(folders[index].totalBytes, remote.totalBytes)
                        folders[index].totalItems = max(folders[index].totalItems, remote.totalItems)
                        folders[index].progress = max(folders[index].progress, remote.progress)
                        folders[index].conflictCount = max(folders[index].conflictCount, remote.conflictCount)
                        folders[index].lastUpdatedAt = max(folders[index].lastUpdatedAt ?? .distantPast, signed.manifest.emittedAt)
                        if manifestIsStale {
                            if case .remoteOnly = folders[index].health {
                                // Another trusted peer published fresh status for this folder.
                            } else {
                                folders[index].health = .stale(sourceDevice.name)
                            }
                        } else {
                            folders[index].health = .remoteOnly
                        }
                    } else {
                        folders.append(SyncFolder(
                            id: remote.id,
                            syncthingFolderID: remote.syncthingFolderID,
                            libraryID: nil,
                            name: remote.name,
                            localURL: nil,
                            mode: remote.mode,
                            health: manifestIsStale ? .stale(sourceDevice.name) : .remoteOnly,
                            progress: remote.progress,
                            totalBytes: remote.totalBytes,
                            totalItems: remote.totalItems,
                            sharedWithDeviceIDs: [sourceDevice.id],
                            conflictCount: remote.conflictCount,
                            isPaused: false,
                            isRemoteOnly: true,
                            isShareFolder: false,
                            lastUpdatedAt: signed.manifest.emittedAt
                        ))
                    }
                }
            }

            let sharePendingDeviceIDs = Set(base.6.flatMap { folder in
                folder.offeredBy.compactMap { deviceID, offer in
                    ShareJoinProof.isPendingLabel(offer.label) ? deviceID : nil
                }
            })
            let mappedPending = base.5.filter { !sharePendingDeviceIDs.contains($0.key) }.map { id, pending in
                PendingDevice(
                    syncthingDeviceID: id,
                    name: pending.name.isEmpty ? "Nearby Mac" : pending.name,
                    address: pending.address,
                    discoveredAt: pending.time
                )
            }.sorted { $0.discoveredAt > $1.discoveredAt }
            // A color announcement or member list is data, not a folder to accept
            // (DEC-0043, DEC-0047); both begin with this prefix.
            let mappedPendingFolders = base.6.filter {
                !$0.folderID.hasPrefix(FolderColorAnnouncement.folderIDPrefix)
            }.flatMap { folder in
                folder.offeredBy.compactMap { deviceID, offer -> PendingFolder? in
                    guard !ShareJoinProof.isPendingLabel(offer.label) else { return nil }
                    return PendingFolder(
                        syncthingFolderID: folder.folderID,
                        name: offer.label.isEmpty ? folder.folderID : offer.label,
                        offeredBySyncthingDeviceID: deviceID,
                        offeredAt: offer.time
                    )
                }
            }

            var overall = SyncStatusReducer.reduce(folders: folders, devices: pairedDevices)
            let discoveryError = base.0.discoveryEnabled == false
                ? "Device discovery is unavailable. Check network access and try again."
                : nil
            if let discoveryError { overall = .failed(message: discoveryError) }

            guard generation == snapshotGeneration else { return }
            currentSnapshot = SyncSnapshot(
                serviceState: .running,
                backgroundSyncEnabled: configuration.preferences.backgroundSyncEnabled,
                isHomeHub: configuration.preferences.isHomeHub,
                overallStatus: overall,
                localSyncthingDeviceID: base.0.myID,
                syncthingVersion: base.1.version,
                folders: folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                devices: pairedDevices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                pendingDevices: mappedPending,
                pendingFolders: mappedPendingFolders,
                provisionalShareDevices: configuration.provisionalShareDevices,
                pendingShareOperations: pendingOperationSummaries(configuration),
                backgroundApprovalRequired: backgroundApprovalRequired,
                errorMessage: discoveryError,
                updatedAt: Date(),
                downloadBytesPerSecond: smoothedInboundRate,
                recentDownloadBytesPerSecond: recentInboundRate,
                folderGroups: configuration.folderGroups
            )
        } catch {
            guard generation == snapshotGeneration else { return }
            currentSnapshot.serviceState = .starting
            currentSnapshot.overallStatus = .offline
            currentSnapshot.errorMessage = SyncDiagnosticRedactor.safeRefreshMessage(ignoring: error)
            currentSnapshot.updatedAt = Date()
        }
        guard generation == snapshotGeneration else { return }
        publish()
    }

    /// Updates the smoothed download speed from the daemon's per-connection
    /// received-byte totals. A drop in the total (a reconnect or restart)
    /// starts sampling again rather than producing a negative rate.
    private func noteInboundBytes(_ connections: SyncthingConnectionsDTO, now: Date = Date()) {
        let total = connections.connections.values.reduce(Int64(0)) { $0 + ($1.inBytesTotal ?? 0) }
        defer { if inboundSample == nil || now.timeIntervalSince(inboundSample!.at) >= 0.5 { inboundSample = (total, now) } }
        guard let previous = inboundSample, total >= previous.bytes else {
            inboundSample = nil
            smoothedInboundRate = nil
            return
        }
        let elapsed = now.timeIntervalSince(previous.at)
        guard elapsed >= 0.5 else { return }
        let instant = Double(total - previous.bytes) / elapsed
        let smoothed = smoothedInboundRate.map { 0.5 * $0 + 0.5 * instant } ?? instant
        smoothedInboundRate = smoothed
        if smoothed >= TransferEstimate.minimumRate { recentInboundRate = smoothed }
    }

    private func folderHealth(
        raw: SyncthingFolderConfigurationDTO?,
        status: SyncthingFolderStatusDTO?,
        errors: [SyncthingFolderErrorDTO],
        devices: [PairedDevice],
        record: ManagedSyncFolderRecord
    ) -> SyncFolderHealth {
        guard FileManager.default.fileExists(atPath: record.localURL?.path ?? "") else {
            return .unavailable("The folder is not currently mounted or accessible.")
        }
        if raw?.paused == true { return .paused }
        if let message = SyncDiagnosticRedactor.folderIssueMessage(
            statusError: status?.error,
            fileErrors: errors.map(\.error)
        ) {
            return .needsAttention(message)
        }
        if let state = status?.state?.lowercased(), ["error", "unknown", "stopped"].contains(state) {
            return .needsAttention("The sync engine cannot read this folder.")
        }
        let sharedIDs = Set(record.sharedWithSyncthingDeviceIDs)
        if let paused = devices.first(where: {
            $0.syncthingDeviceID.map(sharedIDs.contains) == true && $0.connectionState == .paused
        }) { return .needsAttention("\(paused.name) paused sync") }
        if let waiting = devices.first(where: {
            $0.syncthingDeviceID.map(sharedIDs.contains) == true && $0.connectionState == .offline
        }) { return .waitingForDevice(waiting.name) }
        if (status?.needBytes ?? 0) > 0 || (status?.needFiles ?? 0) > 0 { return .syncing }
        return .healthy
    }

    /// Why this joined folder cannot sync with its source right now, if so.
    private func sourceWait(
        record: ManagedSyncFolderRecord,
        configuration: SyncConfiguration,
        connections: SyncthingConnectionsDTO
    ) -> SyncFolderSourceWait? {
        #if os(iOS)
        guard let share = configuration.shares.first(where: { $0.folderRecordID == record.id }),
              share.isRecipient else { return nil }
        guard connections.connections[share.sourceSyncthingDeviceID]?.connected == true else {
            // Another member of the share can stand in for the source (DEC-0047).
            let hasOtherPeer = record.sharedWithSyncthingDeviceIDs.contains {
                connections.connections[$0]?.connected == true
            }
            return hasOtherPeer ? nil : .away(sourceName: share.sourceName)
        }
        return notAdmittedFolderIDs.contains(record.syncthingFolderID) ? .notAdmitted(sourceName: share.sourceName) : nil
        #else
        return nil
        #endif
    }

    /// The last conflict count, starting a background recount when one is due
    /// (DEC-0044). Never walks the folder on the refresh path.
    private func cachedConflictCount(for record: ManagedSyncFolderRecord) -> Int {
        if let url = record.localURL, conflictCounts.beginIfDue(record.id) {
            let id = record.id
            Task.detached(priority: .utility) { [weak self] in
                let count = SyncFolderConflictCounts.count(at: url)
                await self?.finishConflictCount(folderID: id, count: count)
            }
        }
        return conflictCounts.count(for: record.id)
    }

    private func finishConflictCount(folderID: UUID, count: Int) {
        guard conflictCounts.finish(folderID, count: count),
              let index = currentSnapshot.folders.firstIndex(where: { $0.id == folderID }) else { return }
        currentSnapshot.folders[index].conflictCount = count
        publish()
    }

    /// The engine's in-progress downloads by Mississipeer folder ID (DEC-0044).
    /// Reads `DownloadProgress` events without waiting. The engine sends one
    /// every few seconds while files download and an empty one when the last
    /// finishes, so the newest event replaces what was known. If nothing has
    /// arrived for a while the cursor starts over, which also recovers from an
    /// engine restart that renumbered its events.
    func folderPeers(folderID: UUID) async -> [FolderPeerStatus] {
        guard currentSnapshot.serviceState == .running,
              let configuration = try? await configurationStore.load(),
              let record = configuration.folders.first(where: { $0.id == folderID && !$0.isControlFolder })
        else { return [] }
        let localID = currentSnapshot.localSyncthingDeviceID
        let peerIDs = Set(record.sharedWithSyncthingDeviceIDs).subtracting(localID.map { [$0] } ?? [])
        guard !peerIDs.isEmpty else { return [] }

        // Names this app gave the device win over the name the engine learned.
        var names: [String: String] = [:]
        for device in (try? await client.devices()) ?? [] { names[device.deviceID] = device.name }
        for device in configuration.provisionalShareDevices { names[device.syncthingDeviceID] = device.name }
        for device in configuration.pairedDevices {
            if let id = device.syncthingDeviceID { names[id] = device.name }
        }

        let raw = (try? await client.connections())?.connections ?? [:]
        var connections: [String: (connected: Bool, paused: Bool, transport: PeerTransport?)] = [:]
        var completions: [String: (completion: Double, needItems: Int, needBytes: Int64, remoteState: String?)] = [:]
        for id in peerIDs {
            guard let connection = raw[id] else { continue }
            connections[id] = (
                connection.connected,
                connection.paused == true,
                connection.connected
                    ? PeerTransport.classify(address: connection.address, type: connection.type, isLocal: connection.isLocal)
                    : nil
            )
            guard connection.connected, connection.paused != true,
                  let completion = try? await client.completion(folderID: record.syncthingFolderID, deviceID: id)
            else { continue }
            completions[id] = (
                completion.completion,
                completion.needItems ?? 0,
                completion.needBytes ?? 0,
                completion.remoteState
            )
        }
        return FolderPeerStatus.list(
            sharedWith: Array(peerIDs),
            localDeviceID: localID,
            names: names,
            connections: connections,
            completions: completions
        )
    }

    func downloadProgress() async -> FolderTransferProgress {
        guard currentSnapshot.serviceState == .running else { return [:] }
        let now = Date()
        if let last = lastDownloadProgressEventAt, now.timeIntervalSince(last) > 20 {
            downloadProgressCursor = 0
            latestDownloadProgress = [:]
            lastDownloadProgressEventAt = nil
        }
        if let events = try? await client.events(
            since: downloadProgressCursor, timeout: 0, types: [DownloadProgressEvents.eventType]
        ), let newest = events.last {
            downloadProgressCursor = newest.id
            if let latest = DownloadProgressEvents.latest(in: events) {
                latestDownloadProgress = latest
                lastDownloadProgressEventAt = now
            }
        }
        let byEngineID = Dictionary(
            currentSnapshot.folders.map { ($0.syncthingFolderID, $0.id) }, uniquingKeysWith: { first, _ in first }
        )
        var result: FolderTransferProgress = [:]
        for (engineID, files) in latestDownloadProgress {
            guard let id = byEngineID[engineID] else { continue }
            result[id] = files
        }
        return result
    }

    /// Moves the indexing fill of folders whose scan reported progress, without
    /// a full status refresh.
    func applyScanProgress(to syncthingFolderIDs: Set<String>) {
        var changed = false
        for index in currentSnapshot.folders.indices {
            let folderID = currentSnapshot.folders[index].syncthingFolderID
            guard syncthingFolderIDs.contains(folderID),
                  case .indexing = currentSnapshot.folders[index].activity,
                  let fraction = activityTracker.scanFraction(for: folderID) else { continue }
            currentSnapshot.folders[index].activity = .indexing(fraction: fraction)
            changed = true
        }
        if changed { publish() }
    }
}

/// Tells a folder on an unplugged drive from one that is missing (DEC-0054).
enum DriveConnection {
    /// The volume a path is on, for paths under /Volumes.
    static func volumePath(of url: URL?) -> String? {
        guard let parts = url?.pathComponents, parts.count > 2, parts[1] == "Volumes" else { return nil }
        return "/Volumes/\(parts[2])"
    }

    static func isDisconnected(_ url: URL?) -> Bool {
        guard let url, let volume = volumePath(of: url), !FileManager.default.fileExists(atPath: url.path) else { return false }
        return !isMountPoint(volume)
    }

    /// An unplugged drive can leave its empty directory behind, so existing is not enough.
    static func isMountPoint(_ path: String) -> Bool {
        var item = stat()
        var parent = stat()
        guard lstat(path, &item) == 0 else { return false }
        // The startup disk is a link to "/".
        if item.st_mode & S_IFMT == S_IFLNK { return true }
        return lstat((path as NSString).deletingLastPathComponent, &parent) == 0 && item.st_dev != parent.st_dev
    }
}

enum SyncStatusReducer {
    static func reduce(folders: [SyncFolder], devices: [PairedDevice]) -> SyncStatus {
        if let issue = folders.first(where: \.needsAttention) {
            return .failed(message: issue.conflictCount > 0 ? "Two versions found" : issue.health.label)
        }
        if let syncing = folders.first(where: { $0.progress < 0.999 && !$0.isPaused && !$0.isDriveDisconnected }) {
            return .syncing(progress: syncing.progress)
        }
        if let offline = devices.first(where: { $0.connectionState == .offline }) {
            return .waitingForDevice(name: offline.name)
        }
        return .ready
    }
}

extension PeerTransport {
    /// Classifies a live connection from Syncthing's remote address, type and LAN
    /// flag (DEC-0037). Lives here, not beside the model, because the agent CLI
    /// compiles the model without the cable code.
    static func classify(address: String?, type: String?, isLocal: Bool?) -> PeerTransport {
        if CablePlanner.cableTransportLabel(address: address) != nil { return .cable }
        if type?.lowercased().hasPrefix("relay") == true { return .internet }
        return isLocal == true ? .localNetwork : .internet
    }
}
