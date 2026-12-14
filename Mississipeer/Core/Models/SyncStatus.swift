import Foundation

enum SyncStatus: Codable, Hashable, Sendable {
    case ready
    case syncing(progress: Double)
    case waitingForDevice(name: String)
    case offline
    case failed(message: String)

    var label: String {
        switch self {
        case .ready: "Ready"
        case .syncing: "Syncing"
        case let .waitingForDevice(name): "Waiting for \(name)"
        case .offline: "No devices online"
        case .failed: "Needs attention"
        }
    }

    /// A plain-language explanation for dashboard surfaces. Keep this separate
    /// from label, which is intended for compact status chips.
    var detail: String {
        switch self {
        case .ready:
            "Your trusted devices are up to date."
        case let .syncing(progress):
            "Updating trusted devices · \(Int(max(0, min(progress, 1)) * 100))% complete."
        case let .waitingForDevice(name):
            "Transfers resume when \(name) is online again."
        case .offline:
            "Your library is visible, but no trusted device is online to provide missing media."
        case let .failed(message):
            message.isEmpty ? "Mississipeer needs your attention." : message
        }
    }

    var symbolName: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .syncing: "arrow.triangle.2.circlepath"
        case .waitingForDevice: "clock.arrow.circlepath"
        case .offline: "wifi.slash"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}

enum HostingStatus: Codable, Hashable, Sendable {
    case local
    case hosted(deviceCount: Int)
    case waitingForDevice(name: String)
    case unavailable

    var label: String {
        switch self {
        case .local: "On this device"
        case let .hosted(deviceCount):
            "Available from \(deviceCount) trusted device\(deviceCount == 1 ? "" : "s")"
        case let .waitingForDevice(name): "Waiting for \(name)"
        case .unavailable: "No source available"
        }
    }
}
