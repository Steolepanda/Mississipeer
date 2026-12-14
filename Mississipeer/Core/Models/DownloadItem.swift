import Foundation

enum DownloadStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case queued
    case downloading
    case paused
    case completed
    case failed
    case cancelled

    var label: String {
        switch self {
        case .queued: "Queued"
        case .downloading: "Downloading"
        case .paused: "Paused"
        case .completed: "Ready offline"
        case .failed: "Needs attention"
        case .cancelled: "Cancelled"
        }
    }

    var symbolName: String {
        switch self {
        case .queued: "clock"
        case .downloading: "arrow.down.circle"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "xmark.circle"
        }
    }
}

struct DownloadItem: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var mediaItemID: UUID
    var title: String
    var sourceURL: URL?
    var localURL: URL?
    var status: DownloadStatus
    var progress: Double
    var bytesWritten: Int64
    var totalBytes: Int64
    var keepsOffline: Bool
    var errorDescription: String?
    var createdAt: Date
}
