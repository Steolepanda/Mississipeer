import Foundation
import PeerSyncKit

/// The app's files the helper reads and writes, besides the engine's own.
enum AgentPaths {
    static let syncDirectory = PeerSyncNames.mississipeer.syncDirectory
    static let configurationFile = syncDirectory.appendingPathComponent("configuration.json")
    static let configurationBackupFile = syncDirectory.appendingPathComponent("configuration.json.backup")
    static let configurationLockFile = syncDirectory.appendingPathComponent("configuration.json.lock")
    static let localTestIdentityFile = syncDirectory.appendingPathComponent("local-test-identity.json")
    static let sequenceFile = syncDirectory.appendingPathComponent("manifest-sequence.txt")
    static let manifestDirectory = syncDirectory.appendingPathComponent("Control/manifests", isDirectory: true)
}

/// Reads and rewrites the app's `configuration.json` under its lock.
enum AgentConfigurationFile {
    static func load() -> AgentConfiguration? {
        guard FileManager.default.fileExists(atPath: AgentPaths.configurationFile.path) else { return nil }
        return try? ConfigurationFileLock.withLock(at: AgentPaths.configurationLockFile) {
            try JSONDecoder.agent.decode(
                AgentConfiguration.self,
                from: Data(contentsOf: AgentPaths.configurationFile)
            )
        }
    }

    static func loadHoldFolderFacts() -> [AgentHoldFolderFacts]? {
        struct Document: Decodable { var folders: [AgentHoldFolderFacts] }
        guard FileManager.default.fileExists(atPath: AgentPaths.configurationFile.path) else { return nil }
        return try? ConfigurationFileLock.withLock(at: AgentPaths.configurationLockFile) {
            try JSONDecoder.agent.decode(Document.self, from: Data(contentsOf: AgentPaths.configurationFile)).folders
        }
    }

    static func mutate(_ mutation: (inout AgentConfiguration) throws -> Void) throws {
        try ConfigurationFileLock.withLock(at: AgentPaths.configurationLockFile) {
            guard FileManager.default.fileExists(atPath: AgentPaths.configurationFile.path) else { return }
            let original = try Data(contentsOf: AgentPaths.configurationFile)
            var configuration = try JSONDecoder.agent.decode(AgentConfiguration.self, from: original)
            try mutation(&configuration)
            try saveLocked(configuration, preservingKeysFrom: original)
        }
    }

    private static func saveLocked(_ configuration: AgentConfiguration, preservingKeysFrom original: Data? = nil) throws {
        try FileManager.default.createDirectory(at: AgentPaths.syncDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: AgentPaths.configurationFile.path) {
            try? FileManager.default.removeItem(at: AgentPaths.configurationBackupFile)
            try? FileManager.default.copyItem(at: AgentPaths.configurationFile, to: AgentPaths.configurationBackupFile)
        }
        var encoded = try JSONEncoder.agent.encode(configuration)
        if let original {
            encoded = try Self.preservingUnmodelledKeys(from: original, in: encoded)
        }
        try encoded.write(
            to: AgentPaths.configurationFile,
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
    }

    /// See `ConfigurationDocumentMerge` for why this is required: the helper
    /// models only part of the app's configuration, so a plain
    /// decode-mutate-encode deleted app-only fields on every admit, enroll, or
    /// revoke pass.
    static func preservingUnmodelledKeys(from original: Data, in encoded: Data) throws -> Data {
        try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: original,
            in: encoded,
            modelledKeys: Set(AgentConfiguration.CodingKeys.allCases.map(\.stringValue)),
            modelledFolderKeys: Set(AgentFolder.CodingKeys.allCases.map(\.stringValue))
        )
    }
}

/// The part of `configuration.json` the helper needs. Every other key survives a rewrite.
struct AgentConfiguration: Codable {
    var version: Int
    var preferences: AgentPreferences
    var folders: [AgentFolder]
    var controlFolderID: String?
    var pairedDevices: [AgentPairedDevice]
    var shares: [ManagedShareRecord]
    var pendingShareOperations: [SharePendingOperation]
    var provisionalShareDevices: [ShareProvisionalDevice]

