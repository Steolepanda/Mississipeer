import Foundation

struct AppSnapshot: Codable, Sendable {
    var libraries: [Library]
    var mediaItems: [MediaItem]
    var playbackStates: [UUID: PlaybackState]
    var playlists: [Playlist]
    var devices: [Device]
    var downloads: [DownloadItem]

    static let empty = AppSnapshot(
        libraries: [],
        mediaItems: [],
        playbackStates: [:],
        playlists: [],
        devices: [],
        downloads: []
    )
}

protocol AppDatabase: Actor {
    func loadSnapshot() async throws -> AppSnapshot
    func saveSnapshot(_ snapshot: AppSnapshot) async throws
    /// Targeted playlist writes keep the shipping player away from the
    /// delete-and-rewrite snapshot operation used by fixtures and tests.
    func loadPlaylists() async throws -> [Playlist]
    func upsertPlaylist(_ playlist: Playlist) async throws
    func deletePlaylist(id: UUID) async throws
    /// Every library, sorted by name, without its media items.
    func loadLibraries() async throws -> [Library]
    /// One library's rows, unsorted. Positions are as last indexed; the current
    /// ones come from `loadPlayedItems()`.
    func loadMediaItems(libraryID: UUID) async throws -> [MediaItem]
    /// The few items with saved playback, with their current position and
    /// last-played time.
    func loadPlayedItems() async throws -> [MediaItem]
    func upsertLibrary(_ library: Library) async throws
    /// Writes only the rows a scan changed. A saved row keeps its stored
    /// position and last-played time, whatever `changed` says.
    func updateMediaIndex(for library: Library, changed: [MediaItem], removed: Set<UUID>) async throws
    func removeLibrary(id: UUID) async throws
    func playbackState(for mediaItemID: UUID) async throws -> PlaybackState?
    func savePlaybackState(_ state: PlaybackState, for mediaItemID: UUID) async throws
}

extension AppDatabase {
    /// Makes `mediaItems` the library's only rows.
    func replaceMediaIndex(for library: Library, with mediaItems: [MediaItem]) async throws {
        let kept = Set(mediaItems.map(\.id))
        var library = library
        library.mediaItemIDs = mediaItems.map(\.id)
        let removed = Set(try await loadMediaItems(libraryID: library.id).map(\.id)).subtracting(kept)
        try await updateMediaIndex(for: library, changed: mediaItems, removed: removed)
    }
}

actor InMemoryAppDatabase: AppDatabase {
    private var snapshot: AppSnapshot

    init(snapshot: AppSnapshot) {
        self.snapshot = snapshot
    }

    func loadSnapshot() async throws -> AppSnapshot { snapshot }
    func saveSnapshot(_ snapshot: AppSnapshot) async throws { self.snapshot = snapshot }

    func loadPlaylists() async throws -> [Playlist] { snapshot.playlists }

    func upsertPlaylist(_ playlist: Playlist) async throws {
        if let index = snapshot.playlists.firstIndex(where: { $0.id == playlist.id }) {
            snapshot.playlists[index] = playlist
        } else {
            snapshot.playlists.append(playlist)
        }
    }

    func deletePlaylist(id: UUID) async throws {
        snapshot.playlists.removeAll { $0.id == id }
    }

    func upsertLibrary(_ library: Library) async throws {
        if let index = snapshot.libraries.firstIndex(where: { $0.id == library.id }) {
            snapshot.libraries[index] = library
        } else {
            snapshot.libraries.append(library)
        }
    }

    func loadLibraries() async throws -> [Library] {
        snapshot.libraries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func loadMediaItems(libraryID: UUID) async throws -> [MediaItem] {
        snapshot.mediaItems.filter { $0.libraryID == libraryID }
    }

    func loadPlayedItems() async throws -> [MediaItem] {
        snapshot.mediaItems.compactMap { item in
            guard let state = snapshot.playbackStates[item.id] else { return nil }
            var item = item
            item.playbackPosition = state.position
            return item
        }
    }

    func updateMediaIndex(for library: Library, changed: [MediaItem], removed: Set<UUID>) async throws {
        try await upsertLibrary(library)
        snapshot.mediaItems.removeAll { removed.contains($0.id) }
        for incoming in changed {
            var item = incoming
            if let index = snapshot.mediaItems.firstIndex(where: { $0.id == item.id }) {
                item.playbackPosition = snapshot.mediaItems[index].playbackPosition
                item.lastPlayedAt = snapshot.mediaItems[index].lastPlayedAt
                snapshot.mediaItems[index] = item
            } else {
                snapshot.mediaItems.append(item)
            }
        }
        snapshot.playbackStates = snapshot.playbackStates.filter { !removed.contains($0.key) }
    }

    func removeLibrary(id: UUID) async throws {
        let mediaIDs = Set(snapshot.mediaItems.filter { $0.libraryID == id }.map(\.id))
        snapshot.libraries.removeAll { $0.id == id }
        snapshot.mediaItems.removeAll { $0.libraryID == id }
        snapshot.playbackStates = snapshot.playbackStates.filter { !mediaIDs.contains($0.key) }
    }

    func playbackState(for mediaItemID: UUID) async throws -> PlaybackState? {
        snapshot.playbackStates[mediaItemID]
    }

    func savePlaybackState(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        snapshot.playbackStates[mediaItemID] = state
        if let index = snapshot.mediaItems.firstIndex(where: { $0.id == mediaItemID }) {
            snapshot.mediaItems[index].playbackPosition = state.position
            snapshot.mediaItems[index].lastPlayedAt = state.position > 0 ? Date() : snapshot.mediaItems[index].lastPlayedAt
        }
    }
}
