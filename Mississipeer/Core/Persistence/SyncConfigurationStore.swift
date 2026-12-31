import Foundation
import PeerSyncKit

struct ManagedSyncFolderRecord: Codable, Hashable, Sendable {
    var id: UUID
    var syncthingFolderID: String
    var libraryID: UUID?
    var name: String
    var localURL: URL?
    var mode: SyncFolderMode
    var sharedWithSyncthingDeviceIDs: [String]
    var isControlFolder: Bool
    var createdAt: Date
    var shareID: UUID?
    var isShareFolder: Bool

    /// Mirrors the daemon's `paused` flag for this folder. Persisted so that
    /// configuration rewrites (mode changes, sharing, enrollment passes, and
    /// the helper's reconciler) cannot silently resume a folder the user
    /// paused. Syncthing's `PUT /rest/config/folders/{id}` replaces the whole
    /// record, so an omitted flag defaults to `false` and un-pauses the folder.
    var isPaused: Bool

    /// Selective sync (DEC-0031): only `selectedPaths` download; everything else
    /// stays online only. On from the start when a folder is joined into an empty
    /// destination; the owner can turn it on for any other folder (DEC-0060).
    var isSelective: Bool
    /// Folder-relative paths chosen for download. A directory path selects its
    /// contents, except what `onlineOnlyPaths` takes back out.
    var selectedPaths: [String]
    /// Paths made online only again inside a selected directory (DEC-0032). The
    /// deepest rule wins; see `SelectiveIgnorePatterns`.
    var onlineOnlyPaths: [String]
    /// Paths whose local copies are being removed. Written before the ignore
    /// patterns change and cleared when removal ends; anything left here after a
    /// crash is chosen again, so a half-finished removal never leaves files on
    /// this device that have stopped syncing (DEC-0032).
    var pendingOnlineOnlyPaths: [String]
    /// When files may be removed after selective sync was turned on, in
    /// milliseconds since 1970 (DEC-0060). `Int64.max` until the other devices
    /// can hear that this one no longer keeps everything; nil when it never did.
    var selectiveReadyAt: Int64?
    /// Download Everything has not finished, so this is not a full copy yet (DEC-0060).
    var isRestoringFullCopy: Bool

    /// Private mode (DEC-0033): the folder is hidden from Folders and Media
    /// until the device owner unlocks with Face ID, Touch ID, or the device
    /// password. Device-local: it is never announced to peers and never changes
    /// what syncs. On iPhone and iPad a private folder lives outside the
    /// Files-visible root, so the Files app and other apps' file browsers
    /// cannot list it.
    var isPrivate: Bool
    /// Where an iPhone/iPad folder is being moved while privacy changes. Written
    /// before the move and cleared after it, so an interrupted move is finished
    /// or abandoned on the next launch instead of losing track of the folder.
    var pendingPrivacyMoveURL: URL?

    /// Set for a folder of work in progress (DEC-0040): Git data and generated
    /// files are skipped, and changes are sent once the folder is quiet.
    /// Device-local. Never set together with `isSelective`, which owns the
    /// folder's ignore patterns.
    var project: ProjectFolderSettings?

    /// The color group the folder is listed under (DEC-0042).
    var groupID: UUID?
    /// When `groupID` was chosen, in milliseconds since 1970. The newest choice
    /// wins between devices (DEC-0043); nil means nobody has chosen yet.
    var groupChangedAt: Int64?

