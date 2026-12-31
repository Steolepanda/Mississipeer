import Combine
import Foundation
import PeerSyncKit

enum UnifiedSyncFolderRowSource: String, Hashable, Sendable {
    case synced
    case remote
    case localOnly
}

struct UnifiedSyncFolderRow: Identifiable, Hashable, Sendable {
    var folder: SyncFolder
    var source: UnifiedSyncFolderRowSource
    var library: Library?

    var id: UUID { folder.id }
    var isLocalOnly: Bool { source == .localOnly }
    var isRemoteOnly: Bool { source == .remote }
    /// The direction set on this device. A folder that is not synced here has
    /// none: the mode in its record is another device's.
    var direction: SyncFolderMode? { isLocalOnly || isRemoteOnly || folder.isRemoteOnly ? nil : folder.mode }
}

@MainActor
final class SyncViewModel: ObservableObject {
    @Published private(set) var snapshot = SyncSnapshot.disabled
    @Published private(set) var libraryState = MediaLibraryState.empty
    @Published private(set) var pairingURL: URL?
    @Published private(set) var isWorking = false
    @Published var errorMessage: String?

    private let engine: any SyncEngineProtocol
    private let controller: any SyncthingControlling
    private let indexer: any MediaLibraryIndexing
    private var updatesTask: Task<Void, Never>?
    private var libraryUpdatesTask: Task<Void, Never>?

    init(
        engine: any SyncEngineProtocol,
        controller: any SyncthingControlling,
        indexer: any MediaLibraryIndexing = MockMediaLibraryIndexer()
    ) {
        self.engine = engine
        self.controller = controller
        self.indexer = indexer
    }

    var localFolders: [SyncFolder] { snapshot.folders.filter { !$0.isRemoteOnly } }
    var remoteFolders: [SyncFolder] { snapshot.folders.filter(\.isRemoteOnly) }

    /// One alphabetized row model for synced folders, remote folders, and
    /// indexed local libraries that have not been added to Syncthing.
    var unifiedRows: [UnifiedSyncFolderRow] {
        Self.unifiedRows(snapshot: snapshot, libraryState: libraryState)
    }

    static func unifiedRows(snapshot: SyncSnapshot, libraryState: MediaLibraryState) -> [UnifiedSyncFolderRow] {
        let rows = snapshot.folders.map { folder in
            UnifiedSyncFolderRow(
                folder: folder,
                source: folder.isRemoteOnly ? .remote : .synced,
                // By ID first; comparing paths touches the file system, and this
                // runs on the main thread each time Folders redraws.
                library: libraryState.libraries.first { $0.id == folder.libraryID }
                    ?? libraryState.libraries.first {
                        guard let libraryURL = $0.rootURL, let folderURL = folder.localURL else { return false }
                        return Self.canonical(libraryURL) == Self.canonical(folderURL)
                    }
            )
        }
        return rows.sorted {
            $0.folder.name.localizedStandardCompare($1.folder.name) == .orderedAscending
        }
    }

    /// Resolves a source share created after a queued Add Folder operation.
    /// The URL is session-only state; the published snapshot supplies the
    /// folder record ID used to find the share, so persisted operation details
    /// never enter the view layer.
    static func completedSourceShare(
        snapshot: SyncSnapshot,
        shares: [ManagedShareRecord],
        queuedFolderURL: URL?
    ) -> ManagedShareRecord? {
        guard let queuedFolderURL else { return nil }
        let canonicalURL = canonical(queuedFolderURL)
        guard let folder = snapshot.folders.first(where: {
            !$0.isRemoteOnly && !$0.isLocalOnly && $0.localURL.map(canonical) == canonicalURL
        }) else { return nil }
        return shares.first { $0.folderRecordID == folder.id && !$0.isRecipient }
    }

    static func localOnlyFolder(from library: Library, state: MediaLibraryState) -> SyncFolder {
        let items = state.mediaItems.filter { $0.libraryID == library.id }
        let health: SyncFolderHealth
        switch state.statusByLibraryID[library.id] {
        case .failed(let message): health = .needsAttention(message)
        case .unavailable(let message): health = .unavailable(message)
        case .scanning: health = .syncing
        default: health = .healthy
        }
        return SyncFolder(
            id: library.id,
            syncthingFolderID: "local-only-\(library.id.uuidString.lowercased())",
            libraryID: library.id,
            name: library.name,
            localURL: library.rootURL,
            mode: .sendOnly,
            health: health,
            progress: health == .syncing ? 0 : 1,
            totalBytes: items.reduce(0) { $0 + $1.fileSize },
            totalItems: items.count,
            sharedWithDeviceIDs: library.hostedByDeviceIDs,
            conflictCount: 0,
            isPaused: false,
            isRemoteOnly: false,
            isShareFolder: false,
            lastUpdatedAt: library.lastIndexedAt,
            isLocalOnly: true
        )
    }

