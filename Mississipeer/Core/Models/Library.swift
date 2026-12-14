import Foundation

enum LibrarySource: String, Codable, Hashable, Sendable {
    case demo
    case localFolder
    case remote
}

struct Library: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var source: LibrarySource
    var rootURL: URL?
    var securityScopedBookmark: Data?
    var mediaItemIDs: [UUID]
    var hostedByDeviceIDs: [UUID]
    var lastIndexedAt: Date?
}