    init(
        id: UUID,
        syncthingFolderID: String,
        libraryID: UUID?,
        name: String,
        localURL: URL?,
        mode: SyncFolderMode,
        sharedWithSyncthingDeviceIDs: [String],
        isControlFolder: Bool,
        createdAt: Date,
        shareID: UUID? = nil,
        isShareFolder: Bool = false,
        isPaused: Bool = false,
        isSelective: Bool = false,
        selectedPaths: [String] = [],
        onlineOnlyPaths: [String] = [],
        pendingOnlineOnlyPaths: [String] = [],
        selectiveReadyAt: Int64? = nil,
        isRestoringFullCopy: Bool = false,
        isPrivate: Bool = false,
        pendingPrivacyMoveURL: URL? = nil,
        project: ProjectFolderSettings? = nil,
        groupID: UUID? = nil,
        groupChangedAt: Int64? = nil
    ) {
        self.id = id
        self.syncthingFolderID = syncthingFolderID
        self.libraryID = libraryID
        self.name = name
        self.localURL = localURL
        self.mode = mode
        self.sharedWithSyncthingDeviceIDs = sharedWithSyncthingDeviceIDs
        self.isControlFolder = isControlFolder
        self.createdAt = createdAt
        self.shareID = shareID
        self.isShareFolder = isShareFolder
        self.isPaused = isPaused
        self.isSelective = isSelective
        self.selectedPaths = selectedPaths
        self.onlineOnlyPaths = onlineOnlyPaths
        self.pendingOnlineOnlyPaths = pendingOnlineOnlyPaths
        self.selectiveReadyAt = selectiveReadyAt
        self.isRestoringFullCopy = isRestoringFullCopy
        self.isPrivate = isPrivate
        self.pendingPrivacyMoveURL = pendingPrivacyMoveURL
        self.project = project
        self.groupID = groupID
        self.groupChangedAt = groupChangedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, syncthingFolderID, libraryID, name, localURL, mode
        case sharedWithSyncthingDeviceIDs, isControlFolder, createdAt, shareID, isShareFolder
        case isPaused, isSelective, selectedPaths, onlineOnlyPaths, pendingOnlineOnlyPaths
        case selectiveReadyAt, isRestoringFullCopy
        case isPrivate, pendingPrivacyMoveURL, project, groupID, groupChangedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        syncthingFolderID = try container.decode(String.self, forKey: .syncthingFolderID)
        libraryID = try container.decodeIfPresent(UUID.self, forKey: .libraryID)
        name = try container.decode(String.self, forKey: .name)
        localURL = try container.decodeIfPresent(URL.self, forKey: .localURL)
        mode = try container.decode(SyncFolderMode.self, forKey: .mode)
        sharedWithSyncthingDeviceIDs = try container.decodeIfPresent([String].self, forKey: .sharedWithSyncthingDeviceIDs) ?? []
        isControlFolder = try container.decodeIfPresent(Bool.self, forKey: .isControlFolder) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date.distantPast
        shareID = try container.decodeIfPresent(UUID.self, forKey: .shareID)
        isShareFolder = (try container.decodeIfPresent(Bool.self, forKey: .isShareFolder)) ?? (shareID != nil)
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        isSelective = try container.decodeIfPresent(Bool.self, forKey: .isSelective) ?? false
        selectedPaths = try container.decodeIfPresent([String].self, forKey: .selectedPaths) ?? []
        onlineOnlyPaths = try container.decodeIfPresent([String].self, forKey: .onlineOnlyPaths) ?? []
        pendingOnlineOnlyPaths = try container.decodeIfPresent([String].self, forKey: .pendingOnlineOnlyPaths) ?? []
        selectiveReadyAt = try container.decodeIfPresent(Int64.self, forKey: .selectiveReadyAt)
        isRestoringFullCopy = try container.decodeIfPresent(Bool.self, forKey: .isRestoringFullCopy) ?? false
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        pendingPrivacyMoveURL = try container.decodeIfPresent(URL.self, forKey: .pendingPrivacyMoveURL)
        project = try container.decodeIfPresent(ProjectFolderSettings.self, forKey: .project)
        groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
        groupChangedAt = try container.decodeIfPresent(Int64.self, forKey: .groupChangedAt)
    }
}

struct SyncPreferences: Codable, Hashable, Sendable {
    var backgroundSyncEnabled = false
    var isHomeHub = false
    var remoteConnectivityEnabled = true
    var onboardingCompleted = false
}

