import Foundation

protocol PlaylistManaging: AnyObject {
    func playlists() async throws -> [Playlist]
    func save(_ playlist: Playlist) async throws
    func delete(id: UUID) async throws
}

protocol PlaybackStateStoring: AnyObject {
    func state(for mediaItemID: UUID) async throws -> PlaybackState?
    func save(_ state: PlaybackState, for mediaItemID: UUID) async throws
}
