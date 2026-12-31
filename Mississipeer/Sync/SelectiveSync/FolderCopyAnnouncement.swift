import Foundation
import PeerSyncKit

/// What a device tells the others about its copy of a folder (DEC-0060).
///
/// The engine's holder list also names devices that made a file online only, so
/// it cannot show that a real copy exists elsewhere. `partial` says "I use
/// selective sync here, do not count on me", and asks the others whether they
/// have everything. `full` is the answer of a device that keeps the whole folder.
///
/// It travels like a folder color (DEC-0043): an engine folder that is always
/// paused, has no files and is never accepted. The engine authenticates the sender.
enum FolderCopyAnnouncement: String, CaseIterable, Sendable {
    case partial, full

    static let label = "mississipeer-copy:1"
    /// The color prefix comes first so that earlier versions ignore it instead
    /// of listing it as an offered folder.
    var folderIDPrefix: String { "\(FolderColorAnnouncement.folderIDPrefix)\(rawValue)-copy." }

    static func isAnnouncement(_ id: String) -> Bool { allCases.contains { id.hasPrefix($0.folderIDPrefix) } }

    /// Each device uses its own ID, so two devices never share one.
    func folderID(for syncthingFolderID: String, deviceID: String) -> String {
        "\(folderIDPrefix)\(syncthingFolderID)-\(deviceID.prefix(7))"
    }

    /// The devices that announce this about the folder now.
    func senders(for syncthingFolderID: String, in pending: [SyncthingPendingFolderDTO]) -> Set<String> {
        Set(pending.filter { $0.folderID.hasPrefix(folderIDPrefix) }.flatMap { folder in
            folder.offeredBy.compactMap { sender, offer in
                offer.label == Self.label && folder.folderID == folderID(for: syncthingFolderID, deviceID: sender) ? sender : nil
            }
        })
    }

    /// The devices whose copy may be the one that stays when this device removes
    /// its own: those that say they keep the whole folder, and the share's source
    /// unless it uses selective sync itself.
    static func trustedHolders(
        of record: ManagedSyncFolderRecord, sources: Set<String>, pending: [SyncthingPendingFolderDTO]
    ) -> Set<String> {
        full.senders(for: record.syncthingFolderID, in: pending)
            .intersection(record.sharedWithSyncthingDeviceIDs)
            .union(sources)
            .subtracting(partial.senders(for: record.syncthingFolderID, in: pending))
    }
}