struct SyncConfiguration: Codable, Hashable, Sendable {
    static let currentVersion = 2

    var version = currentVersion
    var preferences = SyncPreferences()
    var pairedDevices: [PairedDevice] = []
    var folders: [ManagedSyncFolderRecord] = []
    var controlFolderID: String?
    var shares: [ManagedShareRecord] = []
    var pendingShareOperations: [SharePendingOperation] = []
    /// Errors are retained beside queued operations so a failed automatic
    /// resume remains visible and actionable instead of looping silently.
    var pendingShareOperationErrors: [String: String] = [:]
    var provisionalShareDevices: [ShareProvisionalDevice] = []
    /// Color groups in the owner's order (DEC-0042). A file without the key gets
    /// the defaults; an empty list means the owner removed them all.
    var folderGroups: [SyncFolderGroup] = SyncFolderGroup.defaults
    /// Which set of default colors this file has been given (DEC-0048).
    private var folderGroupPalette = SyncFolderGroup.paletteVersion

    static let empty = SyncConfiguration()

    private enum CodingKeys: String, CodingKey {
        case version, preferences, pairedDevices, folders, controlFolderID, shares
        case pendingShareOperations, pendingShareOperationErrors, provisionalShareDevices, folderGroups
        case folderGroupPalette
    }

