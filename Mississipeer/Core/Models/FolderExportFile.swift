import CommonCrypto
import CryptoKit
import Foundation
import PeerSyncKit
import Security
import UniformTypeIdentifiers

extension UTType {
    /// Declared in `ShareInfo.plist`, which also makes Mississipeer open it.
    static let mississipeerFolders = UTType(exportedAs: "com.steolepanda.mississipeer.folders", conformingTo: .data)
}

enum FolderExportError: LocalizedError, Equatable {
    case notAnExport
    case newerVersion
    case tooLarge
    case wrongPassword
    case nothingToExport
    case syncNotRunning
    case cannotRead
    case failed

    var errorDescription: String? {
        switch self {
        case .notAnExport: "This is not a Mississipeer export file, or it is damaged."
        case .newerVersion: "This file was made by a newer version of Mississipeer. Update Mississipeer on this device."
        case .tooLarge: "This file is too large to be a Mississipeer export file."
        case .wrongPassword: "The password is not right."
        case .nothingToExport: "None of these folders can be exported from this device."
        case .syncNotRunning: "Sync is not running yet. Try again in a moment."
        case .cannotRead: "The file could not be opened."
        case .failed: "The folders could not be exported. Try again."
        }
    }
}

/// Share keys for several folders in one file (DEC-0051). Every key is an ordinary
/// signed share key, so opening the file grants nothing a pasted key would not.
/// The rest of the file is unsigned and only used for names, colors and skip rules.
struct FolderExportFile: Codable, Equatable, Sendable {
    struct Folder: Codable, Equatable, Sendable {
        /// `mississipeer://share?data=…`
        var key: String
        /// The label of the folder's color announcement (DEC-0043).
        var color: String?
        var isProject = false
    }

    static let fileExtension = "mississipeer"
    static let maximumFileBytes = 4 * 1_024 * 1_024
    static let maximumFolders = 1_000
    /// Keys with less time left than this are replaced before they are exported.
    static let minimumKeyLifetime: TimeInterval = 7 * 24 * 60 * 60

    var name: String
    var folders: [Folder]

    // MARK: Reading and writing

    private struct Envelope: Codable {
        var format = Self.formatName
        var version = 1
        var content: FolderExportFile?
        var locked: LockedFolderExport?
        static let formatName = "mississipeer-folders"
    }

    enum Opened: Equatable, Sendable {
        case ready(FolderExportFile)
        case locked(LockedFolderExport)
    }

    /// Slow with a password; call it off the main thread.
    func encoded(password: String = "") throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var envelope = Envelope()
        if password.isEmpty {
            envelope.content = self
        } else {
            envelope.locked = try LockedFolderExport(locking: encoder.encode(self), password: password)
        }
        let data = try encoder.encode(envelope)
        guard data.count <= Self.maximumFileBytes, folders.count <= Self.maximumFolders else { throw FolderExportError.tooLarge }
        return data
    }

    static func open(_ data: Data) throws -> Opened {
        guard data.count <= maximumFileBytes else { throw FolderExportError.tooLarge }
        struct Header: Decodable { var format: String; var version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.format == Envelope.formatName else {
            throw FolderExportError.notAnExport
        }
        guard header.version == 1 else { throw FolderExportError.newerVersion }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw FolderExportError.notAnExport }
        if let locked = envelope.locked { return .locked(locked) }
        guard let content = envelope.content else { throw FolderExportError.notAnExport }
        return .ready(try content.checked())
    }

    /// Reads a file picked, dropped, opened from Finder or received by AirDrop.
    static func read(_ url: URL) throws -> Data {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw FolderExportError.cannotRead }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumFileBytes + 1) else { throw FolderExportError.cannotRead }
        guard data.count <= maximumFileBytes else { throw FolderExportError.tooLarge }
        return data
    }

    fileprivate func checked() throws -> FolderExportFile {
        guard !folders.isEmpty, folders.count <= Self.maximumFolders else { throw FolderExportError.notAnExport }
        var file = self
        file.name = Self.displayName(name)
        return file
    }

    private static func displayName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Folders" : String(cleaned.prefix(100))
    }

    /// A safe name for the file itself.
    static func fileName(for name: String) -> String {
        "\(ManagedFolderRoot.directoryName(for: name)).\(fileExtension)"
    }

    // MARK: What it holds

    /// The folders whose keys are valid now, and how many are not: expired,
    /// changed or damaged keys are never offered.
    func readableFolders() -> (items: [FolderImportItem], unusable: Int) {
        var seen = Set<String>()
        var unusable = 0
        let items = folders.compactMap { folder -> FolderImportItem? in
            guard let invite = try? ShareInvite.decode(from: folder.key) else {
                unusable += 1
                return nil
            }
            guard seen.insert(invite.syncthingFolderID).inserted else { return nil }
            let color = folder.color.flatMap { FolderColorAnnouncement(label: $0) }
            return FolderImportItem(
                invite: invite,
                color: color?.syncthingFolderID == invite.syncthingFolderID ? color : nil,
                isProject: folder.isProject
            )
        }
        return (items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, unusable)
    }

    /// Why a folder is left out of an export; nil when it can be exported.
    static func problem(mode: SyncFolderMode, share: ManagedShareRecord?) -> String? {
        if share?.isRecipient == true { return "Shared by another device. Export it there." }
        if share?.acceptsNewRecipients == false { return "Allow New Devices is off for it." }
        if share == nil, mode == .receiveOnly { return "Receive Only here. Export it from the device that sends it." }
        return nil
    }
}

