import Foundation

actor MockPlaylistManager: PlaylistManaging {
    private var storedPlaylists: [Playlist]

    init(playlists: [Playlist] = []) {
        storedPlaylists = playlists
    }

    func playlists() async throws -> [Playlist] { storedPlaylists }

    func save(_ playlist: Playlist) async throws {
        if let index = storedPlaylists.firstIndex(where: { $0.id == playlist.id }) {
            storedPlaylists[index] = playlist
        } else {
            storedPlaylists.append(playlist)
        }
    }

    func delete(id: UUID) async throws {
        storedPlaylists.removeAll { $0.id == id }
    }
}
