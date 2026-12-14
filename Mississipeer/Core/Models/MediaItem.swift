import Foundation

enum MediaKind: String, Codable, CaseIterable, Hashable, Sendable {
    case movie = "Movies"
    case music = "Music"
    case djSet = "DJ Sets"
    case course = "Courses"
    case familyVideo = "Family Videos"
    case image = "Images"
    case pdf = "PDFs"
    case model = "3D Models"
    case document = "Documents"

    var symbolName: String {
        switch self {
        case .movie: "film"
        case .music: "music.note"
        case .djSet: "waveform"
        case .course: "graduationcap"
        case .familyVideo: "person.2.crop.square.stack"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .model: "cube"
        case .document: "doc"
        }
    }
}

enum MediaSource: String, Codable, Hashable, Sendable {
    case demo
    case localFolder
    case remote
    case downloaded
}

enum MediaPlaybackKind: String, Codable, Hashable, Sendable {
    case audio
    case video
    case image
    case pdf
    case model
    case document

    var isTimeBased: Bool { self == .audio || self == .video }

    var mediaKind: MediaKind {
        switch self {
        case .audio: .music
        case .video: .movie
        case .image: .image
        case .pdf: .pdf
        case .model: .model
        case .document: .document
        }
    }

    var label: String {
        switch self {
        case .audio: "Audio"
        case .video: "Video"
        case .image: "Image"
        case .pdf: "PDF"
        case .model: "3D Model"
        case .document: "Document"
        }
    }
}

/// Media availability is derived from the catalogue record. Phase 2 does not
/// implement selective-sync policies, so the UI can describe availability
/// without presenting an unsupported storage-mode picker.
enum MediaAvailability: Hashable, Sendable {
    case onThisDevice
    case availableFromTrustedDevices(count: Int)
    case noSource

    var label: String {
        switch self {
        case .onThisDevice: "On this device"
        case let .availableFromTrustedDevices(count):
            "Available from \(count) trusted device\(count == 1 ? "" : "s")"
        case .noSource: "No source available"
        }
    }

    var symbolName: String {
        switch self {
        case .onThisDevice: "checkmark.circle.fill"
        case .availableFromTrustedDevices: "network"
        case .noSource: "exclamationmark.triangle.fill"
        }
    }
}

struct MediaItem: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var libraryID: UUID?
    var source: MediaSource
    var title: String
    var artist: String?
    var albumTitle: String?
    var fileName: String
    var relativePath: String
    var mediaKind: MediaKind
    var playbackKind: MediaPlaybackKind
    var duration: TimeInterval
    var fileSize: Int64
    var fileModificationDate: Date?
    var contentHash: String?
    var localURL: URL?
    var remoteURL: URL?
    var artworkURL: URL?
    var isAvailableLocally: Bool
    var hostedByDeviceIDs: [UUID]
    var lastPlayedAt: Date?
    var playbackPosition: TimeInterval

    var availability: MediaAvailability {
        if isAvailableLocally { return .onThisDevice }
        if !hostedByDeviceIDs.isEmpty {
            return .availableFromTrustedDevices(count: hostedByDeviceIDs.count)
        }
        return .noSource
    }
}
