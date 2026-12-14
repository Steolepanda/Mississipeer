import Foundation

struct PlaylistItem: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var mediaItemID: UUID
    var position: Int
    var addedAt: Date
}

struct Playlist: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var items: [PlaylistItem]
    var createdAt: Date
    var updatedAt: Date
}
