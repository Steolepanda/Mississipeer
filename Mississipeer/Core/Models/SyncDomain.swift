import Foundation
import PeerSyncKit

extension BackgroundServiceState {
    var label: String {
        switch self {
        case .disabled: "Sync off"
        case .foregroundOnly: "Available while the app is open"
        case .requiresApproval: "Approval required"
        case .starting: "Starting…"
        case .running: "Running"
        case .stopping: "Stopping…"
        case .unavailable: "Unavailable"
        }
    }
}

enum SyncFolderMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case sendOnly
    case receiveOnly
    case sendReceive

    var id: Self { self }

    var label: String {
        switch self {
        case .sendOnly: "Send Only"
        case .receiveOnly: "Receive Only"
        case .sendReceive: "Two-Way"
        }
    }

    /// Seen from this device: up sends, down receives.
    var symbol: String {
        switch self {
        case .sendOnly: "arrow.up"
        case .receiveOnly: "arrow.down"
        case .sendReceive: "arrow.up.arrow.down"
        }
    }

    /// What the direction means for files changed here.
    var explanation: String {
        switch self {
        case .sendOnly: "Changes made here are sent. Changes from other devices are not applied here."
        case .receiveOnly: "Changes from other devices arrive here. Changes made here are not sent."
        case .sendReceive: "Changes travel both ways."
        }
    }

    var syncthingValue: String {
        switch self {
        case .sendOnly: "sendonly"
        case .receiveOnly: "receiveonly"
        case .sendReceive: "sendreceive"
        }
    }

    init(syncthingValue: String) {
        switch syncthingValue.lowercased() {
        case "sendonly": self = .sendOnly
        case "receiveonly", "receiveencrypted": self = .receiveOnly
        default: self = .sendReceive
        }
    }
}

enum SyncFolderHealth: Codable, Hashable, Sendable {
    case healthy
    case syncing
    case paused
    case waitingForDevice(String)
    case unavailable(String)
    case remoteOnly
    case stale(String)
    case needsAttention(String)

    var label: String {
        switch self {
        case .healthy: "Ready"
        case .syncing: "Syncing"
        case .paused: "Paused"
        case let .waitingForDevice(name): "Waiting for \(name)"
        case let .unavailable(reason): reason.isEmpty ? "Library unavailable" : reason
        case .remoteOnly: "Available from another device"
        case let .stale(name): "\(name)'s status is stale"
        case let .needsAttention(message): message.isEmpty ? "Needs attention" : message
        }
    }
}

enum DeviceConnectionState: String, Codable, Hashable, Sendable {
    case online
    case offline
    case paused
    case unknown

    var label: String {
        switch self {
        case .online: "Online"
        case .offline: "Offline"
        case .paused: "Paused"
        case .unknown: "Not connected yet"
        }
    }
}

enum DevicePlatform: String, Codable, Hashable, Sendable {
    case macOS
    case iOS
    case iPadOS
    case unknown
}

enum DeviceTrustState: String, Codable, Hashable, Sendable {
    case local
    case trusted
    case pending
    case rejected
}

enum DeviceCapability: String, Codable, Hashable, Sendable {
    case syncthing
    case homeHub
    case mediaGatewayV1
}

