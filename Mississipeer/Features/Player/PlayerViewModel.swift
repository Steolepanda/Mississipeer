import Combine
import Foundation

@MainActor
final class PlayerViewModel: ObservableObject {
    @Published var selectedItem: MediaItem?
    @Published var position: Double
    @Published private(set) var mediaItems: [MediaItem] = []
    @Published private(set) var queue = PlaybackQueue()
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var activePlaylistID: UUID?
    @Published private(set) var activePlaylistItemID: UUID?
    @Published private(set) var playlistError: String?
    let service: MediaPlayerService
    private let indexer: any MediaLibraryIndexing
    private let playlistManager: any PlaylistManaging
    private let engine: (any SyncEngineProtocol)?
    private let shuffleOrder: ([UUID]) -> [UUID]
    private var libraryState = MediaLibraryState.empty
    private var snapshot = SyncSnapshot.disabled
    private var cancellables: Set<AnyCancellable> = []
    private var updatesTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var selectionGeneration = UUID()
    private var pendingPlaylistEntryID: UUID?
    private var playlistShuffleTraversal: PlaylistShuffleTraversal?
    private var isSeeking = false
    private var didPrepare = false

    init(
        item: MediaItem? = nil,
        service: MediaPlayerService,
        indexer: any MediaLibraryIndexing,
        playlistManager: any PlaylistManaging = MockPlaylistManager(),
        engine: (any SyncEngineProtocol)? = nil,
        shuffleOrder: @escaping ([UUID]) -> [UUID] = { $0.shuffled() }
    ) {
        selectedItem = item
        position = item?.playbackPosition ?? 0
        self.service = service
        self.indexer = indexer
        self.playlistManager = playlistManager
        self.engine = engine
        self.shuffleOrder = shuffleOrder
        service.$playbackState.sink { [weak self] state in
            guard let self else { return }
            if !isSeeking { position = state.position }
            objectWillChange.send()
        }.store(in: &cancellables)
        service.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        service.onPlaybackEnded = { [weak self] id in
            guard let self, selectedItem?.id == id else { return }
            _ = await next(atEnd: true)
        }
        service.onRemoteNext = { [weak self] in
            guard let self else { return false }
            return await next()
        }
        service.onRemotePrevious = { [weak self] in
            guard let self else { return false }
            return await previous()
        }
    }

    var state: PlaybackState { service.playbackState }
    var isShuffleEnabled: Bool { state.isShuffleEnabled }
    var repeatMode: RepeatMode { state.repeatMode }
    var playbackRate: Float { state.rate }
    var queuedItems: [MediaItem] { queue.order.compactMap { id in mediaItems.first { $0.id == id } } }
    var activePlaylist: Playlist? { playlists.first { $0.id == activePlaylistID } }
    var canNavigateImages: Bool {
        if let playlist = activePlaylist {
            return PlaylistPlaybackSequence(items: playlist.items)
                .imageEntries(availableItems: mediaItemsByID)
                .filter { selectableMediaIDs.contains($0.mediaItemID) }.count > 1
        }
        return mediaItems.filter { $0.playbackKind == .image && isSelectableMedia($0) }.count > 1
    }

    private var mediaItemsByID: [UUID: MediaItem] { Dictionary(uniqueKeysWithValues: mediaItems.map { ($0.id, $0) }) }

