import Foundation
import PeerSyncKit

protocol SyncEngineProtocol: AnyObject {
    func status() async -> SyncStatus
    func snapshot() async -> SyncSnapshot
    func updates() async -> AsyncStream<SyncSnapshot>
    func synchronize() async throws
    /// Bytes exchanged with the connected devices, or nil while the engine is not running.
    func transferTotals() async -> TransferTotals?
}

extension SyncEngineProtocol {
    func transferTotals() async -> TransferTotals? { nil }
}

protocol SyncthingControlling: AnyObject {
    func setBackgroundSyncEnabled(_ enabled: Bool, homeHub: Bool) async throws
    func openBackgroundSyncSettings() async
    func addFolder(at URL: URL, mode: SyncFolderMode) async throws
    /// Starts syncing several folders; returns the ones that could not be added.
    func addFolders(_ additions: [FolderAddition]) async -> [FolderBatchFailure]
    func acceptFolders(_ acceptances: [FolderAcceptance]) async -> [FolderBatchFailure]
    func stopSyncing(folderID: UUID) async throws
    func setFolderMode(folderID: UUID, mode: SyncFolderMode) async throws
    func setFolderPaused(folderID: UUID, paused: Bool) async throws
    func rescanFolder(folderID: UUID) async throws
    func shareFolder(folderID: UUID, with deviceID: UUID, shared: Bool) async throws
    func acceptFolder(_ syncthingFolderID: String, from deviceID: String, at URL: URL, mode: SyncFolderMode) async throws
    func rejectPendingFolder(_ folder: PendingFolder) async throws
    func pair(using envelope: PairingEnvelope) async throws
    func acceptPendingDevice(_ device: PendingDevice) async throws
    func rejectPendingDevice(_ device: PendingDevice) async throws
    func forgetDevice(id: UUID) async throws
    func setDevicePaused(id: UUID, paused: Bool) async throws
    func pairingEnvelope() async throws -> PairingEnvelope
    func listShares() async -> [ManagedShareRecord]
    func createOrReuseShare(at URL: URL) async throws -> ManagedShareRecord
    nonisolated func validateShareInvite(_ text: String) throws -> ShareInvite
    func joinShare(_ invite: ShareInvite, at URL: URL) async throws -> ManagedShareRecord
    /// Joins into a directory that already holds a copy, on Mac (DEC-0048).
    func joinShare(_ invite: ShareInvite, at URL: URL, usingExistingFiles: Bool) async throws -> ManagedShareRecord
    /// Keys for several folders in one file (DEC-0051), made where they are missing.
    /// Read & Write turns a Send Only folder Two-Way.
    func exportFolders(_ folderIDs: [UUID], named name: String, permission: SharePermission) async throws -> FolderExportResult
    /// Joins the folders of an export file; returns the ones that could not be added.
    /// `progress` gets how many are finished.
    func importFolders(_ joins: [FolderImportJoin], progress: @escaping @Sendable (Int) -> Void) async -> [FolderBatchFailure]
    func activateReadWriteShare(shareID: UUID) async throws
    func setShareAcceptingNewRecipients(shareID: UUID, accepting: Bool) async throws
    func stopAcceptingShareRecipients(shareID: UUID) async throws
    func revokeShareRecipient(shareID: UUID, enrollmentID: UUID) async throws
    func rotateShareKeys(shareID: UUID) async throws -> ManagedShareRecord
    func resumePendingShareOperations() async
    func pendingShareOperationSummaries() async -> [PendingShareOperationSummary]
    func cancelPendingShareOperation(id: String) async throws
    func retryPendingShareOperation(id: String) async throws
    /// One level of the folder as the other devices have it, including files
    /// not on this device (DEC-0031). `directory` is folder-relative; "" is the root.
    func remoteEntries(folderID: UUID, directory: String) async throws -> [RemoteFolderEntry]
    /// Chooses items for download in a selective folder, and optionally moves
    /// them to the front of the queue. In a folder that downloads everything
    /// it only prioritises.
    func downloadItems(folderID: UUID, relativePaths: [String], prioritize: Bool) async throws
    /// Turns selective sync on for a folder that downloads everything (DEC-0060).
    /// Nothing is removed; a Send Only folder becomes Two-Way.
    func turnOnSelectiveSync(folderID: UUID) async throws
    /// Turns selective sync off for a folder: everything downloads.
    func downloadEverything(folderID: UUID) async throws
    /// Removes this device's copy of chosen items in a selective folder; they
    /// stay on other devices and become online only (DEC-0032).
    func makeOnlineOnly(folderID: UUID, relativePaths: [String]) async throws
    /// Marks a folder private or not (DEC-0033). Never changes what syncs; on
    /// iPhone and iPad it also moves the folder in or out of the Files-visible root.
    func setFolderPrivate(folderID: UUID, isPrivate: Bool) async throws
    /// Turns the project-folder rules on, off (nil), or changes them (DEC-0040).
    func setProjectSettings(folderID: UUID, settings: ProjectFolderSettings?) async throws
    /// The repositories in a project folder and the copies of their history (DEC-0049).
    func gitHistory(folderID: UUID) async -> [GitHistoryStatus]
    /// Saves new commits now instead of at the next pass.
    func saveGitHistory(folderID: UUID) async throws
    /// Makes the Git data of a repository again from the newest saved copy.
    func restoreGitHistory(folderID: UUID, repository: String) async throws
    /// Puts a folder in a color group, or in none (DEC-0042). Never changes what syncs.
    func setFolderGroup(folderID: UUID, groupID: UUID?) async throws
    /// Replaces this device's color groups. Folders of a removed group end up in none.
    func setFolderGroups(_ groups: [SyncFolderGroup]) async throws
    /// Files downloading now, by folder and folder-relative path (DEC-0044).
    func downloadProgress() async -> FolderTransferProgress
    /// The devices a folder is shared with and how each is doing, read now.
    func folderPeers(folderID: UUID) async -> [FolderPeerStatus]
    /// Files that changed in all synced folders, newest first (DEC-0057).
    func recentChanges() async -> [SyncChange]
    /// Applies the owner's choice of how long to keep old versions (DEC-0056).
    func oldVersionsSettingChanged() async
    /// A drive was connected (its path) or disconnected (nil) (DEC-0054).
    func drivesChanged(connected volume: String?) async
}