struct PairedDevice: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var role: DeviceRole
    var platform: DevicePlatform
    var syncthingDeviceID: String?
    var publicKey: Data?
    var publicKeyFingerprint: String?
    var capabilities: Set<DeviceCapability>
    var trustState: DeviceTrustState
    var connectionState: DeviceConnectionState
    var connectionType: String? = nil
    var isLocalConnection: Bool? = nil
    /// "USB cable" or "Thunderbolt Bridge" while the live connection runs over a
    /// cable (DEC-0037); nil otherwise.
    var cableTransport: String? = nil
    var lastSeen: Date?
    var hostedBytes: Int64

    /// The peer's own installation identifier, learned from its signed manifest
    /// when this device was admitted without a pairing envelope (local
    /// discovery). Deliberately separate from `id`, which is this Mac's local
    /// record key: reassigning it from peer-supplied manifest data let a peer
    /// re-key another device's record, and two records sharing an `id` collide
    /// in every id-keyed lookup here.
    var remoteInstallationID: UUID?

    var connectionTransportLabel: String {
        guard connectionState == .online else { return connectionState.label }
        if let cableTransport { return cableTransport }
        let normalizedType = connectionType?.lowercased() ?? ""
        if normalizedType.hasPrefix("relay-") { return "Relay" }
        if normalizedType.hasPrefix("quic-") {
            return isLocalConnection == true ? "Local network · QUIC" : "Direct remote · QUIC"
        }
        if normalizedType.hasPrefix("tcp-") {
            return isLocalConnection == true ? "Local network · TCP" : "Direct remote · TCP"
        }
        return "Connected · transport unknown"
    }
}

struct PendingDevice: Identifiable, Codable, Hashable, Sendable {
    var syncthingDeviceID: String
    var name: String
    var address: String?
    var discoveredAt: Date
    var id: String { syncthingDeviceID }
}

struct PendingFolder: Identifiable, Codable, Hashable, Sendable {
    var syncthingFolderID: String
    var name: String
    var offeredBySyncthingDeviceID: String
    var offeredAt: Date?
    var id: String { "\(syncthingFolderID):\(offeredBySyncthingDeviceID)" }
}

struct SyncFolder: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var syncthingFolderID: String
    var libraryID: UUID?
    var name: String
    var localURL: URL?
    var mode: SyncFolderMode
    var health: SyncFolderHealth
    var progress: Double
    var totalBytes: Int64
    var totalItems: Int
    var sharedWithDeviceIDs: [UUID]
    var conflictCount: Int
    var isPaused: Bool
    var isRemoteOnly: Bool
    var isShareFolder: Bool = false
    var lastUpdatedAt: Date?
    /// A local media library that has not been added to Syncthing yet. This is
    /// kept on the row model so Sync can present one unified list without
    /// changing the persisted folder configuration.
    var isLocalOnly: Bool = false
    /// Every device this folder syncs with, not only paired ones: a device that
    /// joined by share key is never in the paired list.
    var peerCounts = SyncFolderPeerCounts()
    /// On iPhone and iPad, why a joined folder cannot sync with its source (DEC-0029).
    var sourceWait: SyncFolderSourceWait?
    /// Only chosen files download; the rest stay online only (DEC-0031).
    var isSelective = false
    /// Folder-relative paths chosen for download in a selective folder.
    var selectedPaths: [String] = []
    /// Paths made online only inside chosen directories (DEC-0032).
    var onlineOnlyPaths: [String] = []
    /// Bytes this device still has to download for the folder.
    var needBytes: Int64 = 0
    /// Bytes on this device, read only for a selective folder; nil when not known.
    var localBytes: Int64?
    /// Files this device still has to download for the folder (DEC-0044).
    var needFiles: Int = 0
    /// Hidden from Folders and Media until private mode is unlocked (DEC-0033).
    var isPrivate = false
    /// What the folder is busy with, drawn as a fill across its row (DEC-0038).
    var activity: SyncFolderActivity = .idle
    /// Set for a folder of work in progress (DEC-0040).
    var project: ProjectFolderSettings?
    /// Set while an agent holds the folder still (DEC-0040).
    var agentHold: SyncFolderAgentHold?
    /// The color group the folder is listed under (DEC-0042).
    var groupID: UUID?
    /// The folder is on a drive or card that is not connected now. That is not a
    /// problem: it syncs again once the drive is back (DEC-0054).
    var isDriveDisconnected = false

    /// Something the owner should look at.
    var needsAttention: Bool {
        if conflictCount > 0 { return true }
        switch health {
        case .needsAttention, .stale: return true
        case .unavailable: return !isDriveDisconnected
        default: return false
        }
    }
}

