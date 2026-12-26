import CryptoKit
import Foundation
import PeerSyncKit
import XCTest
#if os(macOS)
import AppKit
import SwiftUI
#endif
@testable import Mississipeer

final class MississipeerTests: XCTestCase {
    func testMediaAvailabilityUsesLocalCopyBeforeTrustedSources() {
        var item = SampleData.mediaItems[0]
        item.isAvailableLocally = true
        XCTAssertEqual(item.availability, .onThisDevice)
        XCTAssertEqual(item.availability.label, "On this device")

        item.isAvailableLocally = false
        item.hostedByDeviceIDs = [SampleData.macMiniID, SampleData.nasID]
        XCTAssertEqual(item.availability, .availableFromTrustedDevices(count: 2))
        XCTAssertEqual(item.availability.label, "Available from 2 trusted devices")

        item.hostedByDeviceIDs = []
        XCTAssertEqual(item.availability, .noSource)
    }

    func testSyncStatusDetailsStayPlainLanguage() {
        XCTAssertEqual(SyncStatus.ready.label, "Ready")
        XCTAssertTrue(SyncStatus.ready.detail.contains("trusted devices"))
        XCTAssertEqual(SyncStatus.offline.label, "No devices online")
        XCTAssertTrue(SyncStatus.waitingForDevice(name: "Mac mini").detail.contains("Mac mini"))
        XCTAssertEqual(DownloadStatus.completed.label, "Ready offline")
        XCTAssertTrue(DeviceRole.encryptedMirror.detail.contains("encrypted"))
    }

    func testPrimaryNavigationContainsOnlyTheThreeDestinations() {
        XCTAssertEqual(AppSection.visibleCases, [.folders, .media, .settings])
        XCTAssertEqual(MediaTab.allCases, [.library, .nowPlaying])
    }

    private func pauseTestFolder(_ name: String, paused: Bool = false, health: SyncFolderHealth = .healthy,
                                 remote: Bool = false, conflicts: Int = 0) -> SyncFolder {
        SyncFolder(
            id: UUID(), syncthingFolderID: name.lowercased(), libraryID: nil, name: name,
            localURL: remote ? nil : URL(fileURLWithPath: "/tmp/\(name)"), mode: .sendOnly,
            health: paused ? .paused : (remote ? .remoteOnly : health), progress: health == .syncing ? 0.4 : 1,
            totalBytes: 1, totalItems: 1, sharedWithDeviceIDs: [], conflictCount: conflicts,
            isPaused: paused, isRemoteOnly: remote, isShareFolder: false, lastUpdatedAt: nil
        )
    }

    @MainActor
    func testPauseAllActsOnlyOnLocalSyncedFoldersThatNeedToChange() {
        let active = pauseTestFolder("Music")
        let paused = pauseTestFolder("Movies", paused: true)
        let remote = pauseTestFolder("Photos", remote: true)
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [active, paused, remote]

        XCTAssertEqual(SyncViewModel.pausableFolders(in: snapshot).map(\.id), [active.id, paused.id])
        XCTAssertEqual(SyncViewModel.foldersToChange(allPaused: true, in: snapshot).map(\.id), [active.id])
        XCTAssertEqual(SyncViewModel.foldersToChange(allPaused: false, in: snapshot).map(\.id), [paused.id])
        XCTAssertFalse(SyncViewModel.isEverythingPaused(snapshot))

        snapshot.folders = [paused, remote]
        XCTAssertTrue(SyncViewModel.isEverythingPaused(snapshot))
        snapshot.folders = [remote]
        XCTAssertFalse(SyncViewModel.isEverythingPaused(snapshot), "Remote-only folders cannot be paused here")
    }

    @MainActor
    func testSetAllPausedSendsOnePausePerFolderAndReportsPartialFailure() async {
        let music = pauseTestFolder("Music")
        let movies = pauseTestFolder("Movies")
        let already = pauseTestFolder("Books", paused: true)
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = [music, movies, already, pauseTestFolder("Photos", remote: true)]
        let controller = MockSyncthingController()
        await controller.setFailingPauseFolderIDs([movies.id])
        let viewModel = SyncViewModel(engine: FixedSnapshotSyncEngine(snapshot), controller: controller)
        await viewModel.load()

        await viewModel.setAllPaused(true)

        let requests = await controller.pauseRequests
        XCTAssertEqual(requests.map(\.folderID), [music.id, movies.id])
        XCTAssertTrue(requests.allSatisfy(\.paused))
        XCTAssertEqual(viewModel.errorMessage, "1 of 2 folders could not be paused. Check background sync and try again.")
        XCTAssertFalse(viewModel.isWorking)
    }

