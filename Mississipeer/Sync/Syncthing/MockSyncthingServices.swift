import Foundation
import PeerSyncKit

actor MockSyncEngine: SyncEngineProtocol {
    private var currentStatus: SyncStatus = .ready
    private var currentSnapshot: SyncSnapshot {
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.overallStatus = currentStatus
        snapshot.folders = []
        snapshot.devices = SampleData.devices.map {
            PairedDevice(
                id: $0.id,
                name: $0.name,
                role: $0.role,
                platform: .unknown,
                syncthingDeviceID: nil,
                publicKey: nil,
                publicKeyFingerprint: nil,
                capabilities: [],
                trustState: .trusted,
                connectionState: $0.isOnline ? .online : .offline,
                lastSeen: $0.lastSeen,
                hostedBytes: $0.hostedLibrarySize
            )
        }
        return snapshot
    }

    func status() async -> SyncStatus { currentStatus }
    func snapshot() async -> SyncSnapshot { currentSnapshot }
    func updates() async -> AsyncStream<SyncSnapshot> {
        let snapshot = currentSnapshot
        return AsyncStream { continuation in
            continuation.yield(snapshot)
            continuation.finish()
        }
    }

    func synchronize() async throws {
        currentStatus = .syncing(progress: 0.5)
        currentStatus = .ready
    }
}

actor MockSyncthingController: SyncthingControlling {
    private(set) var pauseRequests: [(folderID: UUID, paused: Bool)] = []
    var failingPauseFolderIDs: Set<UUID> = []

    func setFailingPauseFolderIDs(_ IDs: Set<UUID>) { failingPauseFolderIDs = IDs }

    func setBackgroundSyncEnabled(_ enabled: Bool, homeHub: Bool) async throws { _ = (enabled, homeHub) }
    func openBackgroundSyncSettings() async {}
    func addFolder(at URL: URL, mode: SyncFolderMode) async throws { _ = (URL, mode) }
    func stopSyncing(folderID: UUID) async throws { _ = folderID }
    func setFolderMode(folderID: UUID, mode: SyncFolderMode) async throws { _ = (folderID, mode) }
    func setFolderPaused(folderID: UUID, paused: Bool) async throws {
        pauseRequests.append((folderID, paused))
        if failingPauseFolderIDs.contains(folderID) { throw BackgroundSyncServiceError.notRunning }
    }
    func rescanFolder(folderID: UUID) async throws { _ = folderID }
    func shareFolder(folderID: UUID, with deviceID: UUID, shared: Bool) async throws { _ = (folderID, deviceID, shared) }
    private(set) var downloadRequests: [(folderID: UUID, paths: [String], prioritize: Bool)] = []
    private(set) var downloadEverythingRequests: [UUID] = []
    var remoteEntriesByDirectory: [String: [RemoteFolderEntry]] = [:]
    func setRemoteEntries(_ entries: [RemoteFolderEntry], in directory: String) { remoteEntriesByDirectory[directory] = entries }
    func remoteEntries(folderID: UUID, directory: String) async throws -> [RemoteFolderEntry] {
        _ = folderID
        return remoteEntriesByDirectory[directory] ?? []
    }
    func downloadItems(folderID: UUID, relativePaths: [String], prioritize: Bool) async throws {
        downloadRequests.append((folderID, relativePaths, prioritize))
    }
    private(set) var turnOnSelectiveRequests: [UUID] = []
    func turnOnSelectiveSync(folderID: UUID) async throws { turnOnSelectiveRequests.append(folderID) }
    func downloadEverything(folderID: UUID) async throws { downloadEverythingRequests.append(folderID) }
    private(set) var onlineOnlyRequests: [(folderID: UUID, paths: [String])] = []
    func makeOnlineOnly(folderID: UUID, relativePaths: [String]) async throws {
        onlineOnlyRequests.append((folderID, relativePaths))
    }
    private(set) var privacyRequests: [(folderID: UUID, isPrivate: Bool)] = []
    func setFolderPrivate(folderID: UUID, isPrivate: Bool) async throws {
        privacyRequests.append((folderID, isPrivate))
    }
    private(set) var projectRequests: [(folderID: UUID, settings: ProjectFolderSettings?)] = []
    func setProjectSettings(folderID: UUID, settings: ProjectFolderSettings?) async throws {
        projectRequests.append((folderID, settings))
    }
    private(set) var groupRequests: [(folderID: UUID, groupID: UUID?)] = []
    func setFolderGroup(folderID: UUID, groupID: UUID?) async throws {
        groupRequests.append((folderID, groupID))
    }
    private(set) var savedGroups: [SyncFolderGroup]?
    func setFolderGroups(_ groups: [SyncFolderGroup]) async throws { savedGroups = groups }
    func acceptFolder(_ syncthingFolderID: String, from deviceID: String, at URL: URL, mode: SyncFolderMode) async throws {
        _ = (syncthingFolderID, deviceID, URL, mode)
    }
    func rejectPendingFolder(_ folder: PendingFolder) async throws { _ = folder }
    func pair(using envelope: PairingEnvelope) async throws { _ = envelope }
    func acceptPendingDevice(_ device: PendingDevice) async throws { _ = device }
    func rejectPendingDevice(_ device: PendingDevice) async throws { _ = device }
    func forgetDevice(id: UUID) async throws { _ = id }
    func setDevicePaused(id: UUID, paused: Bool) async throws { _ = (id, paused) }
    func pairingEnvelope() async throws -> PairingEnvelope {
        PairingEnvelope(
            version: PairingEnvelope.currentVersion,
            installationID: UUID(),
            displayName: "Preview Mac",
            platform: .macOS,
            role: .homeHub,
            publicKey: Data(repeating: 0, count: 32),
            capabilities: [.syncthing, .homeHub],
            syncthingDeviceID: nil,
            controlFolderID: nil
        )
    }
    func listShares() async -> [ManagedShareRecord] { [] }
    func createOrReuseShare(at URL: URL) async throws -> ManagedShareRecord { throw ShareInviteError.invalidPayload }
    nonisolated func validateShareInvite(_ text: String) throws -> ShareInvite { try ShareInvite.decode(from: text) }
    func joinShare(_ invite: ShareInvite, at URL: URL) async throws -> ManagedShareRecord { throw ShareInviteError.invalidPayload }
    func activateReadWriteShare(shareID: UUID) async throws { _ = shareID }
    func setShareAcceptingNewRecipients(shareID: UUID, accepting: Bool) async throws { _ = (shareID, accepting) }
    func stopAcceptingShareRecipients(shareID: UUID) async throws { _ = shareID }
    func revokeShareRecipient(shareID: UUID, enrollmentID: UUID) async throws { _ = (shareID, enrollmentID) }
    func rotateShareKeys(shareID: UUID) async throws -> ManagedShareRecord { throw ShareInviteError.invalidPayload }
    func resumePendingShareOperations() async {}
    func pendingShareOperationSummaries() async -> [PendingShareOperationSummary] { [] }
    func cancelPendingShareOperation(id: String) async throws { _ = id }
    func retryPendingShareOperation(id: String) async throws { _ = id }
}