    /// Resolved once per location: resolving symbolic links reads the file
    /// system, and during a download every read can wait behind its writes.
    private nonisolated(unsafe) static let canonicalCache = NSCache<NSURL, NSURL>()

    private static func canonical(_ URL: URL) -> URL {
        if let cached = canonicalCache.object(forKey: URL as NSURL) { return cached as URL }
        let resolved = SyncPathValidator.canonical(URL)
        canonicalCache.setObject(resolved as NSURL, forKey: URL as NSURL)
        return resolved
    }

    /// The folders come first: reading and scanning a large media index takes
    /// a while, and Folders must not say "Sync off" until that is done.
    func load() async {
        if updatesTask == nil {
            updatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await engine.updates()
                // The coordinator republishes after every refresh, often with
                // nothing changed; each assignment redraws every view observing
                // this model, so identical snapshots are dropped.
                for await value in stream where !Task.isCancelled && value != snapshot { snapshot = value }
            }
        }
        snapshot = await engine.snapshot()
        await indexer.start()
        libraryState = await indexer.currentState()
        guard libraryUpdatesTask == nil else { return }
        libraryUpdatesTask = Task { [weak self] in
            guard let self else { return }
            let stream = await indexer.updates()
            for await value in stream where !Task.isCancelled { libraryState = value }
        }
    }

    func addFolder(_ URL: URL) async {
        await perform { try await controller.addFolder(at: URL, mode: .sendOnly) }
    }

    /// Adds several folders, making their color group first (DEC-0048).
    func addFolders(_ additions: [FolderAddition], newGroup: SyncFolderGroup?) async {
        if let newGroup {
            await perform { try await controller.setFolderGroups(snapshot.folderGroups + [newGroup]) }
            guard errorMessage == nil else { return }
        }
        isWorking = true
        let failures = await controller.addFolders(additions)
        snapshot = await engine.snapshot()
        isWorking = false
        errorMessage = FolderBatchFailure.summary(failures, of: additions.count)
    }

    func accept(_ acceptances: [FolderAcceptance]) async {
        isWorking = true
        let failures = await controller.acceptFolders(acceptances)
        snapshot = await engine.snapshot()
        isWorking = false
        errorMessage = FolderBatchFailure.summary(failures, of: acceptances.count)
    }

    /// A finished export: the file's bytes, and a copy to send with AirDrop.
    struct ExportedFolders {
        var data: Data
        var count: Int
        var expiresAt: Date
        var skipped: [FolderBatchFailure]
        var temporaryURL: URL?

        /// The copy holds keys, so it goes as soon as the sheet closes.
        func removeTemporaryFile() {
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL.deletingLastPathComponent()) }
        }
    }

    /// Several folders' keys in one file (DEC-0051).
    func export(_ request: FolderExportRequest, permission: SharePermission, password: String) async throws -> ExportedFolders {
        try await turnSyncOnIfNeeded()
        let result = try await controller.exportFolders(request.folders.map(\.id), named: request.name, permission: permission)
        snapshot = await engine.snapshot()
        let name = request.name
        return try await Task.detached(priority: .userInitiated) {
            let data = try result.file.encoded(password: password)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let url = directory.appendingPathComponent(FolderExportFile.fileName(for: name))
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let isWritten = (try? data.write(to: url, options: .atomic)) != nil
            return ExportedFolders(
                data: data, count: result.file.folders.count, expiresAt: result.expiresAt,
                skipped: result.skipped, temporaryURL: isWritten ? url : nil
            )
        }.value
    }

    func importFolders(_ joins: [FolderImportJoin], progress: @escaping @Sendable (Int) -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do { try await turnSyncOnIfNeeded() } catch {
            errorMessage = "Sync could not start. Try again while Mississipeer stays open."
            return
        }
        let failures = await controller.importFolders(joins, progress: progress)
        snapshot = await engine.snapshot()
        errorMessage = FolderBatchFailure.summary(failures, of: joins.count)
    }

    /// On iPhone and iPad sync is off until the first folder. A Mac syncs
    /// whenever the app is open.
    private func turnSyncOnIfNeeded() async throws {
        #if os(iOS)
        if !snapshot.backgroundSyncEnabled { try await controller.setBackgroundSyncEnabled(true, homeHub: false) }
        #endif
    }

    func gitHistory(of folder: SyncFolder) async -> [GitHistoryStatus] { await controller.gitHistory(folderID: folder.id) }

    /// Nil when it worked, otherwise what to tell the owner.
    func saveGitHistory(of folder: SyncFolder) async -> String? {
        do { try await controller.saveGitHistory(folderID: folder.id) } catch {
            return (error as? GitHistoryError)?.errorDescription ?? "The Git history could not be saved."
        }
        return nil
    }

    func restoreGitHistory(_ repository: String, in folder: SyncFolder) async -> String? {
        do { try await controller.restoreGitHistory(folderID: folder.id, repository: repository) } catch {
            return (error as? GitHistoryError)?.errorDescription ?? "The Git history could not be restored."
        }
        return nil
    }

    func accept(_ folder: PendingFolder, at URL: URL, mode: SyncFolderMode = .receiveOnly) async {
        await perform {
            try await controller.acceptFolder(
                folder.syncthingFolderID,
                from: folder.offeredBySyncthingDeviceID,
                at: URL,
                mode: mode
            )
        }
    }

    func setMode(_ mode: SyncFolderMode, for folder: SyncFolder) async {
        await perform { try await controller.setFolderMode(folderID: folder.id, mode: mode) }
    }

    func setPaused(_ paused: Bool, for folder: SyncFolder) async {
        guard !folder.isLocalOnly && !folder.isRemoteOnly else { return }
        await perform { try await controller.setFolderPaused(folderID: folder.id, paused: paused) }
    }

    /// Folders the Pause All / Resume All control acts on. Remote-only and
    /// unregistered rows have nothing to pause on this device.
    static func pausableFolders(in snapshot: SyncSnapshot) -> [SyncFolder] {
        snapshot.folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly }
    }

    static func isEverythingPaused(_ snapshot: SyncSnapshot) -> Bool {
        // A folder only an agent holds is not paused by the owner.
        let folders = pausableFolders(in: snapshot).filter { $0.agentHold == nil }
        return !folders.isEmpty && folders.allSatisfy(\.isPaused)
    }

    /// Pause All is a set of ordinary per-folder pauses, not a separate global
    /// switch, so resuming one folder afterwards syncs only that folder.
    static func foldersToChange(allPaused paused: Bool, in snapshot: SyncSnapshot) -> [SyncFolder] {
        pausableFolders(in: snapshot).filter { folder in
            // Resume All leaves working agents alone; Pause All also covers the
            // folders they hold, which would otherwise sync once they finish.
            if let hold = folder.agentHold { return paused && !hold.isPausedByOwner }
            return folder.isPaused != paused
        }
    }

    /// One line for the Folders status bar.
    static func statusSummary(for snapshot: SyncSnapshot) -> String {
        if snapshot.serviceState != .running { return snapshot.serviceState.label }
        let folders = pausableFolders(in: snapshot)
        guard !folders.isEmpty else { return "No folders yet" }
        let held = folders.filter { $0.agentHold?.isPausedByOwner == false }.count
        let paused = folders.filter(\.isPaused).count - held
        if paused == folders.count { return paused == 1 ? "Folder paused" : "All \(paused) folders paused" }
        let active = folders.filter { !$0.isPaused }
        let syncing = active.filter { $0.health == .syncing }.count
        let attention = active.filter(\.needsAttention).count
        let unplugged = active.filter(\.isDriveDisconnected).count
        let lead: String
        if attention > 0 {
            lead = attention == 1 ? "1 folder needs attention" : "\(attention) folders need attention"
        } else if syncing > 0 {
            lead = syncing == 1 ? "Syncing 1 folder" : "Syncing \(syncing) folders"
        } else {
            // Folders on a drive that is away say nothing about the devices.
            let present = active.filter { !$0.isDriveDisconnected }
            lead = !present.isEmpty && present.allSatisfy(\.isUpToDateWithoutDevices) ? "Up to date · no device online" : "Up to date"
        }
        let notes = (unplugged > 0 ? ["\(unplugged) on drives that are not connected"] : [])
            + (held > 0 ? ["\(held) waiting for an agent"] : []) + (paused > 0 ? ["\(paused) paused"] : [])
        return ([lead] + notes).joined(separator: " · ")
    }

    func setAllPaused(_ paused: Bool) async {
        let targets = Self.foldersToChange(allPaused: paused, in: snapshot)
        guard !targets.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        var failures = 0
        for folder in targets {
            do {
                try await controller.setFolderPaused(folderID: folder.id, paused: paused)
            } catch {
                failures += 1
            }
        }
        snapshot = await engine.snapshot()
        errorMessage = failures == 0 ? nil
            : "\(failures) of \(targets.count) folders could not be \(paused ? "paused" : "resumed"). Check background sync and try again."
    }

    /// Changes in the folders this window may show (DEC-0033).
    func recentChanges() async -> [SyncChange] {
        SyncChange.visible(await controller.recentChanges(), in: snapshot)
    }

    func rescan(_ folder: SyncFolder) async {
        if folder.isLocalOnly {
            if let libraryID = folder.libraryID { await indexer.rescan(libraryID: libraryID) }
            return
        }
        guard !folder.isRemoteOnly else { return }
        await perform { try await controller.rescanFolder(folderID: folder.id) }
    }

    func setProject(_ settings: ProjectFolderSettings?, for folder: SyncFolder) async {
        await perform { try await controller.setProjectSettings(folderID: folder.id, settings: settings) }
    }

    /// Downloads the chosen items of a selective folder, optionally first in
    /// the queue (DEC-0031).
    func download(_ paths: [String], in folder: SyncFolder, prioritize: Bool) async {
        guard !folder.isRemoteOnly, !paths.isEmpty else { return }
        await perform(showsProgress: false) { try await controller.downloadItems(folderID: folder.id, relativePaths: paths, prioritize: prioritize) }
    }

    /// Whether the menu offers selective sync for a folder that downloads everything.
    static func canTurnOnSelectiveSync(_ folder: SyncFolder) -> Bool {
        !folder.isSelective && !folder.isRemoteOnly && !folder.isLocalOnly
    }

    func turnOnSelectiveSync(_ folder: SyncFolder) async {
        guard Self.canTurnOnSelectiveSync(folder) else { return }
        await perform { try await controller.turnOnSelectiveSync(folderID: folder.id) }
    }

    static func turnOnSelectiveMessage(_ folder: SyncFolder) -> String {
        var text = "Nothing is removed now: everything already here stays, and new files keep downloading. You can then use Remove Download to free space on this device. Files stay on your other devices."
        text += " A file can be removed only while another device that keeps this whole folder is connected. That device needs this version of Mississipeer too."
        if folder.mode == .sendOnly {
            text += "\n\nThis folder changes from Send Only to Two-Way, because it must be able to download again. Changes and deletions made on other devices then also apply here."
        }
        return text
    }

    /// Turns selective sync off: the whole folder downloads.
    func downloadEverything(_ folder: SyncFolder) async {
        guard folder.isSelective else { return }
        await perform { try await controller.downloadEverything(folderID: folder.id) }
    }

    /// Removes this device's copy of chosen items; they become online only.
    func makeOnlineOnly(_ paths: [String], in folder: SyncFolder) async {
        guard folder.isSelective, !paths.isEmpty else { return }
        await perform(showsProgress: false) { try await controller.makeOnlineOnly(folderID: folder.id, relativePaths: paths) }
    }

    /// The chosen paths at or under `directory` ("" is the whole folder) whose
    /// downloads Remove All Downloads would remove.
    static func downloadedPaths(in folder: SyncFolder, under directory: String = "") -> [String] {
        guard folder.isSelective, folder.mode != .sendOnly, !folder.isRemoteOnly else { return [] }
        guard !directory.isEmpty else { return folder.selectedPaths }
        if SelectiveIgnorePatterns.isSelected(directory, selected: folder.selectedPaths, onlineOnly: folder.onlineOnlyPaths) {
            return [directory]
        }
        return folder.selectedPaths.filter { $0.hasPrefix(directory + "/") }
    }

    static let removeAllDownloadsMessage = "Downloaded files are removed from this device and stay on your other devices, ready to download again. Files that are open, have changes that have not synced, or that no connected device with the whole folder has are kept. Playback positions are kept."

    /// Removes every download at or under `directory` in one go: the files
    /// become online only, and any that cannot go yet are kept (DEC-0032).
    func removeAllDownloads(in folder: SyncFolder, under directory: String = "") async {
        await makeOnlineOnly(Self.downloadedPaths(in: folder, under: directory), in: folder)
    }

    /// The folder's peers and how each is doing. Empty while sync is stopped.
    func peers(of folder: SyncFolder) async -> [FolderPeerStatus] {
        guard !folder.isRemoteOnly, !folder.isLocalOnly, snapshot.serviceState == .running else { return [] }
        return await controller.folderPeers(folderID: folder.id)
    }

    func remoteEntries(in folder: SyncFolder, directory: String) async -> [RemoteFolderEntry]? {
        guard !folder.isRemoteOnly, snapshot.serviceState == .running else { return nil }
        return try? await controller.remoteEntries(folderID: folder.id, directory: directory)
    }

    func stop(_ folder: SyncFolder) async {
        guard !folder.isLocalOnly else { return }
        await perform { try await controller.stopSyncing(folderID: folder.id) }
    }

    func removeLocalIndex(_ folder: SyncFolder) async {
        guard !folder.isRemoteOnly, let libraryID = folder.libraryID else { return }
        await indexer.removeLibrary(id: libraryID)
        libraryState = await indexer.currentState()
    }

    func pendingSummaries() async -> [PendingShareOperationSummary] {
        await controller.pendingShareOperationSummaries()
    }

    func cancelPendingOperation(id: String) async {
        await perform { try await controller.cancelPendingShareOperation(id: id) }
    }

    func retryPendingOperation(id: String) async {
        await perform { try await controller.retryPendingShareOperation(id: id) }
    }

    func share(_ shared: Bool, folder: SyncFolder, device: PairedDevice) async {
        await perform {
            try await controller.shareFolder(folderID: folder.id, with: device.id, shared: shared)
        }
    }

    func accept(_ device: PendingDevice) async {
        await perform { try await controller.acceptPendingDevice(device) }
    }

    func reject(_ device: PendingDevice) async {
        await perform { try await controller.rejectPendingDevice(device) }
    }

    func reject(_ folder: PendingFolder) async {
        await perform { try await controller.rejectPendingFolder(folder) }
    }

    func preparePairingCode() async {
        await perform {
            let envelope = try await controller.pairingEnvelope()
            pairingURL = try envelope.encodedURL()
        }
    }

    func pair(from text: String) async {
        await perform {
            guard let URL = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw PairingError.invalidPayload
            }
            try await controller.pair(using: PairingEnvelope.decode(from: URL))
        }
    }

    func openApprovalSettings() async { await controller.openBackgroundSyncSettings() }

    /// On iPhone and iPad this is "sync while the app is open"; the stored
    /// preference keeps its Mac name.
    func setSyncEnabled(_ enabled: Bool) async {
        await perform { try await controller.setBackgroundSyncEnabled(enabled, homeHub: false) }
    }

    enum ManagedJoinResult: Equatable {
        case joined
        case queued
        case failed
    }

    enum ManagedCreateResult {
        case created(ManagedShareRecord)
        case queued
        case failed
    }

    /// Creates a folder on this iPhone or iPad under the managed root and shares
    /// it, turning sync on first (DEC-0029). `sourceFolder` is copied in; the
    /// original is never changed. Only the directory made here is ever removed.
    func createManagedShare(named name: String, copying sourceFolder: URL?) async -> ManagedCreateResult {
        isWorking = true
        defer { isWorking = false }
        if !snapshot.backgroundSyncEnabled {
            do {
                try await controller.setBackgroundSyncEnabled(true, homeHub: false)
            } catch {
                errorMessage = "Sync could not start. Try again while Mississipeer stays open."
                return .failed
            }
        }
        let destination: URL
        do {
            destination = try ManagedFolderRoot.makeDestination(named: name, backedUp: true)
        } catch {
            errorMessage = "Mississipeer could not create a folder on this device."
            return .failed
        }
        if let sourceFolder {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ManagedFolderCopier.copyContents(of: sourceFolder, into: destination)
                }.value
            } catch {
                // Only the partial copy made here; the original was only read.
                try? FileManager.default.removeItem(at: destination)
                errorMessage = (error as? SyncConfigurationError)?.errorDescription
                    ?? "Mississipeer could not copy this folder. Check that there is enough free space and that the files are downloaded."
                return .failed
            }
        }
        do {
            let share = try await controller.createOrReuseShare(at: destination)
            snapshot = await engine.snapshot()
            return .created(share)
        } catch is BackgroundSyncServiceError {
            // Queued with this destination; it resumes once the engine runs.
            snapshot = await engine.snapshot()
            return .queued
        } catch {
            snapshot = await engine.snapshot()
            // A directory a folder record already points at is not ours to remove.
            let isRegistered = snapshot.folders.contains {
                $0.localURL.map(SyncPathValidator.canonical) == SyncPathValidator.canonical(destination)
            }
            if !isRegistered { try? FileManager.default.removeItem(at: destination) }
            errorMessage = error.localizedDescription
            return .failed
        }
    }

    /// Joins a validated key into a new directory under the managed root
    /// (DEC-0025), turning sync on first. A key that was already joined
    /// returns its existing folder instead of creating a second copy.
    func joinIntoManagedFolder(_ invite: ShareInvite) async -> ManagedJoinResult {
        isWorking = true
        defer { isWorking = false }
        if await controller.listShares().contains(where: { $0.id == invite.shareID }) { return .joined }
        if !snapshot.backgroundSyncEnabled {
            do {
                try await controller.setBackgroundSyncEnabled(true, homeHub: false)
            } catch {
                errorMessage = "Sync could not start. Try again while Mississipeer stays open."
                return .failed
            }
        }
        let destination: URL
        do {
            destination = try ManagedFolderRoot.makeDestination(named: invite.folderName)
        } catch {
            errorMessage = "Mississipeer could not create a folder for this share on this device."
            return .failed
        }
        do {
            _ = try await controller.joinShare(invite, at: destination)
            snapshot = await engine.snapshot()
            return .joined
        } catch is BackgroundSyncServiceError {
            // The join is queued with this destination and resumes once the
            // engine reports running.
            snapshot = await engine.snapshot()
            return .queued
        } catch {
            // Remove only the empty directory created above, and only when no
            // share record was saved for it.
            let saved = await controller.listShares().contains { $0.id == invite.shareID }
            let isEmpty = (try? FileManager.default.contentsOfDirectory(atPath: destination.path))?.isEmpty == true
            if !saved, isEmpty { try? FileManager.default.removeItem(at: destination) }
            snapshot = await engine.snapshot()
            errorMessage = error.localizedDescription
            return .failed
        }
    }

    /// Private mode (DEC-0033). Making a folder private needs a device passcode
    /// or password to unlock it again, so it is refused without one.
    func setPrivate(_ isPrivate: Bool, for folder: SyncFolder, canAuthenticate: Bool) async {
        if isPrivate && !canAuthenticate {
            errorMessage = PrivateModeError.unavailable.errorDescription
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await controller.setFolderPrivate(folderID: folder.id, isPrivate: isPrivate)
            snapshot = await engine.snapshot()
            errorMessage = nil
        } catch {
            snapshot = await engine.snapshot()
            errorMessage = "The folder could not be moved. It is unchanged and still syncing."
        }
    }

    func setGroup(_ groupID: UUID?, for folder: SyncFolder) async {
        guard !folder.isRemoteOnly, !folder.isLocalOnly, folder.groupID != groupID else { return }
        await perform(showsProgress: false) { try await controller.setFolderGroup(folderID: folder.id, groupID: groupID) }
    }

    func setGroups(_ groups: [SyncFolderGroup]) async {
        guard groups != snapshot.folderGroups else { return }
        await perform(showsProgress: false) { try await controller.setFolderGroups(groups) }
    }

    /// `showsProgress: false` is for per-item actions a person repeats quickly
    /// (swipe to download, swipe to remove): no view shows `isWorking` for
    /// them, and toggling it redrew every observing view twice per swipe.
    private func perform(showsProgress: Bool = true, _ operation: () async throws -> Void) async {
        if showsProgress { isWorking = true }
        defer { if showsProgress { isWorking = false } }
        let message: String?
        do {
            try await operation()
            message = nil
        } catch {
            message = (error as? SelectiveEvictionError)?.errorDescription
                ?? "The operation could not finish. Check background sync and try again."
        }
        let latest = await engine.snapshot()
        if latest != snapshot { snapshot = latest }
        if errorMessage != message { errorMessage = message }
    }

    deinit {
        updatesTask?.cancel()
        libraryUpdatesTask?.cancel()
    }
}