/// A named color that folders are organised by, like a Transmission group
/// (DEC-0042). Devices that share a folder agree on its group (DEC-0043). It
/// changes nothing about what syncs.
struct SyncFolderGroup: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// sRGB as "RRGGBB".
    var colorHex: String
    /// When the name or color last changed, in milliseconds since 1970; nil for an
    /// untouched default. The newer version wins between devices (DEC-0043).
    var changedAt: Int64?

    /// What a device starts with. The identifiers are fixed, so a folder can
    /// point at a default group before the list has ever been saved.
    static let defaults: [SyncFolderGroup] = [
        ("Red", "FF3B30"), ("Orange", "FF9500"), ("Yellow", "FFCC00"), ("Green", "34C759"),
        ("Blue", "007AFF"), ("Purple", "AF52DE"), ("Gray", "8E8E93"),
        // Added by DEC-0048. Only ever append: the position makes the identifier.
        ("Pink", "FF6FB5"), ("Teal", "1F7A8C"), ("Indigo", "4B3FBF"), ("Brown", "A2845E"),
        ("Mint", "3FD6B8"), ("Cyan", "55BEF0"), ("Lime", "B6DB2F"), ("Peach", "FFB491"), ("Lavender", "C3B1F7")
    ].enumerated().map { index, group in
        SyncFolderGroup(
            id: UUID(uuid: (0x4D, 0x69, 0x73, 0x73, 0x69, 0x70, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(index + 1))),
            name: group.0,
            colorHex: group.1
        )
    }
    static let paletteVersion = 2
    /// The defaults every version before the palette was numbered had.
    static let firstPalette = Set(defaults.prefix(7).map(\.id))

    /// A color no group uses yet, for a new one.
    static func unusedColorHex(among groups: [SyncFolderGroup]) -> String {
        let used = Set(groups.map { $0.colorHex.uppercased() })
        if let color = defaults.map(\.colorHex).first(where: { !used.contains($0) }) { return color }
        // The default colors are groups from the start, so this is the usual
        // case: the color that differs most from every color in use.
        let taken = used.compactMap(channels)
        let shades: [(saturation: Double, brightness: Double)] = [(0.75, 0.92), (0.45, 0.95), (0.85, 0.6)]
        var best: [Double] = [0.35, 0.78, 0.98]
        var bestDistance = -1.0
        for shade in shades {
            for step in 0..<36 {
                let color = rgb(hue: Double(step) / 36, saturation: shade.saturation, brightness: shade.brightness)
                let nearest = taken.map { distance(color, $0) }.min() ?? 0
                if nearest > bestDistance { (best, bestDistance) = (color, nearest) }
            }
        }
        return best.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }

    private static func distance(_ first: [Double], _ second: [Double]) -> Double {
        var sum = 0.0
        for (one, other) in zip(first, second) { sum += (one - other) * (one - other) }
        return sum
    }

    private static func channels(_ hex: String) -> [Double]? {
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        return [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255 }
    }

    private static func rgb(hue: Double, saturation: Double, brightness: Double) -> [Double] {
        [5.0, 3.0, 1.0].map { offset in
            let k = (offset + hue * 6).truncatingRemainder(dividingBy: 6)
            return brightness * (1 - saturation * max(0, min(k, 4 - k, 1)))
        }
    }
}

/// Which agents hold a folder, for its row. The engine reports such a folder as
/// paused; `isPausedByOwner` says whether it stays paused once they finish.
struct SyncFolderAgentHold: Codable, Hashable, Sendable {
    var agents: [String]
    var isPausedByOwner: Bool

    var label: String {
        let names = Set(agents)
        if names.count == 1, let name = names.first, name != "Agent" { return "\(name) working" }
        return agents.count == 1 ? "Agent working" : "\(agents.count) agents working"
    }
}