    #if os(macOS)
    /// Offscreen layout check for the Resilio-style folder table; this is not
    /// interactive acceptance.
    @MainActor
    func testFolderTableRendersAtWideAndCompactWidths() async throws {
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = [
            pauseTestFolder("Music"),
            pauseTestFolder("Movies", health: .syncing),
            pauseTestFolder("Audiobooks", health: .unavailable("Folder not found")),
            pauseTestFolder("Podcasts", paused: true),
            pauseTestFolder("Photos (Mac mini)", remote: true)
        ]
        let engine = FixedSnapshotSyncEngine(snapshot)
        for (width, appearance) in [(980, NSAppearance.Name.aqua), (980, .darkAqua), (620, .aqua)] {
            let view = NavigationStack {
                FoldersView(engine: engine, controller: MockSyncthingController(),
                            indexer: MockMediaLibraryIndexer(), addAction: .constant(nil))
            }
            .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 560),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = window.contentView!.bounds
            // Test-only wait for SwiftUI tasks and layout to commit.
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 1_000)
            let mode = appearance == .darkAqua ? "dark" : "light"
            try bytes.write(to: URL(fileURLWithPath: "/private/tmp/mississipeer-folders-\(width)-\(mode).png"))
            window.close()
        }
    }

    /// Offscreen check that the Mac folder browser lists a folder's real files
    /// with sizes and kinds; this is not interactive acceptance.
    @MainActor
    func testMacFolderBrowserRendersFolderContents() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-browser-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Albums/2024"), withIntermediateDirectories: true)
        try Data(count: 4_096).write(to: root.appendingPathComponent("Albums/2024/track.mp3"))
        try Data(count: 2_048).write(to: root.appendingPathComponent("holiday.mov"))
        try Data(count: 512).write(to: root.appendingPathComponent("notes.pdf"))
        try Data(count: 8).write(to: root.appendingPathComponent(".stignore"))

        var folder = pauseTestFolder("Shared Music")
        folder.localURL = root
        folder.isSelective = true
        folder.selectedPaths = ["Albums", "chosen.mp3"]
        folder.needBytes = 6_000_000
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = [folder]
        snapshot.recentDownloadBytesPerSecond = 2_000_000
        let controller = MockSyncthingController()
        await controller.setRemoteEntries([
            RemoteFolderEntry(relativePath: "Albums", name: "Albums", isDirectory: true, byteCount: 0),
            RemoteFolderEntry(relativePath: "holiday.mov", name: "holiday.mov", isDirectory: false, byteCount: 2_048),
            RemoteFolderEntry(relativePath: "chosen.mp3", name: "chosen.mp3", isDirectory: false, byteCount: 6_000_000),
            RemoteFolderEntry(relativePath: "concert.mov", name: "concert.mov", isDirectory: false, byteCount: 900_000_000),
            RemoteFolderEntry(relativePath: "Later", name: "Later", isDirectory: true, byteCount: 0)
        ], in: "")
        let viewModel = SyncViewModel(engine: FixedSnapshotSyncEngine(snapshot), controller: controller)
        await viewModel.load()

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let view = MacFolderBrowserView(
                folderID: folder.id, root: root, viewModel: viewModel,
                searchText: .constant(""), onClose: {}, onShowDetails: {}
            )
            .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 420),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = window.contentView!.bounds
            // Test-only wait for the listing task and layout to commit.
            try await Task.sleep(for: .milliseconds(800))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 1_000)
            let mode = appearance == .darkAqua ? "dark" : "light"
            try bytes.write(to: URL(fileURLWithPath: "/private/tmp/mississipeer-mac-browser-\(mode).png"))
            window.close()
        }
    }
    #endif

    @MainActor
    func testFolderStatusSummaryReadsLikeResilioStatusBar() {
        var snapshot = SyncSnapshot.disabled
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "Sync off")
        snapshot.serviceState = .running
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "No folders yet")
        snapshot.folders = [pauseTestFolder("A"), pauseTestFolder("B")]
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "Up to date")
        snapshot.folders = [pauseTestFolder("A", health: .syncing), pauseTestFolder("B", paused: true)]
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "Syncing 1 folder · 1 paused")
        snapshot.folders = [pauseTestFolder("A", conflicts: 1), pauseTestFolder("B", health: .syncing)]
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "1 folder needs attention")
        snapshot.folders = [pauseTestFolder("A", paused: true), pauseTestFolder("B", paused: true)]
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "All 2 folders paused")
    }

    @MainActor
    func testUnifiedSyncRowsExcludeUnregisteredLocalLibraries() {
        let localID = UUID()
        let local = Library(
            id: localID,
            name: "Alpha Library",
            source: .localFolder,
            rootURL: URL(fileURLWithPath: "/tmp/alpha-library"),
            securityScopedBookmark: nil,
            mediaItemIDs: [],
            hostedByDeviceIDs: [],
            lastIndexedAt: nil
        )
        let remote = SyncFolder(
            id: UUID(), syncthingFolderID: "remote", libraryID: nil, name: "Zulu Remote",
            localURL: nil, mode: .receiveOnly, health: .remoteOnly, progress: 1,
            totalBytes: 12, totalItems: 1, sharedWithDeviceIDs: [], conflictCount: 0,
            isPaused: false, isRemoteOnly: true, isShareFolder: false, lastUpdatedAt: nil
        )
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [remote]
        let state = MediaLibraryState(
            libraries: [local], mediaItems: [], statusByLibraryID: [localID: .idle], databaseError: nil
        )

        let rows = SyncViewModel.unifiedRows(snapshot: snapshot, libraryState: state)
        XCTAssertEqual(rows.map(\.folder.name), ["Zulu Remote"])
        XCTAssertFalse(rows.contains(where: \.isLocalOnly))
    }

    @MainActor
    func testLocalOnlyConversionUsesIndexedMediaAndScanState() {
        let libraryID = UUID()
        let library = Library(
            id: libraryID, name: "Local", source: .localFolder,
            rootURL: URL(fileURLWithPath: "/tmp/local"), securityScopedBookmark: nil,
            mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil
        )
        var item = SampleData.mediaItems[0]
        item.libraryID = libraryID
        item.fileSize = 42
        let state = MediaLibraryState(
            libraries: [library], mediaItems: [item],
            statusByLibraryID: [libraryID: .scanning], databaseError: nil
        )
        let folder = SyncViewModel.localOnlyFolder(from: library, state: state)
        XCTAssertTrue(folder.isLocalOnly)
        XCTAssertEqual(folder.totalBytes, 42)
        XCTAssertEqual(folder.totalItems, 1)
        XCTAssertEqual(folder.health, .syncing)
    }

    func testPendingShareSummaryAndDiagnosticsNeverExposeQueuedPath() {
        let privatePath = "/Users/private-user/Secret Media/Movies"
        let operation = SharePendingOperation.create(URL(fileURLWithPath: privatePath, isDirectory: true))
        let redacted = operation.redactedSummary
        let summary = PendingShareOperationSummary(
            id: operation.redactedID, kind: redacted.kind, folderName: redacted.folderName,
            destinationName: redacted.destinationName, state: .failed(message: "Retry after Background Sync starts")
        )
        var snapshot = SyncSnapshot.disabled
        snapshot.pendingShareOperations = [summary]
        let report = SyncDiagnosticsReport.make(snapshot: snapshot, appVersion: "test", operatingSystem: "test", localTestBuild: false)
        XCTAssertEqual(redacted.folderName, "Movies")
        XCTAssertFalse(summary.id.contains("private-user"))
        XCTAssertFalse(report.contains(privatePath))
        XCTAssertTrue(report.contains("Pending share operations: 1"))
    }

    func testPendingShareSummaryMappingPublishesWaitingAndFailedStates() {
        let operation = SharePendingOperation.create(URL(fileURLWithPath: "/tmp/Movies", isDirectory: true))
        let waiting = PendingShareOperationSummary.make(from: [operation])
        XCTAssertEqual(waiting.first?.state, .waiting)

        let failed = PendingShareOperationSummary.make(
            from: [operation],
            errors: [operation.id: "Background Sync needs attention"]
        )
        XCTAssertEqual(failed.first?.state, .failed(message: PendingShareOperationSummary.safeFailureMessage))
    }

    func testPendingShareSummaryRedactsLegacyPersistedErrorsWithoutRewritingThem() {
        let operation = SharePendingOperation.create(URL(fileURLWithPath: "/tmp/Movies", isDirectory: true))
        let legacyError = "/private/var/mobile/Movies 192.168.1.23:22000 AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC api-secret"
        let errors = [operation.id: legacyError]
        let summary = PendingShareOperationSummary.make(from: [operation], errors: errors)
        XCTAssertEqual(errors[operation.id], legacyError)
        guard let firstSummary = summary.first,
              case let .failed(message) = firstSummary.state else {
            return XCTFail("Expected a safe failed summary")
        }
        XCTAssertEqual(message, PendingShareOperationSummary.safeFailureMessage)
        XCTAssertFalse(message.contains("/private/var/mobile"))
        XCTAssertFalse(message.contains("192.168.1.23"))
        XCTAssertFalse(message.contains("AEAQCAI"))
        XCTAssertFalse(message.contains("api-secret"))
    }

    func testCoordinatorPublishesQueuedShareSummaryImmediately() async throws {
        let root = temporaryDirectoryURL()
        #if os(macOS)
        let source = root.appendingPathComponent("Movies", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        #else
        // iOS shares only folders under the managed root (DEC-0029).
        let source = try ManagedFolderRoot.makeDestination(named: "Movies", backedUp: true)
        let sourceName = source.lastPathComponent
        defer { try? FileManager.default.removeItem(at: source) }
        #endif
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json")),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: DisabledBackgroundSyncService(),
            indexer: MockMediaLibraryIndexer()
        )

        do {
            _ = try await coordinator.createOrReuseShare(at: source)
            XCTFail("Expected the share operation to be queued while Background Sync is disabled")
        } catch is BackgroundSyncServiceError {
            // Expected: queuePending has already refreshed the coordinator.
        }

        let snapshot = await coordinator.snapshot()
        XCTAssertEqual(snapshot.pendingShareOperations.count, 1)
        XCTAssertEqual(snapshot.pendingShareOperations.first?.kind, .addFolder)
        #if os(macOS)
        XCTAssertEqual(snapshot.pendingShareOperations.first?.folderName, "Movies")
        #else
        XCTAssertEqual(snapshot.pendingShareOperations.first?.folderName, sourceName)
        #endif
    }

    #if os(iOS)
    func testPhoneRefusesToShareAFolderOutsideTheManagedRoot() async throws {
        let root = temporaryDirectoryURL()
        let outside = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json")),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: DisabledBackgroundSyncService(),
            indexer: MockMediaLibraryIndexer()
        )
        do {
            _ = try await coordinator.createOrReuseShare(at: outside)
            XCTFail("A path outside the managed root must be refused")
        } catch SyncConfigurationError.unmanagedDestination {
            let snapshot = await coordinator.snapshot()
            XCTAssertTrue(snapshot.pendingShareOperations.isEmpty, "A refused path must not be queued")
        }
    }
    #endif

    func testJoinGivesTheDaemonItsProofLabelBeforeSavingTheFolderRecord() async throws {
        let root = temporaryDirectoryURL()
        let configurationURL = root.appendingPathComponent("configuration.json")
        #if os(macOS)
        let destination = root.appendingPathComponent("Joined", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        #else
        let destination = try ManagedFolderRoot.makeDestination(named: "Join Order \(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: destination) }
        #endif
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "join-order-share",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC",
            sourcePrivateKey: Curve25519.Signing.PrivateKey()
        )
        JoinOrderURLProtocol.configure(
            localDeviceID: "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7",
            configurationURL: configurationURL,
            shareID: invite.shareID
        )
        defer { JoinOrderURLProtocol.reset() }
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [JoinOrderURLProtocol.self]
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: configurationURL),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: RunningJoinServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )

        _ = try await coordinator.joinShare(invite, at: destination)

        // A refresh that loads the saved record must find the proof label
        // already in the daemon, or it re-PUTs the folder with its plain name.
        let put = try XCTUnwrap(JoinOrderURLProtocol.firstFolderPut())
        XCTAssertTrue(put.label.hasPrefix(ShareJoinProof.labelPrefix))
        XCTAssertFalse(put.recordWasSaved)
        let saved = try await SyncConfigurationStore(fileURL: configurationURL).load()
        XCTAssertTrue(saved.shares.contains { $0.id == invite.shareID })

        // DEC-0031: a joined folder starts selective, with nothing chosen, and
        // the ignore-all file exists before the daemon first sees the folder.
        let record = try XCTUnwrap(saved.folders.first { $0.shareID == invite.shareID })
        XCTAssertTrue(record.isSelective)
        XCTAssertEqual(record.selectedPaths, [])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent(".stignore"), encoding: .utf8), "*\n")
        XCTAssertEqual(JoinOrderURLProtocol.ignorePatternsPosted().first, ["*"])
    }

    #if os(macOS)
    /// DEC-0048: a copy that is already here is refused until the owner says to
    /// use it, then joins whole, with the project rules on disk first.
    func testJoinUsesACopyThatIsAlreadyHereOnlyWhenTold() async throws {
        let root = temporaryDirectoryURL()
        let configurationURL = root.appendingPathComponent("configuration.json")
        let destination = root.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.createDirectory(at: destination.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: destination.appendingPathComponent("main.swift"))
        try Data("*.log\n".utf8).write(to: destination.appendingPathComponent(".stignore"))
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "existing-copy",
            folderName: "App", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC",
            sourcePrivateKey: Curve25519.Signing.PrivateKey()
        )
        JoinOrderURLProtocol.configure(
            localDeviceID: "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7",
            configurationURL: configurationURL, shareID: invite.shareID
        )
        defer { JoinOrderURLProtocol.reset() }
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [JoinOrderURLProtocol.self]
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: configurationURL),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: RunningJoinServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: session)
        )
        do {
            _ = try await coordinator.joinShare(invite, at: destination)
            XCTFail("A folder with files needs the owner's answer")
        } catch SyncConfigurationError.destinationNotEmpty {}
        XCTAssertNil(JoinOrderURLProtocol.firstFolderPut())

        _ = try await coordinator.joinShare(invite, at: destination, usingExistingFiles: true)
        let put = try XCTUnwrap(JoinOrderURLProtocol.firstFolderPut())
        XCTAssertTrue(put.label.hasPrefix(ShareJoinProof.labelPrefix))
        XCTAssertFalse(put.recordWasSaved)
        let saved = try await SyncConfigurationStore(fileURL: configurationURL).load()
        let record = try XCTUnwrap(saved.folders.first { $0.shareID == invite.shareID })
        XCTAssertFalse(record.isSelective)
        XCTAssertEqual(record.project, ProjectFolderSettings())
        let rules = try String(contentsOf: destination.appendingPathComponent(".stignore"), encoding: .utf8)
        XCTAssertTrue(rules.contains("\n.git\n") && rules.hasSuffix("*.log\n"))
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("main.swift"), encoding: .utf8), "mine")
    }
    #endif

    func testPairingRefusesToReplaceAnAlreadyTrustedDevice() async throws {
        let root = temporaryDirectoryURL()
        let identityStore = DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json"))
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))

        // A pairing code is not proof of ownership of the identity it names, so
        // the guard under test is that an existing trusted key can never be
        // replaced by a pasted code.
        let trustedID = UUID()
        let trustedSyncthingID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
        let otherSyncthingID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"
        let trustedKey = Data(repeating: 0x11, count: 32)
        let attackerKey = Data(repeating: 0x22, count: 32)

        try await store.save(SyncConfiguration(pairedDevices: [
            PairedDevice(
                id: trustedID, name: "Studio Mac", role: .fullLibrary, platform: .macOS,
                syncthingDeviceID: trustedSyncthingID, publicKey: trustedKey,
                publicKeyFingerprint: DeviceIdentityStore.fingerprint(for: trustedKey),
                capabilities: [.syncthing], trustState: .trusted, connectionState: .unknown,
                lastSeen: nil, hostedBytes: 0
            )
        ]))

        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: identityStore,
            serviceManager: DisabledBackgroundSyncService(),
            indexer: MockMediaLibraryIndexer()
        )

        func envelope(installationID: UUID, syncthingDeviceID: String, key: Data, name: String = "Impostor") -> PairingEnvelope {
            PairingEnvelope(
                version: PairingEnvelope.currentVersion,
                installationID: installationID,
                displayName: name,
                platform: .macOS,
                role: .fullLibrary,
                publicKey: key,
                capabilities: [.syncthing],
                syncthingDeviceID: syncthingDeviceID,
                controlFolderID: nil
            )
        }

        func assertIdentityConflict(
            _ envelope: PairingEnvelope,
            _ message: String
        ) async {
            do {
                try await coordinator.pair(using: envelope)
                XCTFail(message)
            } catch let error as PairingError {
                guard case .identityConflict = error else {
                    return XCTFail("Expected identityConflict, got \(error)")
                }
            } catch {
                XCTFail("Expected identityConflict, got \(error)")
            }
        }

        // Claiming the trusted installation id with a different key.
        await assertIdentityConflict(
            envelope(installationID: trustedID, syncthingDeviceID: otherSyncthingID, key: attackerKey),
            "A code claiming a trusted installation id must be refused"
        )
        // Claiming the trusted Syncthing device id with a different key.
        await assertIdentityConflict(
            envelope(installationID: UUID(), syncthingDeviceID: trustedSyncthingID, key: attackerKey),
            "A code claiming a trusted Syncthing device id must be refused"
        )

        // Neither attempt may have altered the trusted record.
        let afterAttacks = try await store.load()
        XCTAssertEqual(afterAttacks.pairedDevices.count, 1)
        XCTAssertEqual(afterAttacks.pairedDevices.first?.publicKey, trustedKey)
        XCTAssertEqual(afterAttacks.pairedDevices.first?.name, "Studio Mac")

        // Pairing with this Mac's own code must be refused outright.
        let localID = try await identityStore.identity().id
        do {
            try await coordinator.pair(using: envelope(
                installationID: localID, syncthingDeviceID: otherSyncthingID, key: trustedKey
            ))
            XCTFail("Expected self-pairing to be refused")
        } catch let error as PairingError {
            guard case .selfPairing = error else {
                return XCTFail("Expected selfPairing, got \(error)")
            }
        }

        // Re-pairing the same identity with the same key stays idempotent: it must
        // not be reported as a conflict. Without a running daemon the follow-up
        // REST call fails, which is not a PairingError.
        do {
            try await coordinator.pair(using: envelope(
                installationID: trustedID, syncthingDeviceID: trustedSyncthingID,
                key: trustedKey, name: "Studio Mac"
            ))
            XCTFail("Pairing should not succeed without a running daemon")
        } catch let error as PairingError {
            XCTFail("Re-pairing the same identity and key must stay idempotent, got \(error)")
        } catch {
            // Expected: BackgroundSyncServiceError.notRunning from the REST client.
        }
    }

    @MainActor
    func testQueuedShareCompletionResolvesThroughSnapshotFolderRecord() {
        let folderID = UUID()
        let folderURL = URL(fileURLWithPath: "/tmp/Movies", isDirectory: true)
        let folder = SyncFolder(
            id: folderID, syncthingFolderID: "movies", libraryID: nil, name: "Movies",
            localURL: folderURL, mode: .sendOnly, health: .healthy, progress: 1,
            totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: 0,
            isPaused: false, isRemoteOnly: false, isShareFolder: true, lastUpdatedAt: nil
        )
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [folder]
        let share = ManagedShareRecord(
            id: UUID(), folderRecordID: folderID, syncthingFolderID: "movies",
            folderName: "Movies", sourceName: "This Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: "source", readOnlyInvite: nil, readWriteInvite: nil,
            acceptedInvite: nil, activePermission: .readOnly, acceptsNewRecipients: true,
            generation: 1, revokedSyncthingDeviceIDs: [], enrollments: []
        )

        let resolved = SyncViewModel.completedSourceShare(
            snapshot: snapshot,
            shares: [share],
            queuedFolderURL: URL(fileURLWithPath: "/tmp/../tmp/Movies", isDirectory: true)
        )
        XCTAssertEqual(resolved?.id, share.id)
    }

    func testMediaItemCodableRoundTrip() throws {
        let item = SampleData.mediaItems[0]
        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(MediaItem.self, from: data)
        XCTAssertEqual(decoded, item)
    }

    func testSampleDataIsClearlyUnavailableDemoContent() {
        XCTAssertEqual(SampleData.library.source, .demo)
        XCTAssertFalse(SampleData.mediaItems.isEmpty)
        XCTAssertTrue(SampleData.mediaItems.allSatisfy { $0.source == .demo })
        XCTAssertTrue(SampleData.mediaItems.allSatisfy { !$0.isAvailableLocally && $0.localURL == nil })
    }

    func testPlaybackStateStoreRoundTrip() async throws {
        let store = MockPlaybackStateStore()
        let id = SampleData.mediaItems[0].id
        var state = PlaybackState.empty
        state.mediaItemID = id
        state.position = 245
        try await store.save(state, for: id)
        let restored = try await store.state(for: id)
        XCTAssertEqual(restored?.position, 245)
    }

    func testSQLiteSeedsOnceAndPersistsAcrossReopen() async throws {
        let URL = temporaryDatabaseURL()
        let firstDatabase = SQLiteAppDatabase(fileURL: URL, seedSnapshot: SampleData.snapshot)
        let seeded = try await firstDatabase.loadSnapshot()
        XCTAssertEqual(seeded.libraries.map(\.source), [.demo])
        XCTAssertEqual(seeded.mediaItems.count, SampleData.mediaItems.count)

        var changed = seeded
        changed.devices = []
        try await firstDatabase.saveSnapshot(changed)

        let reopened = SQLiteAppDatabase(fileURL: URL, seedSnapshot: SampleData.snapshot)
        let restored = try await reopened.loadSnapshot()
        XCTAssertTrue(restored.devices.isEmpty)
        XCTAssertEqual(restored.mediaItems.map(\.id), changed.mediaItems.map(\.id))
        XCTAssertEqual(restored.libraries.map(\.id), changed.libraries.map(\.id))
    }

    func testApplicationDatabaseRemovesLegacyDemoContentWithoutRemovingRealLibraries() async throws {
        let URL = temporaryDatabaseURL()
        let seededDatabase = SQLiteAppDatabase(fileURL: URL, seedSnapshot: SampleData.snapshot)
        _ = try await seededDatabase.loadSnapshot()

        var snapshot = try await seededDatabase.loadSnapshot()
        let realLibrary = makeLibrary(name: "Personal")
        let realItem = makeMedia(libraryID: realLibrary.id, path: "track.mp3", playbackKind: .audio)
        snapshot.libraries.append(realLibrary)
        snapshot.mediaItems.append(realItem)
        try await seededDatabase.saveSnapshot(snapshot)

        let cleanedDatabase = SQLiteAppDatabase(fileURL: URL, seedSnapshot: nil, removesDemoContent: true)
        let cleaned = try await cleanedDatabase.loadSnapshot()
        XCTAssertEqual(cleaned.libraries.map(\.id), [realLibrary.id])
        XCTAssertEqual(cleaned.mediaItems.map(\.id), [realItem.id])
        XCTAssertTrue(cleaned.devices.isEmpty)
        XCTAssertTrue(cleaned.playlists.isEmpty)
        XCTAssertTrue(cleaned.downloads.isEmpty)
    }

    func testSQLiteLibraryReplacementIsAtomicAndPreservesPlayback() async throws {
        let database = SQLiteAppDatabase(fileURL: temporaryDatabaseURL(), seedSnapshot: nil)
        var snapshot = AppSnapshot.empty
        let firstLibrary = makeLibrary(name: "First")
        let secondLibrary = makeLibrary(name: "Second")
        let firstItem = makeMedia(libraryID: firstLibrary.id, path: "one.mp3", playbackKind: .audio)
        let secondItem = makeMedia(libraryID: secondLibrary.id, path: "two.mp4", playbackKind: .video)
        snapshot.libraries = [firstLibrary, secondLibrary]
        snapshot.mediaItems = [firstItem, secondItem]
        try await database.saveSnapshot(snapshot)

        var playback = PlaybackState.empty
        playback.position = 37
        try await database.savePlaybackState(playback, for: secondItem.id)
        playback.position = 22
        try await database.savePlaybackState(playback, for: firstItem.id)

        var replacement = firstItem
        replacement.title = "Updated"
        var indexedLibrary = firstLibrary
        indexedLibrary.lastIndexedAt = Date()
        try await database.replaceMediaIndex(for: indexedLibrary, with: [replacement])

        let restored = try await database.loadSnapshot()
        XCTAssertEqual(restored.mediaItems.first(where: { $0.id == firstItem.id })?.title, "Updated")
        XCTAssertEqual(restored.mediaItems.first(where: { $0.id == firstItem.id })?.playbackPosition, 22)
        XCTAssertNotNil(restored.mediaItems.first(where: { $0.id == firstItem.id })?.lastPlayedAt)
        XCTAssertNotNil(restored.mediaItems.first(where: { $0.id == secondItem.id }))
        XCTAssertEqual(restored.playbackStates[secondItem.id]?.position, 37)
    }

    func testSQLitePlaybackCheckpointUpdatesCatalogPosition() async throws {
        let database = SQLiteAppDatabase(fileURL: temporaryDatabaseURL(), seedSnapshot: nil)
        let library = makeLibrary(name: "Local")
        let item = makeMedia(libraryID: library.id, path: "track.mp3", playbackKind: .audio)
        var snapshot = AppSnapshot.empty
        snapshot.libraries = [library]
        snapshot.mediaItems = [item]
        try await database.saveSnapshot(snapshot)

        var state = PlaybackState.empty
        state.position = 91
        try await database.savePlaybackState(state, for: item.id)
        let restored = try await database.loadSnapshot()
        XCTAssertEqual(restored.playbackStates[item.id]?.position, 91)
        XCTAssertEqual(restored.mediaItems.first?.playbackPosition, 91)
        XCTAssertNotNil(restored.mediaItems.first?.lastPlayedAt)
    }

    func testRecursiveScannerFiltersClassifiesAndKeepsStableIDs() async throws {
        let root = temporaryDirectoryURL()
        let music = root.appendingPathComponent("Music", isDirectory: true)
        let courses = root.appendingPathComponent("Courses", isDirectory: true)
        let hidden = root.appendingPathComponent(".Hidden", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: courses, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: music.appendingPathComponent("Track.mp3"))
        try Data("video".utf8).write(to: courses.appendingPathComponent("Lesson.mp4"))
        try Data("text".utf8).write(to: root.appendingPathComponent("Notes.txt"))
        try Data("hidden".utf8).write(to: hidden.appendingPathComponent("Secret.mp3"))

        let scanner = AVFoundationMediaScanner(extractor: StubMetadataExtractor())
        let library = makeLibrary(name: "Scanned", rootURL: root)
        let first = try await scanner.scan(library: library, rootURL: root, existing: [])
        XCTAssertEqual(first.mediaItems.count, 2)
        XCTAssertEqual(first.mediaItems.first(where: { $0.fileName == "Track.mp3" })?.mediaKind, .music)
        XCTAssertEqual(first.mediaItems.first(where: { $0.fileName == "Lesson.mp4" })?.mediaKind, .movie)
        XCTAssertEqual(first.mediaItems.first(where: { $0.fileName == "Track.mp3" })?.title, "Track")

        let second = try await scanner.scan(library: library, rootURL: root, existing: first.mediaItems)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: first.mediaItems.map { ($0.relativePath, $0.id) }),
            Dictionary(uniqueKeysWithValues: second.mediaItems.map { ($0.relativePath, $0.id) })
        )

        try FileManager.default.removeItem(at: music.appendingPathComponent("Track.mp3"))
        let third = try await scanner.scan(library: library, rootURL: root, existing: second.mediaItems)
        XCTAssertEqual(third.mediaItems.map(\.fileName), ["Lesson.mp4"])
    }

    /// DEC-0032: a file made online only keeps its row, ID and playback position
    /// while it is away, and gets the same row back when it is downloaded again.
    /// A file that disappears any other way is still dropped.
    func testScannerKeepsOnlineOnlyItemsAndReusesThemWhenTheyReturn() async throws {
        let root = temporaryDirectoryURL()
        let track = root.appendingPathComponent("Book.m4a")
        try Data("audio".utf8).write(to: track)
        try Data("gone".utf8).write(to: root.appendingPathComponent("Gone.mp3"))
        let scanner = AVFoundationMediaScanner(extractor: StubMetadataExtractor())
        let library = makeLibrary(name: "Scanned", rootURL: root)
        let first = try await scanner.scan(library: library, rootURL: root, existing: [])
        var items = first.mediaItems
        let bookIndex = try XCTUnwrap(items.firstIndex { $0.fileName == "Book.m4a" })
        items[bookIndex].playbackPosition = 1_234
        items[bookIndex].isAvailableLocally = false
        let bookID = items[bookIndex].id
        let modified = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: track.path)[.modificationDate] as? Date)

        try FileManager.default.removeItem(at: track)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Gone.mp3"))
        let away = try await scanner.scan(library: library, rootURL: root, existing: items)
        XCTAssertEqual(away.mediaItems.map(\.fileName), ["Book.m4a"], "Only the online-only item is kept")
        XCTAssertEqual(away.mediaItems.first?.id, bookID)
        XCTAssertEqual(away.mediaItems.first?.isAvailableLocally, false)
        XCTAssertEqual(away.mediaItems.first?.playbackPosition, 1_234)

        // Syncthing restores the original modification time on download.
        try Data("audio".utf8).write(to: track)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: track.path)
        let back = try await scanner.scan(library: library, rootURL: root, existing: away.mediaItems)
        XCTAssertEqual(back.mediaItems.first?.id, bookID, "The same row comes back")
        XCTAssertEqual(back.mediaItems.first?.isAvailableLocally, true)
        XCTAssertEqual(back.mediaItems.first?.playbackPosition, 1_234)
    }

    func testScannerPreservesExistingItemAfterTransientMetadataFailure() async throws {
        let root = temporaryDirectoryURL()
        let file = root.appendingPathComponent("bad.mp3")
        try Data("new bytes".utf8).write(to: file)
        let library = makeLibrary(name: "Scanned", rootURL: root)
        var existing = makeMedia(libraryID: library.id, path: "bad.mp3", playbackKind: .audio)
        existing.fileSize = 1
        existing.localURL = file
        let scanner = AVFoundationMediaScanner(extractor: FailingMetadataExtractor())

        let result = try await scanner.scan(library: library, rootURL: root, existing: [existing])
        XCTAssertEqual(result.mediaItems.map(\.id), [existing.id])
        XCTAssertEqual(result.skippedFileCount, 1)
    }

    func testSecurityScopedAccessRefreshesAndReferenceCounts() async throws {
        let root = temporaryDirectoryURL()
        let coder = RecordingBookmarkCoder(URL: root, isStale: true)
        let access = SecurityScopedLibraryAccess(coder: coder)
        var library = makeLibrary(name: "Local", rootURL: root)
        library.securityScopedBookmark = Data("old".utf8)

        let refreshed = try await access.register(library)
        XCTAssertEqual(refreshed.securityScopedBookmark, Data("new".utf8))
        _ = try await access.acquire(libraryID: library.id)
        _ = try await access.acquire(libraryID: library.id)
        await access.release(libraryID: library.id)
        XCTAssertEqual(coder.stopCount, 1, "Only stale-bookmark refresh should have stopped so far")
        await access.release(libraryID: library.id)
        XCTAssertEqual(coder.accessStartCount, 2, "One refresh and one reference-counted access")
        XCTAssertEqual(coder.stopCount, 2)
    }

    #if os(macOS)
    func testFSEventPathsRouteOnlyToOwningLibraries() {
        let firstID = UUID()
        let secondID = UUID()
        let roots = [
            firstID: URL(fileURLWithPath: "/Media/Music"),
            secondID: URL(fileURLWithPath: "/Media/Movies")
        ]
        let changed = FSEventsLibraryFileMonitor.libraryIDs(
            for: ["/Media/Music/Album/Track.m4a", "/Unrelated/file.mp4"],
            roots: roots
        )
        XCTAssertEqual(changed, [firstID])
    }
    #endif

    @MainActor
    func testMediaPlayerRestoresAndCheckpointsPositionAndRejectsDemo() async throws {
        let store = MockPlaybackStateStore()
        let access = SecurityScopedLibraryAccess()
        let service = MediaPlayerService(stateStore: store, libraryAccess: access)
        let file = temporaryDirectoryURL().appendingPathComponent("audio.mp3")
        try Data("placeholder".utf8).write(to: file)
        var item = makeMedia(libraryID: nil, path: "audio.mp3", playbackKind: .audio)
        item.source = .downloaded
        item.localURL = file
        var saved = PlaybackState.empty
        saved.position = 42
        saved.duration = item.duration
        try await store.save(saved, for: item.id)

        await service.load(item)
        XCTAssertEqual(service.playbackState.position, 42)
        XCTAssertTrue(service.hasPlayableItem)
        service.seek(to: 12)
        await service.checkpoint()
        let checkpoint = try await store.state(for: item.id)
        XCTAssertEqual(checkpoint?.position, 12)

        await service.load(SampleData.mediaItems[0])
        XCTAssertFalse(service.hasPlayableItem)
        XCTAssertNotNil(service.playbackError)
    }

    func testPlaylistManagerSaveAndDelete() async throws {
        let manager = MockPlaylistManager()
        let playlist = Playlist(id: UUID(), name: "Test", items: [], createdAt: Date(), updatedAt: Date())
        try await manager.save(playlist)
        let afterSave = try await manager.playlists()
        XCTAssertTrue(afterSave.contains(where: { $0.id == playlist.id }))
        try await manager.delete(id: playlist.id)
        let afterDelete = try await manager.playlists()
        XCTAssertFalse(afterDelete.contains(where: { $0.id == playlist.id }))
    }

    @MainActor
    func testMockDownloadLifecycle() async {
        let manager = MockDownloadManager()
        let media = SampleData.mediaItems[0]
        await manager.enqueueDownload(mediaItem: media)
        let queued = manager.downloads.first(where: { $0.mediaItemID == media.id })
        XCTAssertEqual(queued?.status, .queued)
        if let id = queued?.id {
            await manager.pauseDownload(id: id)
            XCTAssertEqual(manager.downloads.first(where: { $0.id == id })?.status, .paused)
            await manager.resumeDownload(id: id)
            XCTAssertEqual(manager.downloads.first(where: { $0.id == id })?.status, .downloading)
            await manager.removeLocalCopy(id: id)
            XCTAssertNil(manager.downloads.first(where: { $0.id == id }))
        }

        await manager.enqueueDownload(mediaItem: media)
        if let id = manager.downloads.first(where: { $0.mediaItemID == media.id })?.id {
            await manager.cancelDownload(id: id)
            XCTAssertEqual(manager.downloads.first(where: { $0.id == id })?.status, .cancelled)
        }
    }

    @MainActor
    func testDownloadsViewModelRemovesByDownloadIDWithoutMediaSnapshot() async {
        let download = DownloadItem(
            id: UUID(),
            mediaItemID: UUID(),
            title: "Offline item",
            sourceURL: nil,
            localURL: nil,
            status: .completed,
            progress: 1,
            bytesWritten: 100,
            totalBytes: 100,
            keepsOffline: true,
            errorDescription: nil,
            createdAt: Date()
        )
        let manager = MockDownloadManager(downloads: [download])
        let viewModel = DownloadsViewModel(manager: manager)

        await viewModel.remove(download)

        XCTAssertTrue(manager.downloads.isEmpty)
    }

    func testDeviceManagerUpdate() async {
        let manager = MockDeviceManager()
        var device = SampleData.devices[2]
        device.isOnline = true
        await manager.update(device)
        let updated = await manager.device(id: device.id)
        XCTAssertEqual(updated?.isOnline, true)
    }

    private func temporaryDatabaseURL() -> URL {
        temporaryDirectoryURL().appendingPathComponent("database.sqlite")
    }

    private func temporaryDirectoryURL() -> URL {
        TestScratch.makeDirectory()
    }

    private func makeLibrary(name: String, rootURL: URL? = nil) -> Library {
        Library(
            id: UUID(),
            name: name,
            source: .localFolder,
            rootURL: rootURL,
            securityScopedBookmark: Data("bookmark".utf8),
            mediaItemIDs: [],
            hostedByDeviceIDs: [],
            lastIndexedAt: nil
        )
    }

    private func makeMedia(libraryID: UUID?, path: String, playbackKind: MediaPlaybackKind) -> MediaItem {
        MediaItem(
            id: UUID(),
            libraryID: libraryID,
            source: .localFolder,
            title: (path as NSString).deletingPathExtension,
            artist: nil,
            albumTitle: nil,
            fileName: (path as NSString).lastPathComponent,
            relativePath: path,
            mediaKind: playbackKind == .audio ? .music : .movie,
            playbackKind: playbackKind,
            duration: 180,
            fileSize: 10,
            fileModificationDate: nil,
            contentHash: nil,
            localURL: nil,
            remoteURL: nil,
            artworkURL: nil,
            isAvailableLocally: true,
            hostedByDeviceIDs: [],
            lastPlayedAt: nil,
            playbackPosition: 0
        )
    }
}

