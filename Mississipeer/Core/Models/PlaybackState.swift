import Foundation

enum RepeatMode: String, Codable, CaseIterable, Hashable, Sendable {
    case off
    case all
    case one
}

struct PlaybackState: Codable, Hashable, Sendable {
    var mediaItemID: UUID?
    var isPlaying: Bool
    var position: TimeInterval
    var duration: TimeInterval
    var rate: Float
    var isShuffleEnabled: Bool
    var repeatMode: RepeatMode

    static let empty = PlaybackState(
        mediaItemID: nil,
        isPlaying: false,
        position: 0,
        duration: 0,
        rate: 1,
        isShuffleEnabled: false,
        repeatMode: .off
    )
}