/// What a folder is busy with right now, for the progress fill on its row
/// (DEC-0038). Each phase shows only what the engine really reports.
enum SyncFolderActivity: Codable, Hashable, Sendable {
    case idle
    /// Reading this device's files to index them. The fraction is the share of
    /// bytes read so far, once the engine reports it.
    case indexing(fraction: Double?)
    /// Other devices' file lists are arriving. The engine knows no total, so
    /// only the count listed so far is shown, never a percentage.
    case receivingFileList(items: Int)
    /// Downloading. The fraction is the share of what was left to download when
    /// this run started, so choosing one file in a huge folder still fills.
    case downloading(fraction: Double)

    /// How full the row is; nil for a phase with no known total.
    var fraction: Double? {
        switch self {
        case .idle: nil
        case let .indexing(fraction): fraction.map { min(1, max(0, $0)) }
        case .receivingFileList: nil
        case let .downloading(fraction): min(1, max(0, fraction))
        }
    }

    var isActive: Bool { self != .idle }

    /// "Indexing 42%", "Receiving file list · 12,340 items", "Downloading 7%".
    var label: String {
        switch self {
        case .idle: ""
        case let .indexing(fraction):
            fraction.map { "Indexing \(Self.percent($0))" } ?? "Indexing"
        case let .receivingFileList(items):
            items > 0 ? "Receiving file list · \(items.formatted()) items" : "Receiving file list"
        case let .downloading(fraction):
            "Downloading \(Self.percent(fraction))"
        }
    }

    private static func percent(_ fraction: Double) -> String {
        "\(Int((min(1, max(0, fraction)) * 100).rounded(.down)))%"
    }
}

/// A file or directory in a synced folder as its peers have it (DEC-0031).
struct RemoteFolderEntry: Identifiable, Hashable, Sendable {
    var relativePath: String
    var name: String
    var isDirectory: Bool
    var byteCount: Int64
    var modifiedAt: Date?
    /// For an item that downloads but is not on this device yet: where its
    /// download stands. Nil when unknown or not applicable.
    var transfer: RemoteTransferState?

    var id: String { relativePath }
}

/// Where a wanted item's download stands (DEC-0015's per-item states).
enum RemoteTransferState: Hashable, Sendable {
    /// Bytes are arriving now.
    case downloading
    /// In the queue; a connected device has it.
    case queued
    /// No connected device has it, so nothing can download until one connects.
    case waitingForDevice
}

enum SyncFolderSourceWait: Codable, Hashable, Sendable {
    /// The source is not connected. It may simply have Mississipeer closed.
    case away(sourceName: String)
    /// The source is connected and does not share this folder with this device:
    /// it has not admitted the device yet, or has refused or removed it.
    case notAdmitted(sourceName: String)

    var message: String {
        switch self {
        case let .away(name):
            "Waiting for \(name). Open Mississipeer on it to continue."
        case let .notAdmitted(name):
            "\(name) has not let this device in. If this continues, it may have stopped new devices or removed this one."
        }
    }
}

/// How a connected peer is reached, for the connection icon (DEC-0037).
enum PeerTransport: String, Codable, Hashable, Sendable, CaseIterable, Comparable {
    /// A USB cable to an iPhone/iPad, or Thunderbolt Bridge between Macs.
    case cable
    /// Wi-Fi or another local network (including Personal Hotspot).
    case localNetwork
    /// Over the internet, directly or through a relay.
    case internet

    var symbol: String {
        switch self {
        case .cable: "cable.connector.horizontal"
        case .localNetwork: "wifi"
        case .internet: "globe"
        }
    }