    init(
        version: Int = Self.currentVersion,
        preferences: SyncPreferences = SyncPreferences(),
        pairedDevices: [PairedDevice] = [],
        folders: [ManagedSyncFolderRecord] = [],
        controlFolderID: String? = nil,
        shares: [ManagedShareRecord] = [],
        pendingShareOperations: [SharePendingOperation] = [],
        pendingShareOperationErrors: [String: String] = [:],
        provisionalShareDevices: [ShareProvisionalDevice] = [],
        folderGroups: [SyncFolderGroup] = SyncFolderGroup.defaults
    ) {
        self.version = version
        self.preferences = preferences
        self.pairedDevices = pairedDevices
        self.folders = folders
        self.controlFolderID = controlFolderID
        self.shares = shares
        self.pendingShareOperations = pendingShareOperations
        self.pendingShareOperationErrors = pendingShareOperationErrors
        self.provisionalShareDevices = provisionalShareDevices
        self.folderGroups = folderGroups
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        preferences = try container.decodeIfPresent(SyncPreferences.self, forKey: .preferences) ?? SyncPreferences()
        pairedDevices = try container.decodeIfPresent([PairedDevice].self, forKey: .pairedDevices) ?? []
        folders = try container.decodeIfPresent([ManagedSyncFolderRecord].self, forKey: .folders) ?? []
        controlFolderID = try container.decodeIfPresent(String.self, forKey: .controlFolderID)
        shares = try container.decodeIfPresent([ManagedShareRecord].self, forKey: .shares) ?? []
        pendingShareOperations = try container.decodeIfPresent([SharePendingOperation].self, forKey: .pendingShareOperations) ?? []
        pendingShareOperationErrors = try container.decodeIfPresent([String: String].self, forKey: .pendingShareOperationErrors) ?? [:]
        provisionalShareDevices = try container.decodeIfPresent([ShareProvisionalDevice].self, forKey: .provisionalShareDevices) ?? []
        folderGroups = try container.decodeIfPresent([SyncFolderGroup].self, forKey: .folderGroups) ?? SyncFolderGroup.defaults
        // Colors added since this file was saved. Once saved again they are the
        // owner's: one that is removed stays away, and an empty list means the
        // owner removed them all.
        if try container.decodeIfPresent(Int.self, forKey: .folderGroupPalette) ?? 1 < SyncFolderGroup.paletteVersion,
           !folderGroups.isEmpty {
            let known = Set(folderGroups.map(\.id))
            folderGroups += SyncFolderGroup.defaults.filter { !known.contains($0.id) && !SyncFolderGroup.firstPalette.contains($0.id) }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(preferences, forKey: .preferences)
        try container.encode(pairedDevices, forKey: .pairedDevices)
        try container.encode(folders, forKey: .folders)
        try container.encodeIfPresent(controlFolderID, forKey: .controlFolderID)
        try container.encode(shares, forKey: .shares)
        try container.encode(pendingShareOperations, forKey: .pendingShareOperations)
        try container.encode(pendingShareOperationErrors, forKey: .pendingShareOperationErrors)
        try container.encode(provisionalShareDevices, forKey: .provisionalShareDevices)
        try container.encode(folderGroups, forKey: .folderGroups)
        try container.encode(folderGroupPalette, forKey: .folderGroupPalette)
    }
}

actor SyncConfigurationStore {
    private let fileURL: URL
    private let backupURL: URL
    private let lockURL: URL
    private var cached: SyncConfiguration?
    private var cachedFileSignature: FileSignature?

    init(fileURL: URL = SyncPaths.configurationFileURL()) {
        self.fileURL = fileURL
        self.backupURL = fileURL.appendingPathExtension("backup")
        self.lockURL = fileURL.appendingPathExtension("lock")
    }

    /// Agent holds live beside the configuration they apply to (DEC-0040).
    nonisolated var holds: AgentHoldStore { AgentHoldStore(directory: fileURL.deletingLastPathComponent()) }

    func load() throws -> SyncConfiguration {
        try ConfigurationFileLock.withLock(at: lockURL) { try readLocked() }
    }

    func save(_ configuration: SyncConfiguration) throws {
        try ConfigurationFileLock.withLock(at: lockURL) {
            try write(configuration, makeBackup: true)
            cached = configuration
            cachedFileSignature = fileSignature()
        }
    }

    func update(_ mutation: (inout SyncConfiguration) throws -> Void) throws -> SyncConfiguration {
        try ConfigurationFileLock.withLock(at: lockURL) {
            var configuration = try readLocked()
            try mutation(&configuration)
            try write(configuration, makeBackup: true)
            cached = configuration
            cachedFileSignature = fileSignature()
            return configuration
        }
    }

    private func readLocked() throws -> SyncConfiguration {
        let signature = fileSignature()
        if let cached, cachedFileSignature == signature { return cached }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cached = .empty
            cachedFileSignature = nil
            return .empty
        }
        let rawData = try Data(contentsOf: fileURL)
        let rawVersion = (try? JSONSerialization.jsonObject(with: rawData) as? [String: Any])?["version"] as? Int ?? 1
        // Refuse a newer schema before the backup-recovery path can run. That
        // path writes recovered bytes over the primary, so reaching it with a
        // primary this build cannot read would destroy configuration written by
        // a newer version of the app — the exact outcome unsupportedVersion
        // exists to prevent.
        guard rawVersion <= SyncConfiguration.currentVersion else {
            throw SyncConfigurationError.unsupportedVersion(rawVersion)
        }
        let configuration: SyncConfiguration
        do {
            configuration = try SyncConfigurationMigration.decode(rawData)
        } catch {
            guard FileManager.default.fileExists(atPath: backupURL.path) else { throw error }
            let recovered = try decodeConfiguration(at: backupURL)
            // Validate the backup too, and before restoring it: a backup from a
            // newer build must not be copied over the primary either.
            guard recovered.version <= SyncConfiguration.currentVersion else {
                throw SyncConfigurationError.unsupportedVersion(recovered.version)
            }
            try write(recovered, makeBackup: false)
            configuration = recovered
        }
        guard configuration.version <= SyncConfiguration.currentVersion else {
            throw SyncConfigurationError.unsupportedVersion(configuration.version)
        }
        if rawVersion < SyncConfiguration.currentVersion {
            // Preserve the v1 bytes as the backup and atomically replace the primary
            // with the fully-materialized v2 shape.
            try write(configuration, makeBackup: true)
        }
        // DEC-0021: folders saved by an earlier iOS install point into the old
        // app container. Rebase them in memory; the next save persists them and
        // the coordinator re-points the engine's folder path on reconcile.
        let rebased = configuration.rebasedForCurrentContainer()
        cached = rebased
        cachedFileSignature = fileSignature()
        return rebased
    }

