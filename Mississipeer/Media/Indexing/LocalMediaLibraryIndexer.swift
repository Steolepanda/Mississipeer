import Foundation

actor LocalMediaLibraryIndexer: MediaLibraryIndexing {
    private let database: any AppDatabase
    private let scanner: AVFoundationMediaScanner
    private let access: SecurityScopedLibraryAccess
    private let monitor: any LibraryFileMonitoring
    private let previews: MediaPreviewCache?
    private let configurationStore: SyncConfigurationStore?

    private var state = MediaLibraryState.empty
    /// Every library in the database, sorted by name, also those no folder uses.
    /// The indexer is the only writer, so it reads them once (DEC-0053).
    private var savedLibraries: [Library] = []
    /// Libraries whose rows are in `state.mediaItems`.
    private var loadedLibraryIDs: Set<UUID> = []
    private var libraryLoad: Task<[Library], Error>?
    private var didLoadLibraries = false
    private var continuations: [UUID: AsyncStream<MediaLibraryState>.Continuation] = [:]
    private var monitoredRoots: [UUID: URL] = [:]
    private var scanningLibraryIDs: Set<UUID> = []
    private var pendingLibraryIDs: Set<UUID> = []
    /// Paths made online only during this run, per library (DEC-0032). A scan
    /// treats an item under one of them as not on this device before it looks,
    /// so a scan racing the removal cannot drop the row. Rows already saved as
    /// not on this device are kept by the scanner on later runs.
    private var onlineOnlyPaths: [UUID: Set<String>] = [:]
    private var startTask: Task<Void, Never>?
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
        await refreshState(publish: false)
        return state
    }

    func loadedLibraries() async -> [Library] { state.libraries }

    func updates() async -> AsyncStream<MediaLibraryState> {
        let id = UUID()
        // Each state replaces the one before, so a slow reader skips to the latest.
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    func hasStarted() async -> Bool { didStart }

    func start() async {
        if startTask == nil { startTask = Task { await self.performStart() } }
        await startTask?.value
    }

    private func performStart() async {
        monitor.setChangeHandler { [weak self] libraryIDs in
            Task { await self?.filesystemDidChange(libraryIDs) }
        }
        await repairDuplicateLibraries()
        await refreshState(publish: false)

        for library in state.libraries where library.source == .localFolder {
            do {
                let resolved = try await access.register(library)
                if resolved != library { try await save(resolved) }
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
        didStart = true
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
              (try? await loadLibrariesIfNeeded()) != nil else { return }
        let local = savedLibraries.filter { $0.source == .localFolder && $0.rootURL != nil }
        let groups = Dictionary(grouping: local) { SyncPathValidator.canonical($0.rootURL!) }
        let boundIDs = Set(configuration.folders.compactMap(\.libraryID))

        for group in groups.values where group.count > 1 {
            guard let keeper = group.first(where: { boundIDs.contains($0.id) }) ?? group.first,
                  let kept = try? await database.loadMediaItems(libraryID: keeper.id) else { continue }
            let keeperItems = Dictionary(
                kept.map { ($0.relativePath, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for duplicate in group where duplicate.id != keeper.id {
                do {
                    try await moveUserData(
                        from: database.loadMediaItems(libraryID: duplicate.id),
                        to: keeperItems
                    )
                    try await database.removeLibrary(id: duplicate.id)
                    savedLibraries.removeAll { $0.id == duplicate.id }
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
    /// The files of a batch are scanned after it is added, without making the
    /// caller wait (DEC-0048).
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
        try? await loadLibrariesIfNeeded()
        let existing = Dictionary(savedLibraries.compactMap { library -> (URL, Library)? in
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
                if existing[root] != resolved { try await save(resolved) }
                if monitoredRoots[library.id] == nil {
                    monitoredRoots[library.id] = try await access.acquire(libraryID: library.id)
                }
                added.append(library.id)
            } catch {
                failure = "A library folder could not be opened."
            }
        }
        if !added.isEmpty { monitor.update(roots: monitoredRoots) }
        await refreshState(publish: false)
        if let failure { state.databaseError = failure }
        publish()
        guard !added.isEmpty else { return }
        let scans = added
        Task(priority: .utility) { await self.scanAdded(scans) }
    }

    private func scanAdded(_ libraryIDs: [UUID]) async {
        for id in libraryIDs { await rescan(libraryID: id) }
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
            try? await loadLibrariesIfNeeded()
            let historicalLibraries = savedLibraries
            if let existing = historicalLibraries.first(where: {
                $0.source == .localFolder && $0.rootURL?.standardizedFileURL.resolvingSymlinksInPath() == standardized.resolvingSymlinksInPath()
            }) {
                do {
                    let resolved = try await access.register(existing)
                    if resolved != existing { try await save(resolved) }
                    if monitoredRoots[existing.id] == nil {
                        monitoredRoots[existing.id] = try await access.acquire(libraryID: existing.id)
                        monitor.update(roots: monitoredRoots)
                    }
                    await refreshState(publish: true)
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
                try await save(resolved)
                monitoredRoots[library.id] = try await access.acquire(libraryID: library.id)
                monitor.update(roots: monitoredRoots)
                await refreshState(publish: false)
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

            try? await loadLibrariesIfNeeded()
            let historicalLibraries = savedLibraries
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
                    try await save(resolved)
                }
                if monitoredRoots[resolved.id] == nil {
                    monitoredRoots[resolved.id] = try await access.acquire(libraryID: resolved.id)
                    monitor.update(roots: monitoredRoots)
                }
                await refreshState(publish: false)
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

    func rescan(libraryID: UUID) async { await rescan(libraryID: libraryID, announcesStart: true) }

    /// Scans the files of one library and saves the rows that changed (DEC-0053).
    /// Without `announcesStart` the caller published the scanning status.
    private func rescan(libraryID: UUID, announcesStart: Bool) async {
        guard let library = state.libraries.first(where: { $0.id == libraryID }),
              library.source == .localFolder else { return }
        if scanningLibraryIDs.contains(libraryID) {
            pendingLibraryIDs.insert(libraryID)
            return
        }

        scanningLibraryIDs.insert(libraryID)
        state.statusByLibraryID[libraryID] = .scanning
        if announcesStart { publish() }
        do {
            let rootURL = try await access.acquire(libraryID: libraryID)
            let marked = onlineOnlyPaths[libraryID] ?? []
            let saved = state.mediaItems.filter { $0.libraryID == libraryID }
            let existing = marked.isEmpty ? saved : saved.map { item in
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
                try await saveScan(result.mediaItems, of: updatedLibrary, replacing: saved)
                state.statusByLibraryID[libraryID] = .idle
            } catch {
                state.statusByLibraryID[libraryID] = .failed(error.localizedDescription)
            }
            await access.release(libraryID: libraryID)
        } catch {
            state.statusByLibraryID[libraryID] = .unavailable(error.localizedDescription)
        }

        scanningLibraryIDs.remove(libraryID)
        publish()
        if pendingLibraryIDs.remove(libraryID) != nil {
            await rescan(libraryID: libraryID)
        }
    }

    private func saveScan(_ items: [MediaItem], of library: Library, replacing saved: [MediaItem]) async throws {
        // Removed from the app while its files were read.
        guard savedLibraries.contains(where: { $0.id == library.id }) else { return }
        let savedByID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = items.filter { savedByID[$0.id] != $0 }
        let removed = Set(savedByID.keys).subtracting(items.map(\.id))
        do {
            try await database.updateMediaIndex(for: library, changed: changed, removed: removed)
        } catch {
            // Memory and database may differ, so the rows are read again.
            unloadItems { $0 == library.id }
            await refreshState(publish: false)
            throw error
        }
        remember(library)
        if let index = state.libraries.firstIndex(where: { $0.id == library.id }) { state.libraries[index] = library }
        if loadedLibraryIDs.contains(library.id), !changed.isEmpty || !removed.isEmpty {
            replaceItems(removing: removed, with: changed)
            await previews?.updateCatalogue(libraries: state.libraries, items: state.mediaItems)
        }
        // A file played while it was scanned has a newer position than its row here.
        applyPlayback(from: try await database.loadPlayedItems())
    }

    func rescanAll() async {
        let IDs = state.libraries.filter { $0.source == .localFolder }.map(\.id)
        for id in IDs { state.statusByLibraryID[id] = .scanning }
        publish()
        await withTaskGroup(of: Void.self) { group in
            for id in IDs { group.addTask { await self.rescan(libraryID: id, announcesStart: false) } }
        }
    }

    /// The folder was moved by rename, so every relative path is unchanged:
    /// rows keep their IDs, playback positions and playlist entries, and the
    /// rescan only rewrites each item's absolute location (DEC-0033).
    func relocateLibrary(id: UUID, to rootURL: URL) async {
        guard (try? await loadLibrariesIfNeeded()) != nil,
              var library = savedLibraries.first(where: { $0.id == id }),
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
            try await save(resolved)
            monitoredRoots[id] = try await access.acquire(libraryID: id)
            monitor.update(roots: monitoredRoots)
            state.statusByLibraryID[id] = .idle
        } catch {
            state.statusByLibraryID[id] = .unavailable(error.localizedDescription)
        }
        await refreshState(publish: true)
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
            savedLibraries.removeAll { $0.id == id }
            state.statusByLibraryID.removeValue(forKey: id)
            await refreshState(publish: true)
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

    private func loadLibrariesIfNeeded() async throws {
        guard !didLoadLibraries else { return }
        let load = libraryLoad ?? Task { [database] in try await database.loadLibraries() }
        libraryLoad = load
        do {
            let libraries = try await load.value
            guard !didLoadLibraries else { return }
            savedLibraries = libraries
            didLoadLibraries = true
        } catch {
            libraryLoad = nil
            throw error
        }
    }

    private func save(_ library: Library) async throws {
        try await database.upsertLibrary(library)
        remember(library)
    }

    private func remember(_ library: Library) {
        savedLibraries.removeAll { $0.id == library.id }
        let index = savedLibraries.firstIndex {
            library.name.localizedStandardCompare($0.name) == .orderedAscending
        }
        savedLibraries.insert(library, at: index ?? savedLibraries.endIndex)
    }

    /// Matches the state to the registered folders and the saved positions. Rows
    /// are read from the database only for a library that was not loaded yet.
    private func refreshState(publish shouldPublish: Bool) async {
        do {
            try await loadLibrariesIfNeeded()
            var allowedIDs = Set(savedLibraries.map(\.id))
            if let configurationStore {
                let folders = try await configurationStore.load().folders.filter { !$0.isControlFolder }
                let boundIDs = Set(folders.compactMap(\.libraryID))
                let roots = Set(folders.compactMap { $0.localURL.map(Self.resolved) })
                allowedIDs = Set(savedLibraries.filter { library in
                    boundIDs.contains(library.id) || library.rootURL.map { roots.contains(Self.resolved($0)) } == true
                }.map(\.id))
            }

            var loaded: [(UUID, [MediaItem])] = []
            for id in allowedIDs where !loadedLibraryIDs.contains(id) {
                loaded.append((id, try await database.loadMediaItems(libraryID: id)))
            }
            let played = try await database.loadPlayedItems()

            let didDrop = unloadItems { !allowedIDs.contains($0) }
            // Another refresh may have loaded the same library meanwhile.
            let missing = loaded.filter { !loadedLibraryIDs.contains($0.0) }
            loadedLibraryIDs.formUnion(missing.map(\.0))
            replaceItems(removing: [], with: missing.flatMap(\.1))
            applyPlayback(from: played)
            state.libraries = savedLibraries.filter { allowedIDs.contains($0.id) }
            state.statusByLibraryID = state.statusByLibraryID.filter { allowedIDs.contains($0.key) }
            for id in allowedIDs where state.statusByLibraryID[id] == nil { state.statusByLibraryID[id] = .idle }
            state.databaseError = nil

            let disconnected = monitoredRoots.keys.filter { !allowedIDs.contains($0) }
            for id in disconnected { monitoredRoots.removeValue(forKey: id) }
            if !disconnected.isEmpty { monitor.update(roots: monitoredRoots) }
            for id in disconnected { await access.release(libraryID: id) }
            if didDrop || !missing.isEmpty {
                await previews?.updateCatalogue(libraries: state.libraries, items: state.mediaItems)
            }
        } catch {
            state.databaseError = error.localizedDescription
        }
        if shouldPublish { publish() }
    }

    private static func resolved(_ URL: URL) -> URL { URL.standardizedFileURL.resolvingSymlinksInPath() }

    @discardableResult
    private func unloadItems(where shouldUnload: (UUID) -> Bool) -> Bool {
        let unloaded = loadedLibraryIDs.filter(shouldUnload)
        guard !unloaded.isEmpty else { return false }
        loadedLibraryIDs.subtract(unloaded)
        state.mediaItems.removeAll { $0.libraryID.map(unloaded.contains) == true }
        return true
    }

    /// Keeps the items sorted by title. Comparing titles is slow, so only the
    /// changed items are sorted and then merged into the rest.
    private func replaceItems(removing removed: Set<UUID>, with changed: [MediaItem]) {
        guard !removed.isEmpty || !changed.isEmpty else { return }
        let replaced = removed.union(changed.map(\.id))
        let rest = state.mediaItems.filter { !replaced.contains($0.id) }
        var merged: [MediaItem] = []
        merged.reserveCapacity(rest.count + changed.count)
        var next = 0
        for item in changed.sorted(by: { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) {
            var low = next, high = rest.count
            while low < high {
                let middle = (low + high) / 2
                if item.title.localizedStandardCompare(rest[middle].title) == .orderedAscending { high = middle } else { low = middle + 1 }
            }
            merged.append(contentsOf: rest[next..<low])
            merged.append(item)
            next = low
        }
        merged.append(contentsOf: rest[next...])
        state.mediaItems = merged
    }

    private func applyPlayback(from played: [MediaItem]) {
        guard !played.isEmpty else { return }
        let playedByID = Dictionary(played.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in state.mediaItems.indices {
            guard let item = playedByID[state.mediaItems[index].id] else { continue }
            if state.mediaItems[index].playbackPosition != item.playbackPosition {
                state.mediaItems[index].playbackPosition = item.playbackPosition
            }
            if state.mediaItems[index].lastPlayedAt != item.lastPlayedAt {
                state.mediaItems[index].lastPlayedAt = item.lastPlayedAt
            }
        }
    }

    private func publish() {
        for continuation in continuations.values { continuation.yield(state) }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
