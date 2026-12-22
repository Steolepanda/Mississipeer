import CryptoKit
import Foundation
import PeerSyncKit

// The signed formats (`ShareInvite`, `ShareJoinProof`), `SharePermission` and the ID
// validators live in PeerSyncKit (DEC-0041 step 5). Mississipeer keeps its names, its
// user-facing text, share records, pending operations and recipient names here.

extension SharePermission {
    var label: String {
        switch self {
        case .readOnly: "Read Only"
        case .readWrite: "Read & Write"
        }
    }
}

extension ShareInvite {
    func encodedURL() throws -> URL { try encodedURL(names: .mississipeer) }

    static func decode(from text: String) throws -> ShareInvite {
        try decode(from: text, names: .mississipeer)
    }

    static func decode(from URL: URL) throws -> ShareInvite {
        try decode(from: URL, names: .mississipeer)
    }

    func redactedDescription() -> String {
        "Share \(shareID.uuidString.prefix(8)) · \(folderName) · \(permission.label) · key hidden"
    }
}

extension ShareJoinProof {
    static let labelPrefix = PeerSyncNames.mississipeer.proofLabelPrefix

    func encodedPendingLabel() throws -> String { try encodedPendingLabel(names: .mississipeer) }

    /// `now` is only for a caller that needs an aged proof's contents, such as a
    /// recipient deciding to replace it. A source must keep the default.
    static func decodePendingLabel(_ label: String, now: Date = Date()) throws -> ShareJoinProof {
        try decodePendingLabel(label, names: .mississipeer, now: now)
    }

    /// True for any proof label, including an expired one.
    static func isPendingLabel(_ label: String) -> Bool { isPendingLabel(label, names: .mississipeer) }
}

extension SyncthingFolderIDError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .malformed: "This share uses a folder identifier Mississipeer cannot accept."
        case .alreadyManaged: "This share reuses a folder identifier already managed by Mississipeer. Nothing was changed."
        }
    }
}

extension ShareInviteError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidPayload: "This Mississipeer share key is not valid."
        case .invalidField: "This share key contains an invalid field."
        case .unsupportedVersion: "This share key was created by an incompatible version of Mississipeer."
        case .signatureInvalid: "The source signature on this share key is invalid."
        case .expired: "This share key has expired. Ask the device that shared it for a new key."
        case .payloadTooLarge: "This share key is too large to process safely."
        }
    }
}

extension ShareJoinProofError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidPayload: "The share enrollment proof is invalid."
        case .unsupportedVersion: "The share enrollment proof uses an unsupported version."
        case .signatureInvalid: "The share enrollment proof signature is invalid."
        case .capabilityMismatch: "The share enrollment proof does not match this key."
        case .bindingMismatch: "The share enrollment proof is for a different share or device."
        case .expired: "The share enrollment proof has expired."
        case .replayedNonce: "This share enrollment proof has already been used."
        case .revokedDevice: "This device was revoked from the share."
        case .recipientNotAllowed: "This share is no longer accepting this enrollment."
        case .payloadTooLarge: "The share enrollment proof is too large."
        }
    }
}

enum ShareEnrollmentState: String, Codable, Hashable, Sendable {
    case pending
    case active
    case revoked
    case expired
    case rejected
}

enum ShareSourceMode: String, Codable, Hashable, Sendable {
    case sendOnly
    case sendReceive

    var syncthingValue: String {
        switch self {
        case .sendOnly: "sendonly"
        case .sendReceive: "sendreceive"
        }
    }
}