    private func decodeConfiguration(at URL: URL) throws -> SyncConfiguration {
        try SyncConfigurationMigration.decode(Data(contentsOf: URL))
    }

    private func write(_ configuration: SyncConfiguration, makeBackup: Bool) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder.syncEncoder.encode(configuration)
        if makeBackup, FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
            try FileManager.default.copyItem(at: fileURL, to: backupURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        }
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        // This file carries ShareInvite bearer capabilities and pending-operation
        // URLs. `completeFileProtectionUnlessOpen` is a no-op on macOS, so match
        // the explicit 0600 the other secret-bearing files here already use.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func fileSignature() -> FileSignature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path) else { return nil }
        return FileSignature(
            modificationDate: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.int64Value
        )
    }
}

private struct FileSignature: Equatable, Sendable {
    var modificationDate: Date?
    var size: Int64?
}

/// Explicit migration for the on-disk v1 shape. This is deliberately separate from
/// Codable defaults so old files cannot silently become a new schema by omission.
enum SyncConfigurationMigration {
    static func decode(_ data: Data) throws -> SyncConfiguration {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let version = object?["version"] as? Int ?? 1
        switch version {
        case 1:
            let old = try JSONDecoder.syncDecoder.decode(V1SyncConfiguration.self, from: data)
            return SyncConfiguration(
                version: SyncConfiguration.currentVersion,
                preferences: old.preferences,
                pairedDevices: old.pairedDevices,
                folders: old.folders,
                controlFolderID: old.controlFolderID,
                shares: [],
                pendingShareOperations: [],
                pendingShareOperationErrors: [:],
                provisionalShareDevices: []
            )
        case SyncConfiguration.currentVersion:
            return try JSONDecoder.syncDecoder.decode(SyncConfiguration.self, from: data)
        default:
            throw SyncConfigurationError.unsupportedVersion(version)
        }
    }
}

private struct V1SyncConfiguration: Codable {
    var version: Int
    var preferences: SyncPreferences
    var pairedDevices: [PairedDevice]
    var folders: [ManagedSyncFolderRecord]
    var controlFolderID: String?
}

enum SyncPathValidator {
    /// One form for one folder. Without the last step the same folder compares as
    /// different when only one of the two URLs ends in a slash, which depends on
    /// whether the folder existed when the URL was made.
    static func canonical(_ URL: URL) -> URL {
        Foundation.URL(fileURLWithPath: URL.standardizedFileURL.resolvingSymlinksInPath().path, isDirectory: true)
    }

    static func validate(_ incomingURL: URL, against existingURLs: [URL]) throws {
        let incoming = canonical(incomingURL)
        for existingURL in existingURLs {
            let existing = canonical(existingURL)
            if existing == incoming { throw SyncConfigurationError.duplicateFolder(incoming.lastPathComponent) }
            let existingPath = existing.path.hasSuffix("/") ? existing.path : existing.path + "/"
            let incomingPath = incoming.path.hasSuffix("/") ? incoming.path : incoming.path + "/"
            if incomingPath.hasPrefix(existingPath) || existingPath.hasPrefix(incomingPath) {
                throw SyncConfigurationError.nestedFolder(incoming.lastPathComponent)
            }
        }
    }

