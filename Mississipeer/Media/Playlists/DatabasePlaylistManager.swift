import Foundation

enum PlaylistManagerError: Error, Equatable {
    case emptyName
}

/// Stores playlists in the app-local media database. Playlist references keep
/// their media UUIDs when a library is disconnected or an item is rescanned.
/// Nothing in this manager is written to sync configuration or a peer.
actor DatabasePlaylistManager: PlaylistManaging {
    private let database: any AppDatabase
    private let now: @Sendable () -> Date

    init(database: any AppDatabase, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.now = now
    }

    func playlists() async throws -> [Playlist] {
        try await database.loadPlaylists().sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    func save(_ playlist: Playlist) async throws {
        var value = playlist
        value.name = playlist.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw PlaylistManagerError.emptyName }

        // Positions are storage order; entry IDs and repeated media references
        // are retained so reorder/edit operations do not change item identity.
        value.items = playlist.items.enumerated().map { offset, item in
            var item = item
            item.position = offset
            return item
        }
        value.updatedAt = now()
        try await database.upsertPlaylist(value)
    }

    func delete(id: UUID) async throws {
        try await database.deletePlaylist(id: id)
    }
}