struct ShareEnrollment: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var recipientInstallationID: UUID
    var recipientName: String
    var recipientPublicKey: Data
    var recipientSyncthingDeviceID: String
    var intendedPermission: SharePermission
    var state: ShareEnrollmentState
    var joinedAt: Date?
    var revokedAt: Date?
    var lastProofNonce: Data?
    var lastUpdatedAt: Date
    /// Persisted authorization makes the helper restart-safe between the
    /// configuration mutation and Syncthing's REST mutation.
    var proof: ShareJoinProof?

    private enum CodingKeys: String, CodingKey {
        case id, recipientInstallationID, recipientName, recipientPublicKey,
             recipientSyncthingDeviceID, intendedPermission, state, joinedAt,
             revokedAt, lastProofNonce, lastUpdatedAt, proof
    }

    init(
        id: UUID,
        recipientInstallationID: UUID,
        recipientName: String,
        recipientPublicKey: Data,
        recipientSyncthingDeviceID: String,
        intendedPermission: SharePermission,
        state: ShareEnrollmentState,
        joinedAt: Date?,
        revokedAt: Date?,
        lastProofNonce: Data?,
        lastUpdatedAt: Date,
        proof: ShareJoinProof? = nil
    ) {
        self.id = id
        self.recipientInstallationID = recipientInstallationID
        self.recipientName = recipientName
        self.recipientPublicKey = recipientPublicKey
        self.recipientSyncthingDeviceID = recipientSyncthingDeviceID
        self.intendedPermission = intendedPermission
        self.state = state
        self.joinedAt = joinedAt
        self.revokedAt = revokedAt
        self.lastProofNonce = lastProofNonce
        self.lastUpdatedAt = lastUpdatedAt
        self.proof = proof
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        recipientInstallationID = try container.decode(UUID.self, forKey: .recipientInstallationID)
        recipientName = try container.decode(String.self, forKey: .recipientName)
        recipientPublicKey = try container.decode(Data.self, forKey: .recipientPublicKey)
        recipientSyncthingDeviceID = try container.decode(String.self, forKey: .recipientSyncthingDeviceID)
        intendedPermission = try container.decode(SharePermission.self, forKey: .intendedPermission)
        state = try container.decode(ShareEnrollmentState.self, forKey: .state)
        joinedAt = try container.decodeIfPresent(Date.self, forKey: .joinedAt)
        revokedAt = try container.decodeIfPresent(Date.self, forKey: .revokedAt)
        lastProofNonce = try container.decodeIfPresent(Data.self, forKey: .lastProofNonce)
        lastUpdatedAt = try container.decode(Date.self, forKey: .lastUpdatedAt)
        proof = try container.decodeIfPresent(ShareJoinProof.self, forKey: .proof)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(recipientInstallationID, forKey: .recipientInstallationID)
        try container.encode(recipientName, forKey: .recipientName)
        try container.encode(recipientPublicKey, forKey: .recipientPublicKey)
        try container.encode(recipientSyncthingDeviceID, forKey: .recipientSyncthingDeviceID)
        try container.encode(intendedPermission, forKey: .intendedPermission)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(joinedAt, forKey: .joinedAt)
        try container.encodeIfPresent(revokedAt, forKey: .revokedAt)
        try container.encodeIfPresent(lastProofNonce, forKey: .lastProofNonce)
        try container.encode(lastUpdatedAt, forKey: .lastUpdatedAt)
        try container.encodeIfPresent(proof, forKey: .proof)
    }
}

extension ShareEnrollment {
    /// Syncthing's own short device ID (first seven characters). It tells two
    /// same-named recipients apart without showing the full device ID.
    var recipientShortDeviceID: String {
        ShareRecipientName.shortDeviceID(recipientSyncthingDeviceID)
    }
}

/// Derives a share recipient's label on the source from the name the recipient's
/// Syncthing announced in its hello. The signed proof carries no name, so the
/// label is unauthenticated and only ever a display hint.
enum ShareRecipientName {
    /// Older helpers stored this for every recipient.
    static let legacyPlaceholder = "Shared Mac"
    static let unnamed = "Unnamed device"
    static let maximumLength = 40
    private static let deviceKindNames: Set<String> = ["iPhone", "iPad"]