private actor DisabledBackgroundSyncService: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}

private struct StubMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool {
        _ = typeIdentifier
        return ["mp3", "mp4", "m4a"].contains(URL.pathExtension.lowercased())
    }

    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        if URL.lastPathComponent.lowercased().contains("bad") { throw MediaScanError.notPlayable }
        let kind: MediaPlaybackKind = URL.pathExtension.lowercased() == "mp4" ? .video : .audio
        return ExtractedMediaMetadata(
            title: nil,
            artist: kind == .audio ? "Artist" : nil,
            albumTitle: kind == .audio ? "Album" : nil,
            duration: 60,
            playbackKind: kind
        )
    }
}

private struct FailingMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool {
        _ = URL
        _ = typeIdentifier
        return true
    }

    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        _ = URL
        throw MediaScanError.notPlayable
    }
}

private final class RecordingBookmarkCoder: SecurityScopedBookmarkCoding, @unchecked Sendable {
    let URL: URL
    let isStale: Bool
    private let lock = NSLock()
    private(set) var accessStartCount = 0
    private(set) var stopCount = 0

    init(URL: URL, isStale: Bool) {
        self.URL = URL
        self.isStale = isStale
    }

    func makeBookmark(for URL: URL) throws -> Data {
        _ = URL
        return Data("new".utf8)
    }

