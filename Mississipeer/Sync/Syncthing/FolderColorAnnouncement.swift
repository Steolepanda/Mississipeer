import Foundation

/// One folder's color, as a device tells it to the devices that have the folder
/// (DEC-0043).
///
/// It travels as the label of an announcement: an engine folder that is always
/// paused, has no files and is never accepted. Peers read the label from their
/// list of offered folders. Devices that only met through a share key have no
/// control folder, and this also works between them, whatever the share's
/// permission is.
struct FolderColorAnnouncement: Codable, Equatable, Sendable {
    static let folderIDPrefix = "mississipeer-color-"
    static let maximumLabelLength = 2_048
    static let maximumNameLength = 100
    static let maximumGroups = 100
    /// A change dated further ahead than this comes from a wrong clock. Taking it
    /// would make every later change look older.
    static let maximumClockLead: Int64 = 24 * 60 * 60 * 1_000
    private static let labelPrefix = "mississipeer-color:"

    var version = 1
    var syncthingFolderID: String
    /// When the folder was put in the group, in milliseconds since 1970.
    var changedAt: Int64
    /// Nil is No Group.
    var group: SyncFolderGroup?

    /// Nil until the owner, or another device, has chosen something for the folder.
    init?(record: ManagedSyncFolderRecord, groups: [SyncFolderGroup]) {
        guard !record.isControlFolder, let changedAt = record.groupChangedAt else { return nil }
        syncthingFolderID = record.syncthingFolderID
        self.changedAt = changedAt
        group = groups.first { $0.id == record.groupID }
        if let name = group?.name { group?.name = String(name.prefix(Self.maximumNameLength)) }
    }

    /// A device's own announcements have their own IDs, so two devices never
    /// turn out to share one.
    static func folderID(for syncthingFolderID: String, localDeviceID: String) -> String {
        "\(folderIDPrefix)\(syncthingFolderID)-\(localDeviceID.prefix(7))"
    }

    func label() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Self.labelPrefix + (try encoder.encode(self)).base64EncodedString()
    }

    /// Nil for anything that is not a well-formed announcement: it was written by
    /// another device.
    init?(label: String, now: Date = Date()) {
        guard label.utf8.count <= Self.maximumLabelLength, label.hasPrefix(Self.labelPrefix),
              let data = Data(base64Encoded: String(label.dropFirst(Self.labelPrefix.count))),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.version == 1 else { return nil }
        let latest = Self.milliseconds(now) + Self.maximumClockLead
        guard (1...latest).contains(decoded.changedAt) else { return nil }
        if let group = decoded.group {
            guard (0...latest).contains(group.changedAt ?? 0),
                  !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  group.name.count <= Self.maximumNameLength,
                  group.name.rangeOfCharacter(from: .controlCharacters) == nil,
                  group.colorHex.count == 6,
                  group.colorHex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        }
        self = decoded
    }

    static func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }

    /// The time to record for a change made here. It is always later than the
    /// value it replaces, so a slow clock cannot make the change lose.
    static func stamp(after previous: Int64?, now: Date = Date()) -> Int64 {
        max(milliseconds(now), (previous ?? 0) + 1)
    }
}

extension SyncConfiguration {
    /// Takes over what `senderID` announced, where it is newer than what is saved.
    /// The sender must be a device the folder is shared with. Returns whether
    /// anything changed.
    mutating func merge(_ announcement: FolderColorAnnouncement, from senderID: String) -> Bool {
        guard let folder = folders.firstIndex(where: {
            !$0.isControlFolder && $0.syncthingFolderID == announcement.syncthingFolderID
                && $0.sharedWithSyncthingDeviceIDs.contains(senderID)
        }) else { return false }
        let isNewer = announcement.changedAt > folders[folder].groupChangedAt ?? 0
        var changed = false
        if let group = announcement.group {
            if let index = folderGroups.firstIndex(where: { $0.id == group.id }) {
                if group.changedAt ?? 0 > folderGroups[index].changedAt ?? 0 {
                    folderGroups[index] = group
                    changed = true
                }
            } else {
                // An older assignment must not bring back a group removed here.
                guard isNewer, folderGroups.count < FolderColorAnnouncement.maximumGroups else { return false }
                folderGroups.append(group)
                changed = true
            }
        }
        guard isNewer else { return changed }
        folders[folder].groupID = announcement.group?.id
        folders[folder].groupChangedAt = announcement.changedAt
        return true
    }
}
