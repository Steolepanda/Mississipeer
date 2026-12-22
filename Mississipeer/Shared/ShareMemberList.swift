import CryptoKit
import Foundation
import PeerSyncKit

/// The devices a share's source has let in, signed by the source, so that they
/// can sync with each other while the source is away (DEC-0047).
///
/// It travels like a folder color (DEC-0043): as the label of an engine folder
/// that is always paused, has no files and is never accepted. Members read it
/// from the engine's list of offered folders.
struct ShareMemberList: Codable, Equatable, Sendable {
    /// Begins with the color prefix on purpose: a version from before DEC-0047
    /// then ignores the list instead of offering it as a folder.
    static let folderIDPrefix = "mississipeer-color-members."
    static let maximumLabelLength = 8_192
    static let maximumMembers = 64
    /// A list dated further ahead than this comes from a wrong clock. Taking it
    /// would make every later list look older.
    static let maximumClockLead: Int64 = 24 * 60 * 60 * 1_000
    private static let labelPrefix = "mississipeer-members:"

    var version = 1
    var shareID: UUID
    var syncthingFolderID: String
    /// Engine device IDs, sorted. The source itself is not listed.
    var members: [String]
    /// Milliseconds since 1970. A member takes only a newer list than the one it has.
    var issuedAt: Int64
    var signature: Data

    init(
        shareID: UUID,
        syncthingFolderID: String,
        members: some Sequence<String>,
        issuedAt: Int64,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws {
        self.shareID = shareID
        self.syncthingFolderID = syncthingFolderID
        self.members = Self.normalized(members)
        self.issuedAt = issuedAt
        signature = Data()
        signature = try privateKey.signature(for: signedBytes)
    }

    static func normalized(_ members: some Sequence<String>) -> [String] {
        Array(Set(members).sorted().prefix(maximumMembers))
    }

    static func folderID(for syncthingFolderID: String) -> String { folderIDPrefix + syncthingFolderID }

    static func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }

    func label() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Self.labelPrefix + (try encoder.encode(self)).base64EncodedString()
    }

    /// Nil unless the label is a well-formed list for this share, signed with the
    /// key in the share's invite.
    init?(label: String, shareID: UUID, syncthingFolderID: String, sourcePublicKey: Data, now: Date = Date()) {
        guard label.utf8.count <= Self.maximumLabelLength, label.hasPrefix(Self.labelPrefix),
              let data = Data(base64Encoded: String(label.dropFirst(Self.labelPrefix.count))),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.version == 1,
              decoded.shareID == shareID,
              decoded.syncthingFolderID == syncthingFolderID,
              decoded.members == Self.normalized(decoded.members),
              decoded.members.allSatisfy(SyncthingDeviceIDValidator.isValid),
              (1...(Self.milliseconds(now) + Self.maximumClockLead)).contains(decoded.issuedAt),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: sourcePublicKey),
              key.isValidSignature(decoded.signature, for: decoded.signedBytes) else { return nil }
        self = decoded
    }

    /// One field per line. None can contain a line break: folder and device IDs
    /// are validated before they are used.
    private var signedBytes: Data {
        Data((["mississipeer-share-members-v\(version)", shareID.uuidString, syncthingFolderID, String(issuedAt)] + members)
            .joined(separator: "\n").utf8)
    }
}