    func resolve(_ bookmark: Data, fallbackURL: URL?) throws -> BookmarkResolution {
        _ = bookmark
        _ = fallbackURL
        return BookmarkResolution(URL: URL, isStale: isStale)
    }

    func startAccessing(_ URL: URL) -> Bool {
        _ = URL
        lock.lock()
        accessStartCount += 1
        lock.unlock()
        return true
    }

    func stopAccessing(_ URL: URL) {
        _ = URL
        lock.lock()
        stopCount += 1
        lock.unlock()
    }
}

private actor FixedSnapshotSyncEngine: SyncEngineProtocol {
    private let current: SyncSnapshot

    init(_ snapshot: SyncSnapshot) { current = snapshot }

    func status() async -> SyncStatus { current.overallStatus }
    func snapshot() async -> SyncSnapshot { current }
    func updates() async -> AsyncStream<SyncSnapshot> {
        let snapshot = current
        return AsyncStream { continuation in
            continuation.yield(snapshot)
            continuation.finish()
        }
    }
    func synchronize() async throws {}
}

private actor RunningJoinServiceManager: BackgroundSyncServiceManaging {
    private let runtimeInfo = SyncthingRuntimeInfo(
        apiBaseURL: URL(string: "http://127.0.0.1:18386")!,
        apiKey: "join-order-test-api-key-value-32-chars",
        processIdentifier: nil,
        version: "v2.1.2",
        startedAt: Date(),
        syncPort: nil
    )

    func state() async -> BackgroundServiceState { .running }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { runtimeInfo }
    func openApprovalSettings() async {}
}