    // Not `private`: the supervisor's unknown-key preservation needs the list.
    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, preferences, folders, controlFolderID, pairedDevices, shares, pendingShareOperations, provisionalShareDevices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        preferences = try container.decodeIfPresent(AgentPreferences.self, forKey: .preferences) ?? AgentPreferences()
        folders = try container.decodeIfPresent([AgentFolder].self, forKey: .folders) ?? []
        controlFolderID = try container.decodeIfPresent(String.self, forKey: .controlFolderID)
        pairedDevices = try container.decodeIfPresent([AgentPairedDevice].self, forKey: .pairedDevices) ?? []
        shares = try container.decodeIfPresent([ManagedShareRecord].self, forKey: .shares) ?? []
        pendingShareOperations = try container.decodeIfPresent([SharePendingOperation].self, forKey: .pendingShareOperations) ?? []
        provisionalShareDevices = try container.decodeIfPresent([ShareProvisionalDevice].self, forKey: .provisionalShareDevices) ?? []
    }
}
extension AgentConfiguration: ShareEnrollmentDocument {
    var pairedSyncthingDeviceIDs: Set<String> { Set(pairedDevices.compactMap(\.syncthingDeviceID)) }

    func shareFolderFacts(recordID: UUID) -> ShareEnrollmentFolderFacts? {
        guard let folder = folders.first(where: { $0.id == recordID }) else { return nil }
        return ShareEnrollmentFolderFacts(
            name: folder.name,
            path: folder.localURL?.path ?? "",
            syncthingType: folder.mode == .sendReceive ? "sendreceive" : "sendonly",
            sharedWithSyncthingDeviceIDs: folder.sharedWithSyncthingDeviceIDs
        )
    }

    mutating func addShareMember(_ deviceID: String, toFolderRecordID recordID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == recordID }),
              !folders[index].sharedWithSyncthingDeviceIDs.contains(deviceID) else { return }
        folders[index].sharedWithSyncthingDeviceIDs.append(deviceID)
    }

    mutating func removeShareMember(_ deviceID: String, fromFolderRecordID recordID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == recordID }) else { return }
        folders[index].sharedWithSyncthingDeviceIDs.removeAll { $0 == deviceID }
    }
}

struct AgentPreferences: Codable {
    var backgroundSyncEnabled = false
    var isHomeHub = false
    var remoteConnectivityEnabled = true
    var onboardingCompleted = false
}
struct AgentFolder: Codable {
    var id: UUID
    var syncthingFolderID: String
    var libraryID: UUID?
    var name: String
    var localURL: URL?
    var mode: AgentFolderMode
    var sharedWithSyncthingDeviceIDs: [String]
    var isControlFolder: Bool
    var createdAt: Date
    var shareID: UUID?
    var isShareFolder: Bool

    // Not `private`: the supervisor's unknown-key preservation needs the list.
    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, syncthingFolderID, libraryID, name, localURL, mode
        case sharedWithSyncthingDeviceIDs, isControlFolder, createdAt, shareID, isShareFolder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        syncthingFolderID = try container.decode(String.self, forKey: .syncthingFolderID)
        libraryID = try container.decodeIfPresent(UUID.self, forKey: .libraryID)
        name = try container.decode(String.self, forKey: .name)
        localURL = try container.decodeIfPresent(URL.self, forKey: .localURL)
        mode = try container.decode(AgentFolderMode.self, forKey: .mode)
        sharedWithSyncthingDeviceIDs = try container.decodeIfPresent([String].self, forKey: .sharedWithSyncthingDeviceIDs) ?? []
        isControlFolder = try container.decodeIfPresent(Bool.self, forKey: .isControlFolder) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date.distantPast
        shareID = try container.decodeIfPresent(UUID.self, forKey: .shareID)
        isShareFolder = (try container.decodeIfPresent(Bool.self, forKey: .isShareFolder)) ?? (shareID != nil)
    }
}
enum AgentFolderMode: String, Codable { case sendOnly, receiveOnly, sendReceive }
enum AgentDeviceRole: String, Codable { case homeHub = "Home Hub", player = "Player Device", fullLibrary = "Full Library", encryptedMirror = "Encrypted Mirror" }
enum AgentDevicePlatform: String, Codable { case macOS, iOS, iPadOS, unknown }
enum AgentConnectionState: String, Codable { case online, offline, paused, unknown }
enum AgentDeviceCapability: String, Codable { case syncthing, homeHub, mediaGatewayV1 }
enum AgentDeviceTrustState: String, Codable { case local, trusted, pending, rejected }
struct AgentPairedDevice: Codable {
    var id: UUID
    var name: String
    var role: AgentDeviceRole
    var platform: AgentDevicePlatform
    var syncthingDeviceID: String?
    var publicKey: Data?
    var publicKeyFingerprint: String?
    var capabilities: Set<AgentDeviceCapability>
    var trustState: AgentDeviceTrustState
    var connectionState: AgentConnectionState
    var connectionType: String?
    var isLocalConnection: Bool?
    var lastSeen: Date?
    var hostedBytes: Int64
}

extension JSONEncoder {
    static var agent: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
extension JSONDecoder {
    static var agent: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