    /// A destination is an existing, dedicated directory. We allow Finder's harmless
    /// metadata file but reject every other entry so accepting a share cannot merge into
    /// an unrelated library.
    static func validateDestination(_ URL: URL, against existingURLs: [URL]) throws {
        let destination = canonical(URL)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SyncConfigurationError.destinationMissing
        }
        try validate(destination, against: existingURLs)
        let entries = try FileManager.default.contentsOfDirectory(
            at: destination,
            includingPropertiesForKeys: nil,
            options: []
        )
        // .stignore can be left by a join that failed part-way (DEC-0031).
        let harmless = entries.filter { $0.lastPathComponent != ".DS_Store" && $0.lastPathComponent != ".stignore" }
        guard harmless.isEmpty else { throw SyncConfigurationError.destinationNotEmpty(destination.lastPathComponent) }
    }
}

/// iPhone and iPad never ask the user for a path. Every folder there lives in
/// its own new directory under one app-owned root, visible in the Files app.
/// A joined folder is a copy and is excluded from iCloud Backup (DEC-0025). A
/// folder created on the device may be the only copy, so it is backed up
/// (DEC-0029).
enum ManagedFolderRoot {
    static func directory(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mississipeer", isDirectory: true)
    }

    /// Creates a new, empty, dedicated directory. An existing name gets a numeric
    /// suffix; existing files are never reused.
    static func makeDestination(
        named name: String,
        backedUp: Bool = false,
        fileManager: FileManager = .default
    ) throws -> URL {
        let root = directory(fileManager: fileManager)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let base = directoryName(for: name)
        for attempt in 1...999 {
            let candidate = root.appendingPathComponent(attempt == 1 ? base : "\(base) \(attempt)", isDirectory: true)
            guard !fileManager.fileExists(atPath: candidate.path) else { continue }
            try fileManager.createDirectory(at: candidate, withIntermediateDirectories: false)
            setExcludedFromBackup(!backedUp, at: candidate)
            return candidate
        }
        throw SyncConfigurationError.destinationMissing
    }

    /// Moves the backup flag from the root, where DEC-0025 first put it, onto each
    /// folder, and keeps shared folders' flags right. Everything already under a
    /// flagged root stays excluded unless it is a folder shared from this device,
    /// including folders that were disconnected. The root is cleared last, so a copy
    /// is never briefly eligible for backup. A folder with no share record is left
    /// as created: it may be the only copy of a folder this device made.
    static func applyBackupPolicy(
        _ configuration: SyncConfiguration,
        fileManager: FileManager = .default
    ) {
        let root = directory(fileManager: fileManager)
        let sourcePaths = Set(configuration.shares.filter { !$0.isRecipient }.compactMap { share in
            configuration.folders.first { $0.id == share.folderRecordID }?.localURL.map { SyncPathValidator.canonical($0).path }
        })
        if isExcludedFromBackup(root) {
            let children = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for child in children where !sourcePaths.contains(SyncPathValidator.canonical(child).path) {
                setExcludedFromBackup(true, at: child)
            }
        }
        for share in configuration.shares {
            guard let URL = configuration.folders.first(where: { $0.id == share.folderRecordID })?.localURL,
                  contains(URL, fileManager: fileManager) else { continue }
            setExcludedFromBackup(share.isRecipient, at: URL)
        }
        setExcludedFromBackup(false, at: root)
    }

    private static func isExcludedFromBackup(_ URL: URL) -> Bool {
        var fresh = URL
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
    }

    private static func setExcludedFromBackup(_ excluded: Bool, at URL: URL) {
        var target = URL
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? target.setResourceValues(values)
    }