/// Records the first folder PUT during a join, and whether the share record
/// was already in `configuration.json` when the daemon received it.
private final class JoinOrderURLProtocol: URLProtocol, @unchecked Sendable {
    struct FolderPut {
        var label: String
        var recordWasSaved: Bool
    }

    private static let lock = NSLock()
    private static var localDeviceID = ""
    private static var configurationURL: URL?
    private static var shareID: UUID?
    private static var folderPuts: [FolderPut] = []

    static func configure(localDeviceID: String, configurationURL: URL, shareID: UUID) {
        lock.lock()
        self.localDeviceID = localDeviceID
        self.configurationURL = configurationURL
        self.shareID = shareID
        folderPuts = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        localDeviceID = ""
        configurationURL = nil
        shareID = nil
        folderPuts = []
        postedIgnores = []
        lock.unlock()
    }

    static func firstFolderPut() -> FolderPut? {
        lock.lock()
        defer { lock.unlock() }
        return folderPuts.first
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        var status = 200
        var body = Data()
        if path == "/rest/system/status" {
            Self.lock.lock()
            let id = Self.localDeviceID
            Self.lock.unlock()
            body = Data(#"{"myID":"\#(id)"}"#.utf8)
        } else if request.httpMethod == "PUT", path.hasPrefix("/rest/config/folders/") {
            recordFolderPut()
        } else if request.httpMethod == "PUT", path.hasPrefix("/rest/config/devices/") {
            // Accepted with an empty body.
        } else if request.httpMethod == "POST", path == "/rest/db/ignores" {
            let sent = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open(); defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4_096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            } ?? Data()
            Self.lock.lock()
            Self.postedIgnores.append(sent)
            Self.lock.unlock()
            body = sent
        } else {
            // Refresh reads are not under test; a failing response keeps them inert.
            status = 503
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static var postedIgnores: [Data] = []

    static func ignorePatternsPosted() -> [[String]] {
        lock.lock(); defer { lock.unlock() }
        return postedIgnores.compactMap { try? JSONDecoder().decode(SyncthingIgnorePatternsDTO.self, from: $0).ignore }
    }

    private func recordFolderPut() {
        let data = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let label = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["label"] as? String ?? ""
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var saved = false
        if let configurationURL = Self.configurationURL, let shareID = Self.shareID,
           let stored = try? Data(contentsOf: configurationURL),
           let object = try? JSONSerialization.jsonObject(with: stored) as? [String: Any],
           let shares = object["shares"] as? [[String: Any]] {
            saved = shares.contains { ($0["id"] as? String) == shareID.uuidString }
        }
        Self.folderPuts.append(FolderPut(label: label, recordWasSaved: saved))
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