    var label: String {
        switch self {
        case .cable: "Cable"
        case .localNetwork: "Wi-Fi or local network"
        case .internet: "Internet"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

struct SyncFolderPeerCounts: Codable, Hashable, Sendable {
    var online = 0
    var total = 0
    /// How the online peers are reached; empty when none is online.
    var transports: Set<PeerTransport> = []

    init() {}

    init(sharedWith: [String], localDeviceID: String?, connectedDeviceIDs: Set<String>) {
        self.init(
            sharedWith: sharedWith,
            localDeviceID: localDeviceID,
            connections: Dictionary(uniqueKeysWithValues: connectedDeviceIDs.map { ($0, PeerTransport.localNetwork) })
        )
        transports = []
    }

    init(sharedWith: [String], localDeviceID: String?, connections: [String: PeerTransport]) {
        var peers = Set(sharedWith)
        if let localDeviceID { peers.remove(localDeviceID) }
        total = peers.count
        let online = peers.filter { connections[$0] != nil }
        self.online = online.count
        transports = Set(online.compactMap { connections[$0] })
    }
}

struct SyncSnapshot: Codable, Hashable, Sendable {
    var serviceState: BackgroundServiceState
    var backgroundSyncEnabled: Bool
    var isHomeHub: Bool
    var overallStatus: SyncStatus
    var localSyncthingDeviceID: String?
    var syncthingVersion: String?
    var folders: [SyncFolder]
    var devices: [PairedDevice]
    var pendingDevices: [PendingDevice]
    var pendingFolders: [PendingFolder]
    var provisionalShareDevices: [ShareProvisionalDevice]
    var pendingShareOperations: [PendingShareOperationSummary] = []
    /// The login item that keeps sync running after quit awaits approval in
    /// System Settings. Sync itself may still be running for the open app.
    var backgroundApprovalRequired = false
    var errorMessage: String?
    var updatedAt: Date
    /// Current download speed across all connections, smoothed (bytes/s).
    var downloadBytesPerSecond: Double?
    /// The speed of the most recent active transfer, kept while idle so a
    /// download that has not started yet can still get a time estimate.
    var recentDownloadBytesPerSecond: Double?
    /// The color groups of this device, in the owner's order (DEC-0042).
    var folderGroups: [SyncFolderGroup] = []

    /// The rate to estimate with: the current one while data is moving,
    /// otherwise the last measured one.
    var estimateBytesPerSecond: Double? {
        if let current = downloadBytesPerSecond, current >= TransferEstimate.minimumRate { return current }
        return recentDownloadBytesPerSecond
    }

    static let disabled = SyncSnapshot(
        serviceState: .disabled,
        backgroundSyncEnabled: false,
        isHomeHub: false,
        overallStatus: .offline,
        localSyncthingDeviceID: nil,
        syncthingVersion: nil,
        folders: [],
        devices: [],
        pendingDevices: [],
        pendingFolders: [],
        provisionalShareDevices: [],
        pendingShareOperations: [],
        errorMessage: nil,
        updatedAt: Date()
    )
}

struct PairingEnvelope: Codable, Hashable, Sendable {
    static let currentVersion = 1

    var version: Int
    var installationID: UUID
    var displayName: String
    var platform: DevicePlatform
    var role: DeviceRole
    var publicKey: Data
    var capabilities: Set<DeviceCapability>
    var syncthingDeviceID: String?
    var controlFolderID: String?

    func encodedURL() throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(self).base64URLEncodedString()
        guard let URL = URL(string: "mississipeer://pair?v=\(version)&data=\(payload)") else {
            throw PairingError.invalidPayload
        }
        return URL
    }

    static func decode(from URL: URL) throws -> PairingEnvelope {
        guard URL.scheme?.lowercased() == "mississipeer", URL.host?.lowercased() == "pair",
              let components = URLComponents(url: URL, resolvingAgainstBaseURL: false),
              let encoded = components.queryItems?.first(where: { $0.name == "data" })?.value,
              let data = Data(base64URLEncoded: encoded) else {
            throw PairingError.invalidPayload
        }
        let envelope = try JSONDecoder().decode(PairingEnvelope.self, from: data)
        guard envelope.version == currentVersion, envelope.publicKey.count == 32 else {
            throw PairingError.unsupportedVersion
        }
        return envelope
    }
}

enum PairingError: LocalizedError {
    case invalidPayload
    case unsupportedVersion
    case signatureInvalid
    case identityChanged
    case replayedManifest
    /// A pairing code claimed an identity this Mac already trusts but presented a
    /// different public key. Accepting it would evict the trusted device.
    case identityConflict(deviceName: String)
    case selfPairing

    var errorDescription: String? {
        switch self {
        case .invalidPayload: "This pairing code is not valid."
        case .unsupportedVersion: "This pairing code was created by an incompatible version of Mississipeer."
        case .signatureInvalid: "The device status signature could not be verified."
        case .identityChanged: "The device identity changed and must be paired again."
        case .replayedManifest: "An older device status update was ignored."
        case let .identityConflict(deviceName):
            "This code claims to be \(deviceName), which this Mac already trusts with a different key. If that Mac was reinstalled, remove it from Trusted Devices first, then pair again."
        case .selfPairing: "This is this Mac's own pairing code."
        }
    }
}

struct DeviceManifestFolder: Codable, Hashable, Sendable {
    var id: UUID
    var syncthingFolderID: String
    var name: String
    var mode: SyncFolderMode
    var memberSyncthingDeviceIDs: [String]
    var totalBytes: Int64
    var totalItems: Int
    var progress: Double
    var health: SyncFolderHealth
    var conflictCount: Int
}

struct DeviceManifestDevice: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var role: DeviceRole
    var platform: DevicePlatform
    var syncthingDeviceID: String?
    var connectionState: DeviceConnectionState
}

struct DeviceManifest: Codable, Hashable, Sendable {
    var version: Int
    var sequence: UInt64
    var emittedAt: Date
    var installationID: UUID
    var displayName: String
    var syncthingDeviceID: String
    var publicKey: Data
    var devices: [DeviceManifestDevice]
    var folders: [DeviceManifestFolder]