    /// Returns a short label, or `unnamed` when the announcement says nothing
    /// useful. Hostnames lose their domain (`Air.lan`, `mac.tailnet.ts.net`), and
    /// `localhost`, addresses, and the source's own name are rejected; a Simulator
    /// announces its host Mac's name.
    static func displayName(announced: String?, localName: String? = nil) -> String {
        guard let name = cleaned(announced) else { return unnamed }
        // A hostname equal to the source's is a Simulator announcing its host Mac.
        // "iPhone" and "iPad" are device kinds, so two iPhones share one honestly.
        if let local = cleaned(localName), local.caseInsensitiveCompare(name) == .orderedSame,
           !deviceKindNames.contains(name) {
            return unnamed
        }
        return name
    }

    /// The label an existing enrollment should change to after a fresh hello, or
    /// nil to keep it. An uninformative hello never replaces a real name, so a
    /// recipient that reconnects with a hostname of `localhost` keeps its label.
    static func refreshed(current: String, announced: String?, localName: String?) -> String? {
        let candidate = displayName(announced: announced, localName: localName)
        guard candidate != current else { return nil }
        if candidate == unnamed {
            return current == legacyPlaceholder ? unnamed : nil
        }
        return candidate
    }

    static func shortDeviceID(_ deviceID: String) -> String {
        String(deviceID.filter { $0.isLetter || $0.isNumber }.prefix(7)).uppercased()
    }

    private static func cleaned(_ raw: String?) -> String? {
        guard var name = raw?
            .filter({ !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) })
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if name == legacyPlaceholder { return nil }
        let isAddress = name.contains(":")
            || name.allSatisfy { $0.isNumber || $0 == "." }
        if isAddress { return nil }
        if !name.contains(" "), let firstLabel = name.split(separator: ".").first {
            name = String(firstLabel)
        }
        if name.lowercased() == "localhost" || name.isEmpty { return nil }
        return String(name.prefix(maximumLength))
    }
}

struct ShareProvisionalDevice: Codable, Hashable, Sendable, Identifiable {
    var syncthingDeviceID: String
    var name: String
    var discoveredAt: Date
    var lastSeenAt: Date
    var id: String { syncthingDeviceID }
}

struct ManagedShareRecord: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var folderRecordID: UUID
    var syncthingFolderID: String
    var folderName: String
    var sourceName: String
    var sourceInstallationID: UUID
    var sourceSyncthingDeviceID: String
    var readOnlyInvite: ShareInvite?
    var readWriteInvite: ShareInvite?
    var acceptedInvite: ShareInvite?
    var activePermission: SharePermission
    var acceptsNewRecipients: Bool
    var generation: UInt64
    var revokedSyncthingDeviceIDs: [String]
    var enrollments: [ShareEnrollment]
    /// On a device that joined: the other members, from the source's newest signed
    /// list, and when the source issued it (DEC-0047).
    var memberDeviceIDs: [String]?
    var memberListIssuedAt: Int64?

    var isRecipient: Bool { acceptedInvite != nil && readOnlyInvite == nil && readWriteInvite == nil }
    var sourceMode: ShareSourceMode { activePermission == .readWrite ? .sendReceive : .sendOnly }

    func invite(for permission: SharePermission) -> ShareInvite? {
        permission == .readOnly ? readOnlyInvite : readWriteInvite
    }

    func permission(forVariantID variantID: UUID) -> SharePermission? {
        if readOnlyInvite?.variantID == variantID { return .readOnly }
        if readWriteInvite?.variantID == variantID { return .readWrite }
        return nil
    }

    func canAccept(_ permission: SharePermission) -> Bool {
        acceptsNewRecipients && (permission == .readOnly || activePermission == .readWrite)
    }
}

enum PendingShareOperationKind: String, Codable, Hashable, Sendable {
    case addFolder
    case enterKey
}

enum PendingShareOperationState: Codable, Hashable, Sendable {
    case waiting
    case failed(message: String)

