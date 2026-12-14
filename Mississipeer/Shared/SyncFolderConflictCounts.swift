import Foundation

/// Conflict-copy counts, worked out off the refresh and supervision paths
/// (DEC-0044). Counting walks the folder's files. The app's refresh and the
/// helper's manifest publisher used to walk every folder each time, in line:
/// on a large folder on a slow USB drive a walk took longer than the app was
/// open, so the helper's heartbeat stopped and the Mac app stayed on
/// "Starting…", and on iPhone the walks competed with each download. Callers
/// now read the last count, and a folder is walked again at most every
/// `recountInterval`, in the background, visiting at most `entryLimit` items.
/// Shared so the app and the helper compile the same rules.
struct SyncFolderConflictCounts: Sendable {
    static let recountInterval: TimeInterval = 600
    static let entryLimit = 50_000
    static let countLimit = 100

    private var counts: [UUID: Int] = [:]
    private var countedAt: [UUID: Date] = [:]
    private var running = Set<UUID>()

    /// The last count; 0 until a first count has finished.
    func count(for folderID: UUID) -> Int { counts[folderID] ?? 0 }

    /// Whether a background count should start now. Marks it running when it should.
    mutating func beginIfDue(_ folderID: UUID, now: Date = Date()) -> Bool {
        guard !running.contains(folderID) else { return false }
        if let last = countedAt[folderID], now.timeIntervalSince(last) < Self.recountInterval { return false }
        running.insert(folderID)
        return true
    }

    /// Records a finished count. True when the shown number changes.
    mutating func finish(_ folderID: UUID, count: Int, at date: Date = Date()) -> Bool {
        running.remove(folderID)
        countedAt[folderID] = date
        let changed = counts[folderID] != count
        counts[folderID] = count
        return changed
    }

    /// Asks for a fresh count at the next refresh, as after Check for Changes.
    mutating func invalidate(_ folderID: UUID) {
        countedAt[folderID] = nil
    }

    /// Counts `.sync-conflict-` files under `url`, skipping hidden items and
    /// package contents. Stops at `countLimit` conflicts, after `entryLimit`
    /// items, or when the calling task is cancelled.
    static func count(at url: URL, entryLimit: Int = entryLimit) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsPackageDescendants, .skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        var visited = 0
        for case let fileURL as URL in enumerator {
            visited += 1
            if visited > entryLimit || Task.isCancelled { break }
            if fileURL.lastPathComponent.contains(".sync-conflict-") {
                count += 1
                if count >= countLimit { break }
            }
        }
        return count
    }
}