    func canonicalData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

struct SignedDeviceManifest: Codable, Hashable, Sendable {
    var manifest: DeviceManifest
    var signature: Data
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded value: String) {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64.append(String(repeating: "=", count: (4 - base64.count % 4) % 4))
        self.init(base64Encoded: base64)
    }
}

/// A rough time left for a transfer from the measured download speed.
enum TransferEstimate {
    /// Below this rate (bytes per second) no estimate is shown; a trickle would
    /// give a meaningless "days left".
    static let minimumRate: Double = 1_024

    static func seconds(remainingBytes: Int64, bytesPerSecond: Double?) -> TimeInterval? {
        guard remainingBytes > 0, let rate = bytesPerSecond, rate >= minimumRate else { return nil }
        return Double(remainingBytes) / rate
    }

    /// "less than a minute", "about 4 min", "about 2 hrs, 10 min".
    static func text(remainingBytes: Int64, bytesPerSecond: Double?) -> String? {
        guard let seconds = seconds(remainingBytes: remainingBytes, bytesPerSecond: bytesPerSecond) else { return nil }
        if seconds < 60 { return "less than a minute" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = seconds >= 3_600 ? [.day, .hour, .minute] : [.minute]
        guard let value = formatter.string(from: seconds.rounded()) else { return nil }
        return "about \(value)"
    }

    /// "2.4 MB/s".
    static func rateText(_ bytesPerSecond: Double) -> String {
        "\(ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file))/s"
    }
}

extension SyncSnapshot {
    /// The snapshot the interface may show while private mode is locked
    /// (DEC-0033): private folders are removed, so every list built from it,
    /// and every media library bound to those folders, leaves them out.
    func hidingPrivateFolders() -> SyncSnapshot {
        guard folders.contains(where: \.isPrivate) else { return self }
        var visible = self
        visible.folders = folders.filter { !$0.isPrivate }
        return visible
    }

    var hasPrivateFolders: Bool { folders.contains(where: \.isPrivate) }

    /// How the peers of the folders in this snapshot are reached (DEC-0037). Built
    /// from the folders, so a locked private folder's peers never show here.
    var connectionTransports: Set<PeerTransport> {
        folders.reduce(into: Set<PeerTransport>()) { $0.formUnion($1.peerCounts.transports) }
    }
}