    func prepare() async {
        if updatesTask == nil {
            updatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await indexer.updates()
                for await value in stream where !Task.isCancelled {
                    // Most updates during a scan change only a library's status.
                    let changed = value.mediaItems != libraryState.mediaItems
                        || value.libraries.map(\.id) != libraryState.libraries.map(\.id)
                    libraryState = value
                    if changed { await apply() }
                }
            }
        }
        if let engine, syncTask == nil {
            syncTask = Task { [weak self] in
                guard let self else { return }
                let stream = await engine.updates()
                for await value in stream where !Task.isCancelled {
                    let changed = value.mediaRegistrationKey != snapshot.mediaRegistrationKey
                    snapshot = value
                    if changed { await apply() }
                }
            }
            snapshot = await engine.snapshot()
        }
        await indexer.start()
        libraryState = await indexer.currentState()
        await apply()
        _ = await refreshPlaylists()
        didPrepare = true
    }

    /// After the first prepare, the indexer and sync streams keep this model
    /// current, so revisiting the Player does not reload the whole database.
    func prepareIfNeeded() async {
        guard !didPrepare else { return }
        await prepare()
    }

    /// Reloads only when the tapped item has not reached this model's stream
    /// yet, instead of reloading the full snapshot on every selection.
    func prepare(toSelect item: MediaItem) async {
        guard didPrepare, mediaItems.contains(where: { $0.id == item.id }) else {
            await prepare()
            return
        }
    }

    func select(_ item: MediaItem, autoplay: Bool = true, fromBeginning: Bool = false) async {
        await select(item, autoplay: autoplay, fromBeginning: fromBeginning, playlistID: nil, entryID: nil)
    }

    private func select(
        _ item: MediaItem,
        autoplay: Bool,
        fromBeginning: Bool,
        playlistID: UUID?,
        entryID: UUID?
    ) async {
        guard mediaItems.contains(where: { $0.id == item.id }), item.source != .demo else { return }
        let generation = UUID()
        selectionGeneration = generation
        activePlaylistID = playlistID
        activePlaylistItemID = entryID
        pendingPlaylistEntryID = nil
        if playlistID == nil { playlistShuffleTraversal = nil }
        selectedItem = item
        if item.playbackKind.isTimeBased { queue.select(item.id) }
        await service.load(item)
        guard generation == selectionGeneration else { return }
        if fromBeginning { service.seek(to: 0) }
        if autoplay && item.playbackKind.isTimeBased && service.hasPlayableItem { service.togglePlayback() }
    }

    func playPlaylist(_ id: UUID) async {
        guard let playlist = playlists.first(where: { $0.id == id }) else { return }
        let sequence = PlaylistPlaybackSequence(items: playlist.items)
        let available = selectableMediaIDs
        guard let entry = sequence.firstAvailable(mediaIDs: available) else {
            playlistError = "This playlist has no media available on this device. Its saved entries are still here."
            return
        }
        await selectPlaylistEntry(playlistID: id, entryID: entry.id, autoplay: true, fromBeginning: true)
    }

    func selectPlaylistEntry(playlistID: UUID, entryID: UUID, autoplay: Bool = true, fromBeginning: Bool = false) async {
        await selectPlaylistEntry(playlistID: playlistID, entryID: entryID, autoplay: autoplay,
                                  fromBeginning: fromBeginning, preservingShuffleTraversal: false)
    }

    private func selectPlaylistEntry(
        playlistID: UUID,
        entryID: UUID,
        autoplay: Bool,
        fromBeginning: Bool,
        preservingShuffleTraversal: Bool
    ) async {
        guard let playlist = playlists.first(where: { $0.id == playlistID }),
              let entry = playlist.items.first(where: { $0.id == entryID }) else { return }
        guard let item = mediaItemsByID[entry.mediaItemID], isSelectableMedia(item) else {
            playlistError = "This playlist item is unavailable here. Its saved entry was kept."
            return
        }
        playlistError = nil
        if isShuffleEnabled {
            let availableEntryIDs = availablePlaylistEntryIDs(playlist)
            if !preservingShuffleTraversal || playlistShuffleTraversal?.currentEntryID != entryID {
                playlistShuffleTraversal = PlaylistShuffleTraversal(
                    currentEntryID: entryID,
                    availableEntryIDs: availableEntryIDs,
                    shuffledEntryIDs: shuffleOrder(availableEntryIDs)
                )
            }
        } else {
            playlistShuffleTraversal = nil
        }
        await select(item, autoplay: autoplay, fromBeginning: fromBeginning, playlistID: playlistID, entryID: entryID)
    }

    func isPlaylistEntrySelectable(_ entry: PlaylistItem) -> Bool {
        guard let item = mediaItemsByID[entry.mediaItemID] else { return false }
        return isSelectableMedia(item)
    }

    func mediaItem(for entry: PlaylistItem) -> MediaItem? { mediaItemsByID[entry.mediaItemID] }

    func savePlaylist(
        named name: String,
        items: [PlaylistItem],
        replacing existing: Playlist? = nil,
        draftID: UUID? = nil,
        draftCreatedAt: Date? = nil
    ) async -> Bool {
        let activeIDBeforeSave = activePlaylistID
        let activeEntryBeforeSave = activePlaylistItemID
        let pendingEntryBeforeSave = pendingPlaylistEntryID
        let playlist = Playlist(
            id: existing?.id ?? draftID ?? UUID(),
            name: name,
            items: items,
            createdAt: existing?.createdAt ?? draftCreatedAt ?? Date(),
            updatedAt: existing?.updatedAt ?? Date()
        )
        do {
            try await playlistManager.save(playlist)
            guard await refreshPlaylists() else { return false }
            guard activeIDBeforeSave == playlist.id,
                  let refreshed = playlists.first(where: { $0.id == playlist.id }) else {
                playlistError = nil
                return true
            }
            let availableEntryIDs = availablePlaylistEntryIDs(refreshed)
            let currentEntryWasRemoved = activeEntryBeforeSave.map { currentID in
                !items.contains(where: { $0.id == currentID })
            } ?? false
            let currentEntryIsAvailable = activeEntryBeforeSave.map { availableEntryIDs.contains($0) } ?? false

            if isShuffleEnabled {
                reconcileShuffleTraversal(for: refreshed)
                if currentEntryWasRemoved || (activeEntryBeforeSave != nil && !currentEntryIsAvailable) {
                    activePlaylistItemID = nil
                    pendingPlaylistEntryID = nil
                } else if let activeEntryBeforeSave {
                    activePlaylistItemID = activeEntryBeforeSave
                }
            } else if currentEntryWasRemoved {
                activePlaylistItemID = nil
                playlistShuffleTraversal = nil
                if let next = PlaylistPlaybackSequence(items: refreshed.items)
                    .firstAvailable(mediaIDs: selectableMediaIDs) {
                    pendingPlaylistEntryID = next.id
                } else {
                    pendingPlaylistEntryID = nil
                    clearPlaylistPlaybackContext()
                }
            } else if let pendingEntryBeforeSave,
                      !items.contains(where: { $0.id == pendingEntryBeforeSave }) {
                if let next = PlaylistPlaybackSequence(items: refreshed.items)
                    .firstAvailable(mediaIDs: selectableMediaIDs) {
                    pendingPlaylistEntryID = next.id
                } else {
                    pendingPlaylistEntryID = nil
                    clearPlaylistPlaybackContext()
                }
            }
            playlistError = nil
            return true
        } catch PlaylistManagerError.emptyName {
            playlistError = "Enter a playlist name."
        } catch {
            playlistError = "The playlist could not be saved on this device."
        }
        return false
    }

    func deletePlaylist(_ id: UUID) async {
        do {
            try await playlistManager.delete(id: id)
            if activePlaylistID == id { clearPlaylistPlaybackContext() }
            _ = await refreshPlaylists()
        } catch {
            playlistError = "The playlist could not be removed from this device."
        }
    }

    func next(atEnd: Bool = false) async -> Bool {
        if let playlist = activePlaylist {
            if atEnd, repeatMode == .one, let entryID = activePlaylistItemID,
               let current = playlist.items.first(where: { $0.id == entryID }),
               let item = mediaItemsByID[current.mediaItemID], isSelectableMedia(item),
               item.playbackKind.isTimeBased {
                await select(item, autoplay: true, fromBeginning: true, playlistID: playlist.id, entryID: current.id)
                return true
            }
            if let pendingPlaylistEntryID,
               let entry = playlist.items.first(where: { $0.id == pendingPlaylistEntryID }),
               isPlaylistEntrySelectable(entry), !isShuffleEnabled {
                await selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id, autoplay: true,
                                          fromBeginning: true, preservingShuffleTraversal: false)
                return true
            }

            if isShuffleEnabled {
                let availableEntryIDs = availablePlaylistEntryIDs(playlist)
                reconcileShuffleTraversal(for: playlist)
                guard var traversal = playlistShuffleTraversal,
                      let entryID = traversal.advance(
                        repeatMode: repeatMode,
                        availableEntryIDs: availableEntryIDs,
                        nextCycleOrder: shuffleOrder(availableEntryIDs)
                      ),
                      playlist.items.contains(where: { $0.id == entryID }) else { return false }
                playlistShuffleTraversal = traversal
                await selectPlaylistEntry(playlistID: playlist.id, entryID: entryID, autoplay: true,
                                          fromBeginning: true, preservingShuffleTraversal: true)
                return true
            }

            guard let entryID = activePlaylistItemID else {
                guard let entry = PlaylistPlaybackSequence(items: playlist.items)
                    .firstAvailable(mediaIDs: selectableMediaIDs) else { return false }
                await selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id, autoplay: true,
                                          fromBeginning: true, preservingShuffleTraversal: false)
                return true
            }
            let sequence = PlaylistPlaybackSequence(items: playlist.items)
            if let entry = sequence.adjacent(
                to: entryID,
                direction: .forward,
                wrapping: repeatMode == .all,
                availableMediaIDs: selectableMediaIDs
            ) {
                await selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id, autoplay: true, fromBeginning: true)
                return true
            }
            return false
        }
        guard let id = queue.next(repeatMode: repeatMode, atEnd: atEnd),
              let item = mediaItems.first(where: { $0.id == id }) else { return false }
        await select(item, autoplay: true, fromBeginning: true)
        return true
    }

    func previous() async -> Bool {
        if position > 3 { service.seek(to: 0); return true }
        if let playlist = activePlaylist, isShuffleEnabled {
            let availableEntryIDs = availablePlaylistEntryIDs(playlist)
            reconcileShuffleTraversal(for: playlist)
            guard var traversal = playlistShuffleTraversal,
                  let entryID = traversal.previous(availableEntryIDs: availableEntryIDs),
                  playlist.items.contains(where: { $0.id == entryID }) else { return false }
            playlistShuffleTraversal = traversal
            await selectPlaylistEntry(playlistID: playlist.id, entryID: entryID, autoplay: true,
                                      fromBeginning: true, preservingShuffleTraversal: true)
            return true
        }
        if let playlist = activePlaylist, pendingPlaylistEntryID != nil,
           let entry = playlist.items.reversed().first(where: { selectableMediaIDs.contains($0.mediaItemID) }) {
            await selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id, autoplay: true, fromBeginning: true)
            return true
        }
        if let playlist = activePlaylist, let entryID = activePlaylistItemID,
           let entry = PlaylistPlaybackSequence(items: playlist.items).adjacent(
                to: entryID,
                direction: .backward,
                wrapping: repeatMode == .all,
                availableMediaIDs: selectableMediaIDs
           ) {
            await selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id, autoplay: true, fromBeginning: true)
            return true
        }
        if let playlist = activePlaylist, activePlaylistItemID == nil,
           let entry = PlaylistPlaybackSequence(items: playlist.items).items.reversed()
            .first(where: { selectableMediaIDs.contains($0.mediaItemID) }) {
            await selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id, autoplay: true, fromBeginning: true)
            return true
        }
        guard let id = queue.previous(), let item = mediaItems.first(where: { $0.id == id }) else { return false }
        await select(item, autoplay: true, fromBeginning: true)
        return true
    }

    func nextImage() async { await stepImage(direction: .forward) }
    func previousImage() async { await stepImage(direction: .backward) }

    private func stepImage(direction: PlaylistPlaybackDirection) async {
        if let playlist = activePlaylist {
            let sequence = PlaylistPlaybackSequence(items: playlist.items)
            let images = sequence.imageEntries(availableItems: mediaItemsByID)
            guard images.count > 1 else { return }
            if let activePlaylistItemID,
               let adjacent = PlaylistPlaybackSequence(items: images).adjacent(
                    to: activePlaylistItemID,
                    direction: direction,
                    wrapping: true,
                    availableMediaIDs: selectableMediaIDs
               ) {
                await selectPlaylistEntry(playlistID: playlist.id, entryID: adjacent.id, autoplay: false, fromBeginning: true)
            } else if let first = direction == .forward ? images.first : images.last {
                await selectPlaylistEntry(playlistID: playlist.id, entryID: first.id, autoplay: false, fromBeginning: true)
            }
            return
        }
        let images = mediaItems.filter { $0.playbackKind == .image && isSelectableMedia($0) }
        guard images.count > 1, let currentID = selectedItem?.id,
              let index = images.firstIndex(where: { $0.id == currentID }) else { return }
        let offset = direction == .forward ? 1 : -1
        let nextIndex = (index + offset + images.count) % images.count
        await select(images[nextIndex], autoplay: false, fromBeginning: true)
    }

    func togglePlayback() { service.togglePlayback() }
    func skip(by interval: TimeInterval) { service.skip(by: interval) }
    func editingSeek(_ editing: Bool) {
        isSeeking = editing
        if !editing { service.seek(to: position) }
    }
    func seek() { service.seek(to: position) }
    func setRate(_ rate: Float) { service.setRate(rate) }
    func toggleShuffle() {
        service.setShuffle(!isShuffleEnabled)
        queue.setShuffle(isShuffleEnabled)
        guard let playlist = activePlaylist, isShuffleEnabled else {
            playlistShuffleTraversal = nil
            pendingPlaylistEntryID = nil
            return
        }
        let availableEntryIDs = availablePlaylistEntryIDs(playlist)
        let current = activePlaylistItemID.flatMap { availableEntryIDs.contains($0) ? $0 : nil }
        if current == nil { activePlaylistItemID = nil }
        pendingPlaylistEntryID = nil
        playlistShuffleTraversal = PlaylistShuffleTraversal(
            currentEntryID: current,
            availableEntryIDs: availableEntryIDs,
            shuffledEntryIDs: shuffleOrder(availableEntryIDs)
        )
    }
    func cycleRepeat() { service.cycleRepeatMode() }
    func persistProgress() async { await service.checkpoint() }

    private var selectableMediaIDs: Set<UUID> {
        Set(mediaItems.filter { isSelectableMedia($0) }.map(\.id))
    }

    private func isSelectableMedia(_ item: MediaItem) -> Bool {
        guard item.source != .demo else { return false }
        if item.isAvailableLocally { return true }
        guard let url = item.remoteURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return url.host?.hasSuffix(".invalid") == false
    }

    private func refreshPlaylists() async -> Bool {
        do {
            playlists = try await playlistManager.playlists()
            playlistError = nil
            reconcileActivePlaylistTraversal()
            return true
        } catch {
            playlistError = "Playlists could not be loaded from this device."
            return false
        }
    }

    private func availablePlaylistEntryIDs(_ playlist: Playlist) -> [UUID] {
        PlaylistPlaybackSequence(items: playlist.items).items.compactMap { entry in
            guard let item = mediaItemsByID[entry.mediaItemID], isSelectableMedia(item) else { return nil }
            return entry.id
        }
    }

    private func reconcileShuffleTraversal(for playlist: Playlist) {
        guard isShuffleEnabled else {
            playlistShuffleTraversal = nil
            return
        }
        let availableEntryIDs = availablePlaylistEntryIDs(playlist)
        if var traversal = playlistShuffleTraversal {
            traversal.reconcile(availableEntryIDs: availableEntryIDs, appendedOrder: shuffleOrder(availableEntryIDs))
            playlistShuffleTraversal = traversal
        } else {
            let current = activePlaylistItemID.flatMap { availableEntryIDs.contains($0) ? $0 : nil }
            playlistShuffleTraversal = PlaylistShuffleTraversal(
                currentEntryID: current,
                availableEntryIDs: availableEntryIDs,
                shuffledEntryIDs: shuffleOrder(availableEntryIDs)
            )
        }
        if let activePlaylistItemID, !availableEntryIDs.contains(activePlaylistItemID) {
            self.activePlaylistItemID = nil
            pendingPlaylistEntryID = nil
        }
    }

    private func reconcileActivePlaylistTraversal() {
        guard let activePlaylist else {
            if activePlaylistID != nil { clearPlaylistPlaybackContext() }
            playlistShuffleTraversal = nil
            return
        }
        reconcileShuffleTraversal(for: activePlaylist)
    }

    private func clearPlaylistPlaybackContext() {
        activePlaylistID = nil
        activePlaylistItemID = nil
        pendingPlaylistEntryID = nil
    }

    private func apply() async {
        let state = engine == nil ? libraryState : libraryState.registered(in: snapshot)
        mediaItems = state.mediaItems
        queue.update(mediaItems.filter { $0.source != .demo && $0.playbackKind.isTimeBased &&
            ($0.isAvailableLocally || $0.remoteURL != nil) }.map(\.id))
        reconcileActivePlaylistTraversal()
        if let selectedItem, !mediaItems.contains(where: { $0.id == selectedItem.id }) {
            selectionGeneration = UUID()
            self.selectedItem = nil
            await service.stop()
            // Keep the active playlist and its current entry. A disconnected
            // library hides playback but does not erase user-authored references.
        }
    }

    deinit { updatesTask?.cancel(); syncTask?.cancel() }
}
