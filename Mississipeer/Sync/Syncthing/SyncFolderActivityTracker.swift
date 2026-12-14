import Foundation
import PeerSyncKit

/// Works out each folder's `SyncFolderActivity` from the engine's folder state,
/// its `FolderScanProgress` and `RemoteIndexUpdated` events, and the bytes left
/// to download (DEC-0038). Owned by the coordinator actor; plain value logic so
/// it is testable without a daemon. Keys are Syncthing folder IDs.
struct SyncFolderActivityTracker: Sendable {
    /// Share of bytes read by the running scan.
    private var scanFractions: [String: Double] = [:]
    /// Folders an index batch arrived for since the last status refresh.
    private var indexArrivals: Set<String> = []
    /// Folders whose file list was still arriving at the last refresh.
    private var receiving: Set<String> = []
    /// Global item count at the last refresh.
    private var lastGlobalItems: [String: Int] = [:]
    /// Most bytes left to download since the folder was last fully downloaded.
    private var downloadPeaks: [String: Int64] = [:]

    /// Event types the tracker reads. Neither needs a full status refresh on its
    /// own: scan progress is applied in place, and a finished index batch is
    /// followed by a `FolderSummary` event that refreshes.
    static let activityEventTypes: Set<String> = ["FolderScanProgress", "RemoteIndexUpdated"]

    /// Records scan progress and index arrivals. Returns the folders whose scan
    /// fraction changed, so the caller can update rows without a full refresh.
    @discardableResult
    mutating func note(_ events: [SyncthingEventDTO]) -> Set<String> {
        var scanned = Set<String>()
        for event in events {
            guard case let .object(data)? = event.data,
                  case let .string(folder)? = data["folder"] else { continue }
            switch event.type {
            case "FolderScanProgress":
                guard case let .number(current)? = data["current"],
                      case let .number(total)? = data["total"], total > 0 else { continue }
                scanFractions[folder] = min(1, max(0, current / total))
                scanned.insert(folder)
            case "RemoteIndexUpdated":
                indexArrivals.insert(folder)
            default:
                continue
            }
        }
        return scanned
    }

    /// The scan fraction last reported for a folder, if a scan is running.
    func scanFraction(for folder: String) -> Double? { scanFractions[folder] }

    /// The activity for one folder at a status refresh. Call once per folder per
    /// refresh, then `finishRefresh()`.
    ///
    /// - The file list counts as arriving while its item count grows, or while
    ///   batches keep arriving right after it grew. A single edit from a peer
    ///   (one batch, no growth) does not light the row.
    /// - Download progress is measured against the most that was left since the
    ///   folder was last fully downloaded, so it climbs from 0% for each run.
    mutating func activity(
        folder: String,
        state: String?,
        isPaused: Bool,
        globalItems: Int,
        needBytes: Int64
    ) -> SyncFolderActivity {
        let state = state?.lowercased() ?? ""
        let previousItems = lastGlobalItems[folder]
        lastGlobalItems[folder] = globalItems
        let grew = previousItems.map { globalItems > $0 } ?? false
        let isReceiving = grew || (indexArrivals.contains(folder) && receiving.contains(folder))
        if isReceiving { receiving.insert(folder) } else { receiving.remove(folder) }

        if needBytes <= 0 { downloadPeaks[folder] = nil }
        if state != "scanning" { scanFractions[folder] = nil }
        guard !isPaused else { return .idle }

        if state == "scanning" || state == "scan-waiting" {
            return .indexing(fraction: scanFractions[folder])
        }
        if isReceiving {
            return .receivingFileList(items: globalItems)
        }
        if needBytes > 0, ["syncing", "sync-preparing", "sync-waiting"].contains(state) {
            let peak = max(downloadPeaks[folder] ?? 0, needBytes)
            downloadPeaks[folder] = peak
            return .downloading(fraction: 1 - Double(needBytes) / Double(peak))
        }
        return .idle
    }

    /// Clears the index batches seen since the previous refresh.
    mutating func finishRefresh() {
        indexArrivals.removeAll()
    }
}