    /// A single safe path component: no separators, control characters, or
    /// leading dots, so a share name can never escape the root or hide.
    static func directoryName(for name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters).union(.newlines)
        let cleaned = name.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let limited = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        return limited.isEmpty ? "Shared Folder" : limited
    }

    /// True only for a directory strictly inside the Files-visible root or the
    /// private root: both are Mississipeer's own storage.
    static func contains(_ URL: URL, fileManager: FileManager = .default) -> Bool {
        isStrictlyInside(URL, root: directory(fileManager: fileManager))
            || isStrictlyInside(URL, root: privateDirectory(fileManager: fileManager))
    }

    /// Private folders (DEC-0033) live under `Library/`, which the Files app,
    /// Finder's device file sharing and other apps' document pickers never list.
    /// `Documents/` is the only folder `UIFileSharingEnabled` exposes.
    static func privateDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mississipeer Private", isDirectory: true)
    }

    static func isInPrivateDirectory(_ URL: URL, fileManager: FileManager = .default) -> Bool {
        isStrictlyInside(URL, root: privateDirectory(fileManager: fileManager))
    }

    /// A new, unused location for a folder in the other root, keeping its name
    /// when it is free. Nothing is created; the folder is moved there by rename.
    static func relocationTarget(
        for URL: URL,
        toPrivate: Bool,
        fileManager: FileManager = .default
    ) throws -> URL {
        let root = toPrivate ? privateDirectory(fileManager: fileManager) : directory(fileManager: fileManager)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        if toPrivate { setExcludedFromBackup(false, at: root) }
        let base = directoryName(for: URL.lastPathComponent)
        for attempt in 1...999 {
            let candidate = root.appendingPathComponent(attempt == 1 ? base : "\(base) \(attempt)", isDirectory: true)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        throw SyncConfigurationError.destinationMissing
    }

    private static func isStrictlyInside(_ URL: URL, root: URL) -> Bool {
        let root = SyncPathValidator.canonical(root).path
        let candidate = SyncPathValidator.canonical(URL).path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return candidate.hasPrefix(prefix) && candidate.count > prefix.count
    }
}

/// Copies a folder picked in the Files app into a managed directory. The engine
/// cannot keep security-scoped access across launches, so sharing in place is not
/// offered (DEC-0029). The source is only ever read.
enum ManagedFolderCopier {
    /// Another synced folder's private files, which are not the user's content.
    private static let syncthingMarkers: Set<String> = [".stfolder", ".stversions"]

    static func copyContents(
        of source: URL,
        into destination: URL,
        fileManager: FileManager = .default
    ) throws {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }
        let sourcePath = SyncPathValidator.canonical(source).path
        let sourcePrefix = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
        guard !SyncPathValidator.canonical(destination).path.hasPrefix(sourcePrefix) else {
            throw SyncConfigurationError.copySourceContainsDestination
        }
        for item in try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        where !syncthingMarkers.contains(item.lastPathComponent) {
            try fileManager.copyItem(
                at: item,
                to: destination.appendingPathComponent(item.lastPathComponent)
            )
        }
    }
}

enum SyncConfigurationError: LocalizedError {
    case unsupportedVersion(Int)
    case duplicateFolder(String)
    case nestedFolder(String)
    case missingFolder
    case sourceFolderMissing
    case macOnly
    case missingDevice
    case destinationMissing
    case destinationNotEmpty(String)
    case shareNotFound
    case shareNotAcceptingRecipients
    case readWriteActivationRequiresConfirmation
    case unmanagedDestination
    case copySourceContainsDestination
    case selectiveProjectFolder
    case projectFolderCannotBeSelective
    case folderHasIgnoreRules
    case selectiveFolderNeedsReceiving
    case syncNotRunning