extension SyncthingControlling {
    func downloadProgress() async -> FolderTransferProgress { [:] }
    func folderPeers(folderID: UUID) async -> [FolderPeerStatus] { [] }
    func recentChanges() async -> [SyncChange] { [] }
    func oldVersionsSettingChanged() async {}
    func drivesChanged(connected volume: String?) async {}
    func addFolders(_ additions: [FolderAddition]) async -> [FolderBatchFailure] {
        var failures: [FolderBatchFailure] = []
        for addition in additions {
            do { try await addFolder(at: addition.url, mode: addition.mode) } catch {
                failures.append(FolderBatchFailure(name: addition.url.lastPathComponent, message: "It could not be added."))
            }
        }
        return failures
    }
    func acceptFolders(_ acceptances: [FolderAcceptance]) async -> [FolderBatchFailure] {
        acceptances.map { FolderBatchFailure(name: $0.folder.name, message: "It could not be added.") }
    }
    func joinShare(_ invite: ShareInvite, at URL: URL, usingExistingFiles: Bool) async throws -> ManagedShareRecord {
        guard !usingExistingFiles else { throw SyncConfigurationError.macOnly }
        return try await joinShare(invite, at: URL)
    }
    func exportFolders(_ folderIDs: [UUID], named name: String, permission: SharePermission) async throws -> FolderExportResult {
        throw FolderExportError.nothingToExport
    }
    func importFolders(_ joins: [FolderImportJoin], progress: @escaping @Sendable (Int) -> Void) async -> [FolderBatchFailure] {
        joins.map { FolderBatchFailure(name: $0.item.name, message: "It could not be added.") }
    }
    func gitHistory(folderID: UUID) async -> [GitHistoryStatus] { [] }
    func saveGitHistory(folderID: UUID) async throws { throw GitHistoryError.notEnabled }
    func restoreGitHistory(folderID: UUID, repository: String) async throws { throw GitHistoryError.noCopy }
    /// Optional queue-management APIs have defaults so older integrations and
    /// previews remain source-compatible while the managed coordinator
    /// provides the persisted implementation.
    func pendingShareOperationSummaries() async -> [PendingShareOperationSummary] { [] }
    func cancelPendingShareOperation(id: String) async throws {
        _ = id
        throw SyncConfigurationError.shareNotFound
    }
    func retryPendingShareOperation(id: String) async throws {
        _ = id
        throw SyncConfigurationError.shareNotFound
    }
    func setFolderPrivate(folderID: UUID, isPrivate: Bool) async throws {
        _ = (folderID, isPrivate)
        throw SyncConfigurationError.missingFolder
    }
    func setProjectSettings(folderID: UUID, settings: ProjectFolderSettings?) async throws {
        _ = (folderID, settings)
        throw SyncConfigurationError.missingFolder
    }
    func setFolderGroup(folderID: UUID, groupID: UUID?) async throws {
        _ = (folderID, groupID)
        throw SyncConfigurationError.missingFolder
    }
    func setFolderGroups(_ groups: [SyncFolderGroup]) async throws {
        _ = groups
        throw SyncConfigurationError.missingFolder
    }
}

typealias SyncManaging = SyncEngineProtocol & SyncthingControlling

protocol DeviceManaging: AnyObject {
    func devices() async -> [Device]
    func device(id: UUID) async -> Device?
    func update(_ device: Device) async
}