    var label: String {
        switch self {
        case .waiting: "Waiting for sync to start"
        case .failed: "Could not resume"
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// A deliberately redacted view of a queued share operation. It contains no
/// URL, capability, invite, or key material and is safe to publish in UI and
/// diagnostics.
struct PendingShareOperationSummary: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var kind: PendingShareOperationKind
    var folderName: String
    var destinationName: String?
    var state: PendingShareOperationState

    var displayName: String {
        destinationName.map { "\(folderName) → \($0)" } ?? folderName
    }
}

extension PendingShareOperationSummary {
    static let safeFailureMessage = "The queued share couldn't be completed. Check the share and try again."

    /// Converts persisted operations into the redacted state published to
    /// views and diagnostics. Persisted URLs and invite payloads never leave
    /// this mapping boundary.
    static func make(
        from operations: [SharePendingOperation],
        errors: [String: String] = [:]
    ) -> [PendingShareOperationSummary] {
        operations.compactMap { operation in
            let redacted = operation.redactedSummary
            let state: PendingShareOperationState
            if errors[operation.id] != nil {
                // Persisted errors are private history and may contain a path,
                // address, key, or peer ID. Publish only this fixed summary.
                state = .failed(message: safeFailureMessage)
            } else {
                state = .waiting
            }
            return PendingShareOperationSummary(
                id: operation.redactedID,
                kind: redacted.kind,
                folderName: redacted.folderName,
                destinationName: redacted.destinationName,
                state: state
            )
        }
    }
}

enum SharePendingOperation: Codable, Hashable, Sendable, Identifiable {
    case create(URL)
    case join(ShareInvite, URL)

    var id: String {
        switch self {
        case let .create(URL): "create:\(URL.standardizedFileURL.path)"
        case let .join(invite, URL): "join:\(invite.shareID.uuidString):\(URL.standardizedFileURL.path)"
        }
    }

    var kind: PendingShareOperationKind {
        switch self {
        case .create: .addFolder
        case .join: .enterKey
        }
    }

    /// Stable opaque identifier for UI actions. The persisted operation's
    /// normal `id` intentionally remains path-based for de-duplication, but it
    /// must not escape through a published summary.
    var redactedID: String {
        let digest = SHA256.hash(data: Data(id.utf8))
        return Data(digest.prefix(12)).map { String(format: "%02x", $0) }.joined()
    }

    /// Return only user-facing names. Never expose the persisted URL or invite
    /// through summaries, logs, or diagnostics.
    var redactedSummary: (kind: PendingShareOperationKind, folderName: String, destinationName: String?) {
        switch self {
        case let .create(URL):
            return (.addFolder, URL.lastPathComponent.isEmpty ? "Folder" : URL.lastPathComponent, nil)
        case let .join(invite, URL):
            return (
                .enterKey,
                invite.folderName.isEmpty ? "Shared folder" : invite.folderName,
                URL.lastPathComponent.isEmpty ? "Destination" : URL.lastPathComponent
            )
        }
    }
}

enum SharePolicy {
    static func recipientFolderMode(for permission: SharePermission) -> String {
        permission.recipientFolderType
    }

    static func validateEnrollment(
        proof: ShareJoinProof,
        invite: ShareInvite,
        share: ManagedShareRecord,
        usedNonces: Set<Data> = [],
        now: Date = Date()
    ) throws {
        guard share.id == proof.shareID, share.syncthingFolderID == invite.syncthingFolderID,
              !share.revokedSyncthingDeviceIDs.contains(proof.recipientSyncthingDeviceID),
              share.canAccept(invite.permission) else {
            if share.revokedSyncthingDeviceIDs.contains(proof.recipientSyncthingDeviceID) {
                throw ShareJoinProofError.revokedDevice
            }
            throw ShareJoinProofError.recipientNotAllowed
        }
        guard !usedNonces.contains(proof.nonce) else { throw ShareJoinProofError.replayedNonce }
        try proof.verify(invite: invite, expectedSourceSyncthingDeviceID: share.sourceSyncthingDeviceID, now: now)
    }
}
