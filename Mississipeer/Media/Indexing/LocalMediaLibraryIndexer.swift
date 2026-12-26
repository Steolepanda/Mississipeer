import Foundation

actor LocalMediaLibraryIndexer: MediaLibraryIndexing {
    private let database: any AppDatabase
    private let scanner: AVFoundationMediaScanner
    private let access: SecurityScopedLibraryAccess
    private let monitor: any LibraryFileMonitoring
    private let previews: MediaPreviewCache?
    private let configurationStore: SyncConfigurationStore?

    private var state = MediaLibraryState.empty
    private var continuations: [UUID: AsyncStream<MediaLibraryState>.Continuation] = [:]
    private var monitoredRoots: [UUID: URL] = [:]
    private var scanningLibraryIDs: Set<UUID> = []
    private var pendingLibraryIDs: Set<UUID> = []
    /// Paths made online only during this run, per library (DEC-0032). A scan
    /// treats an item under one of them as not on this device before it looks,
    /// so a scan racing the removal cannot drop the row. Rows already saved as
    /// not on this device are kept by the scanner on later runs.
    private var onlineOnlyPaths: [UUID: Set<String>] = [:]
    private var didStart = false
    private var startupScan: Task<Void, Never>?
    private var folderAddsInProgress: [URL: Task<Void, Never>] = [:]

    init(
        database: any AppDatabase,
        scanner: AVFoundationMediaScanner = AVFoundationMediaScanner(),
        access: SecurityScopedLibraryAccess,
        monitor: any LibraryFileMonitoring = PlatformLibraryFileMonitor(),
        previews: MediaPreviewCache? = nil,
        configurationStore: SyncConfigurationStore? = nil
    ) {
        self.database = database
        self.scanner = scanner
        self.access = access
        self.monitor = monitor
        self.previews = previews
        self.configurationStore = configurationStore
    }

    func currentState() async -> MediaLibraryState {
        await reloadFromDatabase(publish: false)
        return state
    }

    func loadedLibraries() async -> [Library] { state.libraries }

    func updates() async -> AsyncStream<MediaLibraryState> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        monitor.setChangeHandler { [weak self] libraryIDs in
            Task { await self?.filesystemDidChange(libraryIDs) }
        }
        await repairDuplicateLibraries()
        await reloadFromDatabase(publish: false)

        for library in state.libraries where library.source == .localFolder {
            do {
                let resolved = try await access.register(library)
                if resolved != library { try await database.upsertLibrary(resolved) }
                let rootURL = try await access.acquire(libraryID: library.id)
                monitoredRoots[library.id] = rootURL
                state.statusByLibraryID[library.id] = .idle
            } catch {
                state.statusByLibraryID[library.id] = .unavailable(error.localizedDescription)
            }
        }
        monitor.update(roots: monitoredRoots)
        publish()
        // The start-up rescan runs on its own. Folders, Media and the sync
        // engine's first refresh all call start(); awaiting every library's scan
        // here let one slow or stuck file (seen on an external drive) keep the
        // whole app on "Sync off" with no folders.
        startupScan = Task { await self.rescanAll() }
    }

    /// Waits for the start-up rescan. For tests and callers that need a settled index.
    func waitForStartupScan() async {
        await startupScan?.value
    }

    /// Removes extra rows left by the add race fixed in `addFolder(at:)`. Only
    /// index rows go: a row whose resume data has nowhere to move yet is kept
    /// until a later launch, and no file is touched.
    private func repairDuplicateLibraries() async {
        guard let configurationStore,
              let configuration = try? await configurationStore.load(),
              let snapshot = try? await database.loadSnapshot() else { return }
        let local = snapshot.libraries.filter { $0.source == .localFolder && $0.rootURL != nil }
        let groups = Dictionary(grouping: local) { SyncPathValidator.canonical($0.rootURL!) }
        let boundIDs = Set(configuration.folders.compactMap(\.libraryID))

        for group in groups.values where group.count > 1 {
            guard let keeper = group.first(where: { boundIDs.contains($0.id) }) ?? group.first else { continue }
            let keeperItems = Dictionary(
                snapshot.mediaItems.filter { $0.libraryID == keeper.id }.map { ($0.relativePath, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for duplicate in group where duplicate.id != keeper.id {
                do {
                    try await moveUserData(
                        from: snapshot.mediaItems.filter { $0.libraryID == duplicate.id },
                        to: keeperItems
                    )
                    try await database.removeLibrary(id: duplicate.id)
                } catch {
                    continue
                }
            }
        }
    }

    private func moveUserData(from items: [MediaItem], to keeperItems: [String: MediaItem]) async throws {
        var playlists = try await database.loadPlaylists()
        var replacements: [UUID: UUID] = [:]
        for item in items {
            let saved = try await database.playbackState(for: item.id)
            let isReferenced = playlists.contains { $0.items.contains { $0.mediaItemID == item.id } }
            guard let target = keeperItems[item.relativePath] else {
                if saved != nil || isReferenced { throw MediaScanError.folderUnavailable }
                continue
            }
            replacements[item.id] = target.id
            if var saved, saved.position > 0 {
                let existing = try await database.playbackState(for: target.id)
                if (existing?.position ?? 0) == 0 {
                    saved.mediaItemID = target.id
                    try await database.savePlaybackState(saved, for: target.id)
                }
            }
        }
        for index in playlists.indices {
            var changed = false
            for itemIndex in playlists[index].items.indices {
                if let target = replacements[playlists[index].items[itemIndex].mediaItemID] {
                    playlists[index].items[itemIndex].mediaItemID = target
                    changed = true
                }
            }
            if changed { try await database.upsertPlaylist(playlists[index]) }
        }
    }

    func addFolders(at URLs: [URL]) async {
        #if os(macOS)
        if URLs.count > 1 {
            await addSeveralFolders(at: URLs)
            return
        }
        #endif
        for URL in URLs { await addFolder(at: URL) }
    }

    #if os(macOS)
    /// Every load reads the whole media index, so a batch loads it once instead
    /// of several times per folder (DEC-0048). The files are scanned afterwards,
    /// without making the caller wait.
    private func addSeveralFolders(at URLs: [URL]) async {
        var roots: [URL] = [], running: [Task<Void, Never>] = []
        for root in URLs.map(SyncPathValidator.canonical) where !roots.contains(root) {
            if let task = folderAddsInProgress[root] { running.append(task) } else { roots.append(root) }
        }
        if !roots.isEmpty {
            let added = roots
            let task = Task { await self.performAddSeveral(at: added) }
            for root in roots { folderAddsInProgress[root] = task }
            await task.value
            for root in roots { folderAddsInProgress[root] = nil }
        }
        for task in running { await task.value }
    }

    private func performAddSeveral(at roots: [URL]) async {
        var registered = Set(roots)
        if let configurationStore {
            let folders = (try? await configurationStore.load())?.folders ?? []
            registered = Set(folders.filter { !$0.isControlFolder }.compactMap { $0.localURL.map(SyncPathValidator.canonical) })
        }
        let historical = (try? await database.loadSnapshot())?.libraries ?? state.libraries
        let existing = Dictionary(historical.compactMap { library -> (URL, Library)? in
            guard library.source == .localFolder, let root = library.rootURL else { return nil }
            return (SyncPathValidator.canonical(root), library)
        }, uniquingKeysWith: { first, _ in first })

        var added: [UUID] = []
        var failure: String?
        for root in roots {
            guard registered.contains(root) else {
                failure = "Register the folder with sync before indexing."
                continue
            }
            do {
                let library: Library
                if let known = existing[root] {
                    library = known
                } else {
                    library = Library(
                        id: UUID(), name: root.lastPathComponent, source: .localFolder, rootURL: root,
                        securityScopedBookmark: try await access.bookmark(for: root),
                        mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil
                    )
                }
                let resolved = try await access.register(library)
                if existing[root] != resolved { try await database.upsertLibrary(resolved) }
                if monitoredRoots[library.id] == nil {
                    monitoredRoots[library.id] = try await access.acquire(libraryID: library.id)
                }
                added.append(library.id)
            } catch {
                failure = "A library folder could not be opened."
            }
        }
        await reloadFromDatabase(publish: false)
        if let failure { state.databaseError = failure }
        publish()
        guard !added.isEmpty else { return }
        let scans = added
        Task(priority: .utility) { await self.scanAdded(scans) }
    }

    private func scanAdded(_ libraryIDs: [UUID]) async {
        for id in libraryIDs { await rescan(libraryID: id, reloads: false) }
        await reloadFromDatabase(publish: true)
    }
    #endif

    /// Adding reads the existing libraries and then awaits before saving. The
    /// join flow and the coordinator's library binding can both arrive in that
    /// gap, so a second add of one root waits for the first, not its own row.
    private func addFolder(at URL: URL) async {
        let key = SyncPathValidator.canonical(URL)
        if let running = folderAddsInProgress[key] {
            await running.value
            return
        }
        let task = Task { await self.performAddFolders(at: [URL]) }
        folderAddsInProgress[key] = task
        await task.value
        folderAddsInProgress[key] = nil
    }

    private func performAddFolders(at URLs: [URL]) async {
        #if os(macOS)
        for URL in URLs {
            let standardized = URL.standardizedFileURL
            if let configurationStore {
                guard let configuration = try? await configurationStore.load(),
                      configuration.folders.contains(where: {
                          !$0.isControlFolder && $0.localURL?.standardizedFileURL.resolvingSymlinksInPath()
                              == standardized.resolvingSymlinksInPath()
                      }) else {
                    state.databaseError = "Register the folder with sync before indexing."
                    publish()
                    continue
                }
            }
            let historicalLibraries = (try? await database.loadSnapshot())?.libraries ?? state.libraries
            if let existing = historicalLibraries.first(where: {
                $0.source == .localFolder && $0.rootURL?.standardizedFileURL.resolvingSymlinksInPath() == standardized.resolvingSymlinksInPath()
            }) {
                do {
                    let resolved = try await access.register(existing)
                    if resolved != existing { try await database.upsertLibrary(resolved) }
                    if monitoredRoots[existing.id] == nil {
                        monitoredRoots[existing.id] = try await access.acquire(libraryID: existing.id)
                        monitor.update(roots: monitoredRoots)
                    }
                    await reloadFromDatabase(publish: true)
                } catch {
                    state.databaseError = "The library folder could not be reopened."
                    publish()
                    continue
                }
                await rescan(libraryID: existing.id)
                continue
            }

            do {
                let bookmark = try await access.bookmark(for: standardized)
                let library = Library(
                    id: UUID(),
                    name: standardized.lastPathComponent,
                    source: .localFolder,
                    rootURL: standardized,
                    securityScopedBookmark: bookmark,
                    mediaItemIDs: [],
                    hostedByDeviceIDs: [],
                    lastIndexedAt: nil
                )
                let resolved = try await access.register(library)
                try await database.upsertLibrary(resolved)
                monitoredRoots[library.id] = try await access.acquire(libraryID: library.id)
                monitor.update(roots: monitoredRoots)
                await reloadFromDatabase(publish: false)
                state.statusByLibraryID[library.id] = .idle
                publish()
                await rescan(libraryID: library.id)
            } catch {
                state.databaseError = error.localizedDescription
                publish()
            }
        }
        #elseif os(iOS)
        await addManagedFolders(at: URLs)
        #else
        _ = URLs
        #endif
    }

    #if os(iOS)
    /// iOS has no folder picker or local-only library flow. A folder can be
    /// indexed only after sync registered it under Mississipeer's app-owned
    /// managed root (DEC-0025).
    private func addManagedFolders(at URLs: [URL]) async {
        guard let configurationStore else { return }

        for URL in URLs {
            let rootURL = SyncPathValidator.canonical(URL)
            guard ManagedFolderRoot.contains(rootURL),
                  let configuration = try? await configurationStore.load(),
                  let record = configuration.folders.first(where: { folder in
                      !folder.isControlFolder && folder.localURL.map(SyncPathValidator.canonical) == rootURL
                  }) else { continue }

            let historicalLibraries = (try? await database.loadSnapshot())?.libraries ?? state.libraries
            let existing = historicalLibraries.first(where: {
                $0.source == .localFolder && $0.rootURL.map(SyncPathValidator.canonical) == rootURL
            })
            let storedLibraryID = record.libraryID.flatMap { candidate in
                historicalLibraries.contains(where: { $0.id == candidate }) ? nil : candidate
            }
            let libraryID = existing?.id ?? storedLibraryID ?? UUID()

            do {
                var library: Library
                if let existing {
                    library = existing
                } else {
                    library = Library(
                        id: libraryID,
                        name: record.name,
                        source: .localFolder,
                        rootURL: rootURL,
                        securityScopedBookmark: try await access.bookmark(for: rootURL),
                        mediaItemIDs: [],
                        hostedByDeviceIDs: [],
                        lastIndexedAt: nil
                    )
                }
                if library.securityScopedBookmark == nil {
                    library.securityScopedBookmark = try await access.bookmark(for: rootURL)
                }

                let resolved = try await access.register(library)
                if existing.map({ resolved != $0 }) ?? true {
                    try await database.upsertLibrary(resolved)
                }
                if monitoredRoots[resolved.id] == nil {
                    monitoredRoots[resolved.id] = try await access.acquire(libraryID: resolved.id)
                    monitor.update(roots: monitoredRoots)
                }
                await reloadFromDatabase(publish: false)
                state.statusByLibraryID[resolved.id] = .idle
                publish()
                await rescan(libraryID: resolved.id)
            } catch {
                state.databaseError = "The synced folder could not be added to Media."
                publish()
            }
        }
    }
    #endif

    func rescan(libraryID: UUID) async { await rescan(libraryID: libraryID, reloads: true) }

    /// Without `reloads` the caller loads the saved items and publishes them.
    private func rescan(libraryID: UUID, reloads: Bool) async {
        guard let library = state.libraries.first(where: { $0.id == libraryID }),
              library.source == .localFolder else { return }
        if scanningLibraryIDs.contains(libraryID) {
            pendingLibraryIDs.insert(libraryID)
            return
        }

        scanningLibraryIDs.insert(libraryID)
        state.statusByLibraryID[libraryID] = .scanning
        if reloads { publish() }
        do {
            let rootURL = try await access.acquire(libraryID: libraryID)
            let marked = onlineOnlyPaths[libraryID] ?? []
            let existing = state.mediaItems.filter { $0.libraryID == libraryID }.map { item in
                var item = item
                if marked.contains(where: { item.relativePath == $0 || item.relativePath.hasPrefix($0 + "/") }) {
                    item.isAvailableLocally = false
                }
                return item
            }
            do {
                let result = try await scanner.scan(library: library, rootURL: rootURL, existing: existing)
                // A folder moved while it was being scanned (DEC-0033) looks
                // empty part-way through; saving that would drop rows and their
                // playback positions, so the result is thrown away.
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    throw MediaScanError.folderUnavailable
                }
                var updatedLibrary = library
                updatedLibrary.rootURL = rootURL
                updatedLibrary.mediaItemIDs = result.mediaItems.map(\.id)
                updatedLibrary.lastIndexedAt = Date()
                try await database.replaceMediaIndex(for: updatedLibrary, with: result.mediaItems)
                if reloads { await reloadFromDatabase(publish: false) }
                state.statusByLibraryID[libraryID] = .idle
            } catch {
                state.statusByLibraryID[libraryID] = .failed(error.localizedDescription)
            }
            await access.release(libraryID: libraryID)
        } catch {
            state.statusByLibraryID[libraryID] = .unavailable(error.localizedDescription)
        }

        scanningLibraryIDs.remove(libraryID)
        if reloads { publish() }
        if pendingLibraryIDs.remove(libraryID) != nil {
            await rescan(libraryID: libraryID)
        }
    }

    func rescanAll() async {
        let IDs = state.libraries.filter { $0.source == .localFolder }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in IDs { group.addTask { await self.rescan(libraryID: id) } }
        }
    }

    /// The folder was moved by rename, so every relative path is unchanged:
    /// rows keep their IDs, playback positions and playlist entries, and the
    /// rescan only rewrites each item's absolute location (DEC-0033).
    func relocateLibrary(id: UUID, to rootURL: URL) async {
        guard let snapshot = try? await database.loadSnapshot(),
              var library = snapshot.libraries.first(where: { $0.id == id }),
              library.source == .localFolder else { return }
        let target = SyncPathValidator.canonical(rootURL)
        monitoredRoots.removeValue(forKey: id)
        monitor.update(roots: monitoredRoots)
        await access.release(libraryID: id)
        await access.unregister(libraryID: id)
        do {
            library.rootURL = target
            library.securityScopedBookmark = try await access.bookmark(for: target)
            let resolved = try await access.register(library)
            try await database.upsertLibrary(resolved)
            monitoredRoots[id] = try await access.acquire(libraryID: id)
            monitor.update(roots: monitoredRoots)
            state.statusByLibraryID[id] = .idle
        } catch {
            state.statusByLibraryID[id] = .unavailable(error.localizedDescription)
        }
        await reloadFromDatabase(publish: true)
        await rescan(libraryID: id)
    }

    func markOnlineOnly(libraryID: UUID, relativePaths: [String]) async {
        guard !relativePaths.isEmpty else { return }
        onlineOnlyPaths[libraryID, default: []].formUnion(relativePaths)
    }

    func removeLibrary(id: UUID) async {
        guard state.libraries.first(where: { $0.id == id })?.source != .demo else { return }
        monitoredRoots.removeValue(forKey: id)
        monitor.update(roots: monitoredRoots)
        await access.release(libraryID: id)
        await access.unregister(libraryID: id)
        do {
            try await database.removeLibrary(id: id)
            state.statusByLibraryID.removeValue(forKey: id)
            await reloadFromDatabase(publish: true)
        } catch {
            state.databaseError = error.localizedDescription
            publish()
        }
    }

    private func filesystemDidChange(_ libraryIDs: Set<UUID>) async {
        await withTaskGroup(of: Void.self) { group in
            for id in libraryIDs { group.addTask { await self.rescan(libraryID: id) } }
        }
    }

    private func reloadFromDatabase(publish shouldPublish: Bool) async {
        do {
            let snapshot = try await database.loadSnapshot()
            var libraries = snapshot.libraries
            if let configurationStore {
                let configuration = try await configurationStore.load()
                libraries = libraries.filter { library in
                    configuration.folders.contains { folder in
                        guard !folder.isControlFolder else { return false }
                        if folder.libraryID == library.id { return true }
                        guard let root = library.rootURL, let local = folder.localURL else { return false }
                        return root.standardizedFileURL.resolvingSymlinksInPath() == local.standardizedFileURL.resolvingSymlinksInPath()
                    }
                }
            }
            let allowedIDs = Set(libraries.map(\.id))
            for id in Array(monitoredRoots.keys) where !allowedIDs.contains(id) {
                monitoredRoots.removeValue(forKey: id)
                await access.release(libraryID: id)
            }
            monitor.update(roots: monitoredRoots)
            state.libraries = libraries
            state.mediaItems = snapshot.mediaItems.filter { $0.libraryID.map(allowedIDs.contains) == true }
            state.statusByLibraryID = state.statusByLibraryID.filter { allowedIDs.contains($0.key) }
            await previews?.updateCatalogue(libraries: state.libraries, items: state.mediaItems)
            state.databaseError = nil
            for library in libraries where state.statusByLibraryID[library.id] == nil {
                state.statusByLibraryID[library.id] = .idle
            }
        } catch {
            state.databaseError = error.localizedDescription
        }
        if shouldPublish { publish() }
    }

    private func publish() {
        for continuation in continuations.values { continuation.yield(state) }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