/// An export that needs a password: AES-GCM, with a key made from the password by
/// PBKDF2-HMAC-SHA256.
struct LockedFolderExport: Codable, Equatable, Sendable {
    static let defaultRounds = 600_000
    /// Bounds what a crafted file can cost.
    static let allowedRounds = 100_000...5_000_000

    var salt: Data
    var rounds: Int
    var box: Data

    init(locking content: Data, password: String) throws {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw FolderExportError.failed }
        self.salt = salt
        rounds = Self.defaultRounds
        guard let sealed = try AES.GCM.seal(content, using: Self.key(password, salt: salt, rounds: rounds)).combined else {
            throw FolderExportError.failed
        }
        box = sealed
    }

    /// Slow by design; call it off the main thread.
    func unlock(password: String) throws -> FolderExportFile {
        guard Self.allowedRounds.contains(rounds), (8...64).contains(salt.count) else { throw FolderExportError.notAnExport }
        guard let sealed = try? AES.GCM.SealedBox(combined: box) else { throw FolderExportError.notAnExport }
        guard let content = try? AES.GCM.open(sealed, using: Self.key(password, salt: salt, rounds: rounds)) else {
            throw FolderExportError.wrongPassword
        }
        guard let file = try? JSONDecoder().decode(FolderExportFile.self, from: content) else { throw FolderExportError.notAnExport }
        return try file.checked()
    }

    private static func key(_ password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        // The same characters can be typed in more than one form.
        let password = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        let salt = Array(salt)
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &bytes, bytes.count
        )
        guard status == kCCSuccess else { throw FolderExportError.failed }
        return SymmetricKey(data: bytes)
    }
}

/// One folder an export file offers.
struct FolderImportItem: Hashable, Identifiable, Sendable {
    var invite: ShareInvite
    var color: FolderColorAnnouncement?
    var isProject: Bool

    var id: String { invite.syncthingFolderID }
    var name: String { invite.folderName }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.invite == rhs.invite && lhs.color == rhs.color && lhs.isProject == rhs.isProject }
    func hash(into hasher: inout Hasher) { hasher.combine(invite) }
}

/// A folder of an export file and how it joins on this device.
struct FolderImportJoin: Sendable {
    var item: FolderImportItem
    /// On iPhone and iPad nil: a new folder in Mississipeer's own storage.
    var destination: URL?
    /// The owner agreed to use the files already in `destination`.
    var usesExistingFiles = false
    /// Otherwise the folder starts empty and downloads what is chosen.
    var downloadsEverything: Bool
}

struct FolderExportResult: Sendable {
    var file: FolderExportFile
    /// When the first key in the file stops working.
    var expiresAt: Date
    var skipped: [FolderBatchFailure]
}
