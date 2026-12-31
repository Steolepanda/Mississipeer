import Foundation
import PeerSyncKit

actor SyncthingCoordinator: SyncEngineProtocol, SyncthingControlling, DeviceManaging, ApplicationSceneLifecycleManaging {
    let configurationStore: SyncConfigurationStore
    let identityStore: DeviceIdentityStore
    let serviceManager: any BackgroundSyncServiceManaging
    let client: SyncthingRESTClient
    let indexer: any MediaLibraryIndexing
    let manifestRepository: SignedManifestRepository
    private let rescansLibrariesAfterSync: Bool

    var currentSnapshot = SyncSnapshot.disabled
    private var continuations: [UUID: AsyncStream<SyncSnapshot>.Continuation] = [:]
    /// Event cursor, engine-restart detection, retry delay and the polling task.
    private let eventSource: EngineEventSource
    /// iPhone and iPad own their daemon, so they also run share enrollment,
    /// for exactly as long as the event source runs (DEC-0029).
    private var enrollmentTask: Task<Void, Never>?
    let enrollmentSession: URLSession
    var announcedDeviceNames: [String: String] = [:]
    var notAdmittedFolderIDs = Set<String>()
    private var bootstrapTask: Task<Void, Never>?
    private var didBootstrap = false
    private var sceneActivationGeneration: UInt64 = 0
    var snapshotGeneration: UInt64 = 0
    #if DEBUG
    private var debugPublishedServiceStates: [BackgroundServiceState] = []
    #endif
    /// Indexing, file-list and download progress for folder rows (DEC-0038).
    var activityTracker = SyncFolderActivityTracker()
    var lastObservedServiceState: BackgroundServiceState?
    var isResumingPendingShareOperations = false
    /// Download-speed sampling for time estimates: the last total of received
    /// bytes across connections, and the smoothed and last active rates.
    var inboundSample: (bytes: Int64, at: Date)?
    var smoothedInboundRate: Double?
    var recentInboundRate: Double?
    /// Folders with a removal of local copies in progress (DEC-0032). Refresh
    /// leaves their patterns and pending removals alone until it ends.
    var onlineOnlyOperationsInFlight = Set<UUID>()

    /// One color announcement change at a time (DEC-0043).
    var isAnnouncingColors = false
    var needsColorAnnouncement = false
    /// One change of the full-copy announcements at a time (DEC-0060).
    var isAnnouncingCopies = false
    var needsCopyAnnouncement = false
    var isCheckingFullCopy = false
    let finderTagMirror: FinderTagMirrorQueue
    /// While folders are being added together, a refresh leaves media alone.
    var folderBatchesInProgress = 0
    var indexerStart: Task<Void, Never>?
    #if os(macOS)
    /// Saves new commits of project folders while the app runs (DEC-0049).
    var gitHistoryTask: Task<Void, Never>?
    #endif

    /// Conflict counts, recounted in the background (DEC-0044).
    var conflictCounts = SyncFolderConflictCounts()
    /// The engine's in-progress downloads (DEC-0044): the cursor of the
    /// `DownloadProgress` subscription, the newest files, and when an event last came.
    var downloadProgressCursor = 0
    var latestDownloadProgress: [String: [String: FileTransferProgress]] = [:]
    var lastDownloadProgressEventAt: Date?
    private let appBuildRecord: AppBuildRecord
    /// How many days to keep old versions, 0 for not at all; nil where the app
    /// leaves the engine's setting alone (DEC-0056).
    let oldVersionsDays: (@Sendable () -> Int)?
    var appliedOldVersionsDays: Int?
    /// Files that changed lately, and the engine events they come from (DEC-0057).
    var changeLog: SyncChangeLog?
    private let changeSource: EngineEventSource
    private var changeLogSave: Task<Void, Never>?

    init(
        configurationStore: SyncConfigurationStore,
        identityStore: DeviceIdentityStore,
        serviceManager: any BackgroundSyncServiceManaging,
        indexer: any MediaLibraryIndexing,
        manifestRepository: SignedManifestRepository = SignedManifestRepository(),
        session: URLSession = .shared,
        rescansLibrariesAfterSync: Bool = SyncthingLibraryRescanTrigger.isPlatformDefault,
        appBuildRecord: AppBuildRecord = AppBuildRecord(),
        oldVersionsDays: (@Sendable () -> Int)? = nil,
        changeLog: SyncChangeLog? = nil
    ) {
        self.oldVersionsDays = oldVersionsDays
        self.changeLog = changeLog
        self.appBuildRecord = appBuildRecord
        self.rescansLibrariesAfterSync = rescansLibrariesAfterSync
        self.configurationStore = configurationStore
        self.identityStore = identityStore
        self.serviceManager = serviceManager
        self.indexer = indexer
        self.manifestRepository = manifestRepository
        self.enrollmentSession = session
        let client = SyncthingRESTClient(session: session) {
            try await serviceManager.runtime()
        }
        self.client = client
        self.eventSource = EngineEventSource(client: client)
        self.changeSource = EngineEventSource(poll: { since in
            try await client.events(since: since, timeout: 60, types: SyncChange.eventTypes)
        })
        self.finderTagMirror = FinderTagMirrorQueue(client: client)
    }

    deinit {
        eventSource.cancel()
        changeSource.cancel()
        enrollmentTask?.cancel()
        indexerStart?.cancel()
        #if os(macOS)
        gitHistoryTask?.cancel()
        #endif
    }

    func status() async -> SyncStatus {
        await ensureStarted()
        return currentSnapshot.overallStatus
    }

    func snapshot() async -> SyncSnapshot {
        await ensureStarted()
        return currentSnapshot
    }

    func updates() async -> AsyncStream<SyncSnapshot> {
        let id = UUID()
        let stream = AsyncStream<SyncSnapshot> { continuation in
            continuations[id] = continuation
            continuation.yield(currentSnapshot)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
        if !didBootstrap {
            Task { [weak self] in await self?.ensureStarted() }
        }
        return stream
    }

    func synchronize() async throws {
        let configuration = try await configurationStore.load()
        for folder in configuration.folders where !folder.isControlFolder {
            try await client.scan(folderID: folder.syncthingFolderID)
            if let libraryID = folder.libraryID { await indexer.rescan(libraryID: libraryID) }
        }
        await refresh()
    }

    func setBackgroundSyncEnabled(_ enabled: Bool, homeHub: Bool) async throws {
        snapshotGeneration &+= 1
        if enabled { try await ensureControlFolder() }
        _ = try await configurationStore.update { latest in
            latest.preferences.backgroundSyncEnabled = enabled
            latest.preferences.isHomeHub = enabled && homeHub
            latest.preferences.onboardingCompleted = true
        }
        // On Mac, turning background sync off only stops sync after the app
        // quits (DEC-0023). The daemon is not shut down here: an app-session
        // helper takes over from the login item while the app stays open.
        if await serviceManager.isForegroundOnlyRuntime(), !enabled {
            await stopEventSourceAndWait()
        }
        do {
            try await serviceManager.setEnabled(enabled)
        } catch {
            await refresh()
            throw error
        }
        await refresh()
        await ensureStarted()
        await startEventSourceIfNeeded(expectedGeneration: eventSource.generation)
        await resumePendingShareOperations()
    }

    func setApplicationActive(_ active: Bool) async {
        sceneActivationGeneration &+= 1
        snapshotGeneration &+= 1
        let generation = sceneActivationGeneration
        guard await serviceManager.isForegroundOnlyRuntime(),
              generation == sceneActivationGeneration else { return }

        if active {
            if let configuration = try? await configurationStore.load() {
                guard generation == sceneActivationGeneration else { return }
                await serviceManager.restoreEnabledPreference(configuration.preferences.backgroundSyncEnabled)
            }
            guard generation == sceneActivationGeneration else { return }
            await serviceManager.setApplicationActive(true)
            guard generation == sceneActivationGeneration else { return }
            await ensureStarted()
            guard generation == sceneActivationGeneration else { return }
            await refresh()
            guard generation == sceneActivationGeneration else { return }
            await startEventSourceIfNeeded(expectedGeneration: eventSource.generation)
        } else {
            await stopEventSourceAndWait()
            guard generation == sceneActivationGeneration else { return }
            await serviceManager.setApplicationActive(false)
            guard generation == sceneActivationGeneration else { return }
            await refresh()
        }
    }

    func openBackgroundSyncSettings() async {
        await serviceManager.openApprovalSettings()
    }

    private func ensureStarted() async {
        guard !didBootstrap else { return }
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        let generation = eventSource.generation
        let task = Task { [weak self] in
            guard let self else { return }
            await self.bootstrap(generation: generation)
        }
        bootstrapTask = task
        await task.value
    }

    private func bootstrap(generation: UInt64) async {
        #if os(iOS)
        await recoverInterruptedPrivacyMoves()
        if let configuration = try? await configurationStore.load() {
            ManagedFolderRoot.applyBackupPolicy(configuration)
        }
        #endif
        if await serviceManager.ensureAppSessionRuntime() {
            // Sync runs while the app is open without the login item, so the
            // control folder can no longer wait for background sync to be
            // enabled.
            try? await ensureControlFolder()
        }
        #if os(macOS)
        await restartBackgroundHelperAfterAppUpdate()
        #endif
        await refresh()
        didBootstrap = true
        await startEventSourceIfNeeded(expectedGeneration: generation)
        #if os(macOS)
        startSavingGitHistory()
        #endif
        bootstrapTask = nil
    }

    #if os(macOS)
    /// The helper that syncs after the app quits keeps running from the replaced app after an
    /// update. Registering it again starts the new one (DEC-0050).
    private func restartBackgroundHelperAfterAppUpdate() async {
        guard appBuildRecord.buildChanged else {
            appBuildRecord.save()
            return
        }
        if let configuration = try? await configurationStore.load(),
           configuration.preferences.backgroundSyncEnabled,
           await !serviceManager.backgroundRegistrationRequiresApproval() {
            do {
                try await serviceManager.setEnabled(false)
                try await serviceManager.setEnabled(true)
            } catch {
                // Not saved, so the next launch tries again. This app's own helper syncs meanwhile.
                return
            }
        }
        appBuildRecord.save()
    }
    #endif

    private func startEventSourceIfNeeded(expectedGeneration: UInt64) async {
        guard !eventSource.isStarted, expectedGeneration == eventSource.generation else { return }
        // An app-session helper that is still starting the daemon is observed
        // too: the loop's failure backoff refreshes until the daemon answers,
        // so the snapshot reaches .running without any other trigger.
        var canObserve = await serviceManager.state() == .running
        if !canObserve { canObserve = await serviceManager.ensureAppSessionRuntime() }
        guard canObserve,
              eventSource.start(expectedGeneration: expectedGeneration, handler: { [weak self] update, isCurrent in
                  await self?.handle(update, isCurrent: isCurrent)
              }) else { return }
        if changeLog != nil {
            changeSource.start(expectedGeneration: changeSource.generation) { [weak self] update, isCurrent in
                guard isCurrent(), case let .events(events, _) = update else { return }
                await self?.noteChanges(in: events)
            }
        }
        #if os(iOS)
        // Checked after the await: a stop may have run during it, and it would
        // not have seen this task.
        if await serviceManager.isForegroundOnlyRuntime(),
           enrollmentTask == nil,
           eventSource.isStarted,
           expectedGeneration == eventSource.generation {
            enrollmentTask = Task { [weak self] in await self?.enrollmentLoop() }
        }
        #endif
    }

    private func stopEventSourceAndWait() async {
        eventSource.invalidate()
        if let task = enrollmentTask {
            enrollmentTask = nil
            task.cancel()
            await task.value
        }
        await changeSource.stopAndWait()
        await eventSource.cancel()?.value
    }

    /// Saves a little later, so a large download does not write the file each time.
    func scheduleChangeLogSave() {
        guard changeLogSave == nil else { return }
        changeLogSave = Task { [weak self] in
            try? await Task.sleep(for: SyncChangeLog.saveDelay)
            await self?.saveChangeLog()
        }
    }

    private func saveChangeLog() {
        changeLogSave = nil
        changeLog?.save()
    }

    func noteDaemonInstance(_ status: SyncthingSystemStatusDTO) {
        eventSource.noteDaemon(status)
        changeSource.noteDaemon(status)
    }

    #if DEBUG
    func eventLoopStartCountForTesting() -> Int { eventSource.startCount }

    func eventSourceGenerationForTesting() -> UInt64 { eventSource.generation }

    func eventCursorForTesting() -> Int { eventSource.lastEventID }

    func publishedServiceStatesForTesting() -> [BackgroundServiceState] {
        debugPublishedServiceStates
    }
    #endif

    /// Each suspension can overlap a stop, so `isCurrent` is checked after every one.
    private func handle(_ update: EngineEventSource.Update, isCurrent: @Sendable () -> Bool) async {
        guard isCurrent() else { return }
        guard case let .events(events, hadGap) = update else {
            await refresh()
            return
        }
        #if os(iOS)
        noteAnnouncedDeviceNames(in: events)
        await mirrorFinderTags(after: events)
        #endif
        let scanned = activityTracker.note(events)
        if hadGap { await refresh() }
        guard isCurrent() else { return }
        // Scan progress and index batches arrive often during a large
        // join or scan; on their own they update rows in place instead
        // of re-reading every folder's status.
        if events.contains(where: { !SyncFolderActivityTracker.activityEventTypes.contains($0.type) }) {
            await refresh()
        } else if !scanned.isEmpty {
            applyScanProgress(to: scanned)
        }
        guard isCurrent() else { return }
        if rescansLibrariesAfterSync {
            await rescanLibraries(
                forSyncthingFolderIDs: SyncthingLibraryRescanTrigger.folderIDsFinishingSync(in: events)
            )
        }
    }

    private func rescanLibraries(forSyncthingFolderIDs folderIDs: Set<String>) async {
        guard !folderIDs.isEmpty, let configuration = try? await configurationStore.load() else { return }
        for folder in configuration.folders where !folder.isControlFolder && folderIDs.contains(folder.syncthingFolderID) {
            if let libraryID = folder.libraryID { await indexer.rescan(libraryID: libraryID) }
        }
    }

    func publish() {
        #if DEBUG
        debugPublishedServiceStates.append(currentSnapshot.serviceState)
        #endif
        for continuation in continuations.values { continuation.yield(currentSnapshot) }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}

/// iOS has no FSEvents, and the embedded engine is the only writer into its
/// managed folders, so a folder that finishes pulling is the signal to rescan
/// its library. macOS keeps its FSEvents monitor and does not use this path.
enum SyncthingLibraryRescanTrigger {
    static var isPlatformDefault: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    static func folderIDsFinishingSync(in events: [SyncthingEventDTO]) -> Set<String> {
        Set(events.compactMap { event -> String? in
            guard event.type == "StateChanged",
                  case let .object(data)? = event.data,
                  case let .string(folder)? = data["folder"],
                  case let .string(from)? = data["from"],
                  case let .string(to)? = data["to"],
                  from == "syncing", to == "idle" else { return nil }
            return folder
        })
    }
}
