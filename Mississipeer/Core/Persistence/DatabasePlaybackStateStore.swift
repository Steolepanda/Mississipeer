import Foundation

final class DatabasePlaybackStateStore: PlaybackStateStoring {
    private let database: any AppDatabase

    init(database: any AppDatabase) {
        self.database = database
    }

    func state(for mediaItemID: UUID) async throws -> PlaybackState? {
        try await database.playbackState(for: mediaItemID)
    }

    func save(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        try await database.savePlaybackState(state, for: mediaItemID)
    }
}