    var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(version): "Sync settings use unsupported version \(version)."
        case let .duplicateFolder(name): "\(name) is already being synced."
        case let .nestedFolder(name): "\(name) overlaps another synced folder. Choose a non-nested folder."
        case .missingFolder: "The sync folder no longer exists in Mississipeer."
        case .sourceFolderMissing: "Choose an existing folder on this device."
        case .macOnly: "Accepting a folder from a paired device is available on Mac."
        case .missingDevice: "The selected device is no longer paired."
        case .destinationMissing: "Choose an existing dedicated folder for this share."
        case let .destinationNotEmpty(name): "\(name) is not empty. Choose a dedicated empty folder so existing files are never merged."
        case .shareNotFound: "The shared folder is no longer managed by Mississipeer."
        case .shareNotAcceptingRecipients: "This share is no longer accepting new recipients."
        case .readWriteActivationRequiresConfirmation: "Enabling Read & Write requires an explicit destructive confirmation."
        case .copySourceContainsDestination: "Choose a folder inside Mississipeer's folder, or another folder, not the one that holds your shared folders."
        case .selectiveProjectFolder: "This folder only downloads what you choose, so it cannot also be a project folder on this Mac."
        case .projectFolderCannotBeSelective: "This is a project folder, which has its own rules for what to skip. Turn those off in Project Settings first, then turn on selective sync."
        case .folderHasIgnoreRules: "This folder has its own ignore rules in .stignore, which selective sync would replace. Remove them first, then turn on selective sync."
        case .selectiveFolderNeedsReceiving: "A Send Only folder never downloads, so it cannot use selective sync. Choose Download Everything first."
        case .syncNotRunning: "Sync is not running yet. Try again in a moment."
        case .unmanagedDestination: "On iPhone and iPad, shared folders are kept in Mississipeer's own folder."
        }
    }
}

extension SyncConfiguration {
    func rebasedForCurrentContainer() -> SyncConfiguration {
        var rebased = self
        for index in rebased.folders.indices {
            rebased.folders[index].localURL = ApplicationContainerPath.rebasedForCurrentContainer(
                rebased.folders[index].localURL
            )
            rebased.folders[index].pendingPrivacyMoveURL = ApplicationContainerPath.rebasedForCurrentContainer(
                rebased.folders[index].pendingPrivacyMoveURL
            )
        }
        // A queued share holds a path too, and an operation's id contains that
        // path, so its saved error moves with it.
        for index in rebased.pendingShareOperations.indices {
            let operation = rebased.pendingShareOperations[index]
            let moved: SharePendingOperation
            switch operation {
            case let .create(URL):
                moved = .create(ApplicationContainerPath.rebasedForCurrentContainer(URL) ?? URL)
            case let .join(invite, URL):
                moved = .join(invite, ApplicationContainerPath.rebasedForCurrentContainer(URL) ?? URL)
            }
            rebased.pendingShareOperations[index] = moved
            if moved.id != operation.id, let error = rebased.pendingShareOperationErrors.removeValue(forKey: operation.id) {
                rebased.pendingShareOperationErrors[moved.id] = error
            }
        }
        return rebased
    }
}

enum SyncPaths {
    static func baseDirectory(fileManager: FileManager = .default) -> URL {
        PeerSyncNames.mississipeerBaseDirectory(fileManager: fileManager)
    }

    static func syncDirectory(fileManager: FileManager = .default) -> URL {
        baseDirectory(fileManager: fileManager).appendingPathComponent("Sync", isDirectory: true)
    }

    static func configurationFileURL(fileManager: FileManager = .default) -> URL {
        syncDirectory(fileManager: fileManager).appendingPathComponent("configuration.json")
    }

    static func runtimeFileURL() -> URL {
        PeerSyncNames.mississipeer.runtimeFile
    }

    static func heartbeatFileURL() -> URL {
        PeerSyncNames.mississipeer.heartbeatFile
    }

    static func localTestIdentityFileURL(fileManager: FileManager = .default) -> URL {
        syncDirectory(fileManager: fileManager).appendingPathComponent("local-test-identity.json")
    }

    static func syncthingHomeURL() -> URL {
        PeerSyncNames.mississipeer.engineHome
    }

    static func controlDirectory(fileManager: FileManager = .default) -> URL {
        syncDirectory(fileManager: fileManager).appendingPathComponent("Control", isDirectory: true)
    }

    static func manifestDirectory(fileManager: FileManager = .default) -> URL {
        controlDirectory(fileManager: fileManager).appendingPathComponent("manifests", isDirectory: true)
    }
}

extension JSONEncoder {
    fileprivate static var syncEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    fileprivate static var syncDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
