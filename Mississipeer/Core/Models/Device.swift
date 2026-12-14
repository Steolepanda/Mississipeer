import Foundation

enum DeviceRole: String, Codable, CaseIterable, Hashable, Sendable {
    case homeHub = "Home Hub"
    case player = "Player Device"
    case fullLibrary = "Full Library"
    case encryptedMirror = "Encrypted Mirror"

    var detail: String {
        switch self {
        case .homeHub: "Keeps library and trusted-device status available."
        case .player: "Browses the catalogue and keeps chosen media locally."
        case .fullLibrary: "Keeps a complete local media copy."
        case .encryptedMirror: "Stores an encrypted copy and cannot play media."
        }
    }
}

struct Device: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var role: DeviceRole
    var isOnline: Bool
    var lastSeen: Date
    var hostedLibrarySize: Int64
    var isHomeHub: Bool
    var isEncryptedMirror: Bool
}
