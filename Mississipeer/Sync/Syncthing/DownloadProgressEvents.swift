import Foundation
import PeerSyncKit

// Conflict counts (DEC-0044) are in Shared/SyncFolderConflictCounts.swift.

/// How far one file's download has come, from the engine's `DownloadProgress`
/// event (DEC-0044).
struct FileTransferProgress: Hashable, Sendable {
    var bytesDone: Int64
    var bytesTotal: Int64

    var fraction: Double {
        guard bytesTotal > 0 else { return 0 }
        return min(1, max(0, Double(bytesDone) / Double(bytesTotal)))
    }

    var remainingBytes: Int64 { max(0, bytesTotal - bytesDone) }
}

/// The engine's in-progress downloads, by Mississipeer folder ID and then by
/// folder-relative path.
typealias FolderTransferProgress = [UUID: [String: FileTransferProgress]]

/// Reads the engine's `DownloadProgress` events (DEC-0044). The engine sends
/// one every `progressUpdateIntervalS` (5 s by default) while files download,
/// and an empty one when the last file finishes, so the newest event is the
/// whole picture.
enum DownloadProgressEvents {
    static let eventType = "DownloadProgress"

    /// The newest event's files, keyed by engine folder ID; nil when the batch
    /// holds no `DownloadProgress` event.
    static func latest(in events: [SyncthingEventDTO]) -> [String: [String: FileTransferProgress]]? {
        guard let last = events.last(where: { $0.type == eventType }) else { return nil }
        return parse(last.data ?? .null)
    }

    static func parse(_ data: SyncthingJSONValue) -> [String: [String: FileTransferProgress]] {
        guard case let .object(folders) = data else { return [:] }
        var result: [String: [String: FileTransferProgress]] = [:]
        for (folderID, value) in folders {
            guard case let .object(files) = value else { continue }
            var parsed: [String: FileTransferProgress] = [:]
            for (path, progress) in files {
                guard case let .object(fields) = progress,
                      case let .number(total)? = fields["bytesTotal"],
                      case let .number(done)? = fields["bytesDone"] else { continue }
                parsed[path] = FileTransferProgress(bytesDone: Int64(done), bytesTotal: Int64(total))
            }
            if !parsed.isEmpty { result[folderID] = parsed }
        }
        return result
    }
}
