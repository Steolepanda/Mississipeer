import Foundation

/// The tabs above the Mac folder list.
enum SyncFolderFilter: String, CaseIterable, Identifiable {
    case all = "All", syncing = "Syncing", attention = "Needs Attention", paused = "Paused", remote = "On Other Devices", changes = "Recent Changes"
    var id: Self { self }

    func matches(_ row: UnifiedSyncFolderRow) -> Bool {
        switch self {
        case .all: true
        case .syncing: row.folder.health == .syncing
        case .attention: row.folder.needsAttention
        case .paused: row.folder.isPaused
        case .remote: row.isRemoteOnly
        case .changes: false
        }
    }

    /// How many rows the tab would show, or nil when a number says nothing.
    func count(in rows: [UnifiedSyncFolderRow]) -> Int? {
        guard self != .all, self != .changes else { return nil }
        let count = rows.filter(matches).count
        return count > 0 ? count : nil
    }
}

extension SyncFolderSection {
    /// What is going on in a group, so a folded heading hides no problem.
    /// Counted by the same rules as the tabs.
    var attentionCount: Int { SyncFolderFilter.attention.count(in: rows) ?? 0 }
    var syncingCount: Int { SyncFolderFilter.syncing.count(in: rows) ?? 0 }
}

extension SyncFolder {
    /// Nothing is missing here, but no other device is connected, so a change
    /// made elsewhere would not be known.
    var isUpToDateWithoutDevices: Bool {
        health == .healthy && !isPaused && !isRemoteOnly && !isLocalOnly && !isDriveDisconnected
            && conflictCount == 0 && !activity.isActive && peerCounts.total > 0 && peerCounts.online == 0
    }

    /// The size for the folder list: "80 GB", or "12 of 80 GB" when a selective
    /// folder keeps only part of it here. Nil while the size is not known.
    var sizeText: String? {
        guard totalBytes > 0 else { return nil }
        let total = Self.sizeFormatter.string(fromByteCount: totalBytes)
        guard isSelective, let localBytes, localBytes < totalBytes else { return total }
        // The engine counts 128 bytes for each directory; that is no content.
        if localBytes < 1_000, totalBytes >= 1_000_000 { return "0 of \(total)" }
        let local = Self.sizeFormatter.string(fromByteCount: localBytes)
        guard local != total else { return total }
        // One unit is enough when both have the same.
        if let localUnit = local.lastIndex(where: \.isWhitespace), let totalUnit = total.lastIndex(where: \.isWhitespace),
           local[localUnit...] == total[totalUnit...] {
            return "\(local[..<localUnit]) of \(total)"
        }
        return "\(local) of \(total)"
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()
}

/// The order of the Mac folder list, kept as one preference string.
struct FolderListSort: RawRepresentable, Equatable {
    enum Column: String { case name, status, size }
    static let storageKey = "folderListSort"

    var column: Column = .name
    /// The first press of a heading gives its useful order: A to Z, problems
    /// first, largest first. The second press turns it around.
    var isReversed = false

    init(column: Column = .name, isReversed: Bool = false) {
        self.column = column
        self.isReversed = isReversed
    }

    init?(rawValue: String) {
        guard let column = Column(rawValue: rawValue.hasSuffix("-") ? String(rawValue.dropLast()) : rawValue) else { return nil }
        self.init(column: column, isReversed: rawValue.hasSuffix("-"))
    }

    var rawValue: String { column.rawValue + (isReversed ? "-" : "") }

    mutating func press(_ pressed: Column) {
        self = FolderListSort(column: pressed, isReversed: column == pressed && !isReversed)
    }

    /// Equal rows stay in name order, whichever way the column runs.
    func sorted(_ rows: [UnifiedSyncFolderRow]) -> [UnifiedSyncFolderRow] {
        rows.sorted { first, second in
            let byName = first.folder.name.localizedStandardCompare(second.folder.name)
            switch column {
            case .name:
                return byName == (isReversed ? .orderedDescending : .orderedAscending)
            case .status:
                let (one, other) = (Self.urgency(first), Self.urgency(second))
                return one == other ? byName == .orderedAscending : (one < other) != isReversed
            case .size:
                let (one, other) = (first.folder.totalBytes, second.folder.totalBytes)
                if one == other { return byName == .orderedAscending }
                // A size that is not known goes last either way.
                if one <= 0 || other <= 0 { return one > 0 }
                return (one > other) != isReversed
            }
        }
    }

    /// Smaller is what the owner should see first.
    static func urgency(_ row: UnifiedSyncFolderRow) -> Int {
        let folder = row.folder
        if folder.needsAttention { return 0 }
        if row.isRemoteOnly { return 7 }
        if folder.agentHold?.isPausedByOwner == false { return 2 }
        if folder.isDriveDisconnected { return 4 }
        if folder.isPaused { return 3 }
        if folder.activity.isActive || folder.health == .syncing { return 1 }
        if folder.isUpToDateWithoutDevices { return 5 }
        return folder.health == .healthy ? 6 : 2
    }
}
