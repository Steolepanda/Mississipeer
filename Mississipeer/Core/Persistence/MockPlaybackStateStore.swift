import Foundation

actor MockPlaybackStateStore: PlaybackStateStoring {
    private var states: [UUID: PlaybackState] = [:]

    func state(for mediaItemID: UUID) async throws -> PlaybackState? { states[mediaItemID] }

    func save(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        states[mediaItemID] = state
    }
}
