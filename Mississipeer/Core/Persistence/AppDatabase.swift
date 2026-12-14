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
    func upsertLibrary(_ library: Library) async throws
    func replaceMediaIndex(for library: Library, with mediaItems: [MediaItem]) async throws
    func removeLibrary(id: UUID) async throws
    func playbackState(for mediaItemID: UUID) async throws -> PlaybackState?
    func savePlaybackState(_ state: PlaybackState, for mediaItemID: UUID) async throws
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

    func replaceMediaIndex(for library: Library, with mediaItems: [MediaItem]) async throws {
        try await upsertLibrary(library)
        let replacementIDs = Set(mediaItems.map(\.id))
        snapshot.mediaItems.removeAll { $0.libraryID == library.id && !replacementIDs.contains($0.id) }
        for incoming in mediaItems {
            var item = incoming
            if let index = snapshot.mediaItems.firstIndex(where: { $0.id == item.id }) {
                item.playbackPosition = snapshot.mediaItems[index].playbackPosition
                item.lastPlayedAt = snapshot.mediaItems[index].lastPlayedAt
                snapshot.mediaItems[index] = item
            } else {
                snapshot.mediaItems.append(item)
            }
        }
        snapshot.libraries[snapshot.libraries.firstIndex(where: { $0.id == library.id })!].mediaItemIDs = mediaItems.map(\.id)
        snapshot.playbackStates = snapshot.playbackStates.filter { mediaID, _ in
            snapshot.mediaItems.contains(where: { $0.id == mediaID })
        }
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
