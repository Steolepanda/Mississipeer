import Foundation

/// One device a folder is shared with, as the folder's peer list shows it.
///
/// Read on demand when the list opens, never part of `SyncSnapshot`: it costs
/// one engine request per connected peer.
struct FolderPeerStatus: Identifiable, Hashable, Sendable {
    enum Activity: Hashable, Sendable {
        /// Connected, and still missing files this device has.
        case sending(files: Int, bytes: Int64)
        /// Connected and has everything.
        case synced
        /// Connected, but the folder is not set up on that device yet.
        case notSharing
        /// This device paused the connection.
        case paused
        case offline

        var isConnected: Bool {
            switch self {
            case .sending, .synced, .notSharing: true
            case .paused, .offline: false
            }
        }

        var sortRank: Int {
            switch self {
            case .sending: 0
            case .synced: 1
            case .notSharing: 2
            case .paused: 3
            case .offline: 4
            }
        }

        /// "189 files to", "Synced with", "Offline". The device name follows.
        var label: String {
            switch self {
            case let .sending(files, _): files == 1 ? "1 file to" : "\(files.formatted()) files to"
            case .synced: "Synced with"
            case .notSharing: "Not set up on"
            case .paused: "Paused"
            case .offline: "Offline"
            }
        }

        var symbol: String {
            switch self {
            case .sending: "arrow.up"
            case .synced: "checkmark.circle"
            case .notSharing: "questionmark.circle"
            case .paused: "pause.circle"
            case .offline: "minus.circle"
            }
        }
    }

    /// The engine device ID. Used for identity only and never shown.
    var id: String
    var name: String
    var activity: Activity
    var transport: PeerTransport?

    /// Builds the list from what the engine reports. The local device is left
    /// out; connected peers come first, then by name.
    static func list(
        sharedWith: [String],
        localDeviceID: String?,
        names: [String: String],
        connections: [String: (connected: Bool, paused: Bool, transport: PeerTransport?)],
        completions: [String: (completion: Double, needItems: Int, needBytes: Int64, remoteState: String?)]
    ) -> [FolderPeerStatus] {
        var peers = Set(sharedWith)
        if let localDeviceID { peers.remove(localDeviceID) }
        return peers.map { id in
            let connection = connections[id]
            let activity: Activity
            if connection?.paused == true {
                activity = .paused
            } else if connection?.connected != true {
                activity = .offline
            } else if let completion = completions[id] {
                if completion.remoteState == "notSharing" {
                    activity = .notSharing
                } else if completion.needItems > 0 || completion.completion < 100 {
                    activity = .sending(files: max(completion.needItems, 0), bytes: max(completion.needBytes, 0))
                } else {
                    activity = .synced
                }
            } else {
                activity = .synced
            }
            let name = names[id]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return FolderPeerStatus(
                id: id,
                name: name?.isEmpty == false ? name! : "Unnamed device",
                activity: activity,
                transport: activity.isConnected ? connection?.transport : nil
            )
        }
        .sorted {
            if $0.activity.sortRank != $1.activity.sortRank { return $0.activity.sortRank < $1.activity.sortRank }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
