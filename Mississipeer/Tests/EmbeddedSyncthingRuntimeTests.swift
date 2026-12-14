import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

final class EmbeddedSyncthingRuntimeTests: XCTestCase {
    func testHeldLateStartIsStoppedBeforeReactivationAndReusesPrivateKey() async throws {
        let engine = ControlledEmbeddedEngine()
        let keyStore = StableAPIKeyStore()
        let leaseManager = ControlledShutdownLeaseManager()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: keyStore,
            directories: try temporaryDirectories(),
            shutdownLeaseManager: leaseManager
        )
        try await manager.setEnabled(true)
        await engine.holdNextStart()

        let activation = Task { await manager.setApplicationActive(true) }
        guard await engine.waitForStart() else {
            await engine.releaseStart()
            await activation.value
            XCTFail("Start did not reach the held engine")
            return
        }
        let intentBeforeDeactivation = await manager.intentGenerationForTesting()
        let deactivation = Task { await manager.setApplicationActive(false) }
        guard await waitForIntentChange(manager, after: intentBeforeDeactivation) else {
            await engine.releaseStart()
            await activation.value
            await deactivation.value
            XCTFail("Inactive intent did not reach the manager before releasing Start")
            return
        }
        guard await leaseManager.waitForLeaseCount(1) else {
            await engine.releaseStart()
            await activation.value
            await deactivation.value
            XCTFail("Inactive intent did not request shutdown time before the held Start was released")
            return
        }
        let leasesBeforeStartRelease = await leaseManager.leaseCount()
        XCTAssertEqual(leasesBeforeStartRelease, 1)
        await leaseManager.expireCurrentLease()
        let leaseExpiredBeforeStartRelease = await leaseManager.currentLeaseEnded()
        XCTAssertTrue(leaseExpiredBeforeStartRelease)
        activation.cancel()
        await engine.releaseStart()
        await activation.value
        await deactivation.value

        let stoppedState = await manager.state()
        let runningAfterStop = await engine.isRunning()
        let stopCountAfterStop = await engine.stopCount()
        XCTAssertEqual(stoppedState, .foregroundOnly)
        XCTAssertFalse(runningAfterStop)
        XCTAssertEqual(stopCountAfterStop, 1)
        let expiredStartCleanupTransitions = await leaseManager.leaseEndTransitions(at: 0)
        XCTAssertEqual(expiredStartCleanupTransitions, 1, "Lease expiration and late cleanup must end the same assertion idempotently")

        await manager.setApplicationActive(true)
        let reactivatedState = await manager.state()
        let startCountAfterReactivation = await engine.startCount()
        XCTAssertEqual(reactivatedState, .running)
        XCTAssertEqual(startCountAfterReactivation, 2)
        let keys = await engine.receivedAPIKeys()
        XCTAssertEqual(keys, [StableAPIKeyStore.value, StableAPIKeyStore.value])
        let keyLoadCount = await keyStore.loadCount()
        XCTAssertEqual(keyLoadCount, 2)
        await manager.setApplicationActive(false)
        let finalState = await manager.state()
        XCTAssertEqual(finalState, .foregroundOnly)
    }

    func testActivationDuringLeaseEndRerunsReconciliationBeforeReturning() async throws {
        let engine = ControlledEmbeddedEngine()
        await engine.holdNextStart()
        await engine.failNextStartBeforeRunning()
        let leaseManager = ControlledShutdownLeaseManager()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories(),
            shutdownLeaseManager: leaseManager
        )
        try await manager.setEnabled(true)

        let firstActivation = Task { await manager.setApplicationActive(true) }
        guard await engine.waitForStart() else {
            await engine.releaseStart()
            await firstActivation.value
            XCTFail("Start did not reach its held call")
            return
        }
        await leaseManager.holdNextLeaseEnd()
        let inactiveGeneration = await manager.intentGenerationForTesting()
        let deactivation = Task { await manager.setApplicationActive(false) }
        guard await waitForIntentChange(manager, after: inactiveGeneration),
              await leaseManager.waitForLeaseCount(1) else {
            await engine.releaseStart()
            await leaseManager.releaseCurrentLeaseEnd()
            await firstActivation.value
            await deactivation.value
            XCTFail("Inactive intent did not acquire the shutdown lease")
            return
        }

        await engine.releaseStart()
        guard await leaseManager.waitForCurrentEndRequest() else {
            await leaseManager.releaseCurrentLeaseEnd()
            await firstActivation.value
            await deactivation.value
            XCTFail("Stable inactive reconciliation did not reach lease cleanup")
            return
        }
        let beforeReactivation = await manager.intentGenerationForTesting()
        let reactivation = Task { await manager.setApplicationActive(true) }
        guard await waitForIntentChange(manager, after: beforeReactivation) else {
            await leaseManager.releaseCurrentLeaseEnd()
            await firstActivation.value
            await deactivation.value
            await reactivation.value
            XCTFail("New active intent did not arrive while lease cleanup was held")
            return
        }

        await leaseManager.releaseCurrentLeaseEnd()
        await firstActivation.value
        await deactivation.value
        await reactivation.value

        let finalState = await manager.state()
        let starts = await engine.startCount()
        let stops = await engine.stopCount()
        let overlap = await engine.overlapObserved()
        XCTAssertEqual(finalState, .running)
        XCTAssertEqual(starts, 2, "The failed held Start is followed by one start for the newer active intent")
        XCTAssertEqual(stops, 0)
        XCTAssertFalse(overlap)
        await manager.setApplicationActive(false)
    }

    func testHeldRunningProbeReconcilesSceneChangeBeforeReturning() async throws {
        let engine = ControlledEmbeddedEngine()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories()
        )
        try await manager.setEnabled(true)
        await engine.holdNextRunningProbe()

        let activation = Task { await manager.setApplicationActive(true) }
        guard await engine.waitForRunningProbe() else {
            await engine.releaseRunningProbe()
            await activation.value
            XCTFail("Running probe did not reach its held call")
            return
        }
        let intentBeforeDeactivation = await manager.intentGenerationForTesting()
        let deactivation = Task { await manager.setApplicationActive(false) }
        guard await waitForIntentChange(manager, after: intentBeforeDeactivation) else {
            await engine.releaseRunningProbe()
            await activation.value
            await deactivation.value
            XCTFail("Inactive intent did not reach the manager before releasing Running")
            return
        }
        await engine.releaseRunningProbe()
        await activation.value
        await deactivation.value

        let runningAfterStop = await engine.isRunning()
        let stopCount = await engine.stopCount()
        let state = await manager.state()
        XCTAssertFalse(runningAfterStop)
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(state, .foregroundOnly)
    }

    func testLateStartFailureThatLeftEngineRunningIsStoppedOnInactiveIntent() async throws {
        let engine = ControlledEmbeddedEngine()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories()
        )
        try await manager.setEnabled(true)
        await engine.holdNextStart()
        await engine.failNextStartAfterStarting()

        let activation = Task { await manager.setApplicationActive(true) }
        guard await engine.waitForStart() else {
            await engine.releaseStart()
            await activation.value
            XCTFail("Start did not reach the held engine")
            return
        }
        let intentBeforeDeactivation = await manager.intentGenerationForTesting()
        let deactivation = Task { await manager.setApplicationActive(false) }
        guard await waitForIntentChange(manager, after: intentBeforeDeactivation) else {
            await engine.releaseStart()
            await activation.value
            await deactivation.value
            XCTFail("Inactive intent did not reach the manager before releasing Start")
            return
        }
        await engine.releaseStart()
        await activation.value
        await deactivation.value

        let runningAfterStop = await engine.isRunning()
        let stopCount = await engine.stopCount()
        let state = await manager.state()
        XCTAssertFalse(runningAfterStop)
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(state, .foregroundOnly)
    }

    func testReactivationWaitsForHeldStopAndNeverOverlapsEngines() async throws {
        let engine = ControlledEmbeddedEngine()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories()
        )
        try await manager.setEnabled(true)
        await manager.setApplicationActive(true)
        await engine.holdNextStop()

        let deactivation = Task { await manager.setApplicationActive(false) }
        guard await engine.waitForStop() else {
            await engine.releaseStop()
            await deactivation.value
            XCTFail("Stop did not reach the held engine")
            return
        }
        let intentBeforeActivation = await manager.intentGenerationForTesting()
        let activation = Task { await manager.setApplicationActive(true) }
        guard await waitForIntentChange(manager, after: intentBeforeActivation) else {
            await engine.releaseStop()
            await deactivation.value
            await activation.value
            XCTFail("Active intent did not reach the manager before releasing Stop")
            return
        }
        await engine.releaseStop()
        await deactivation.value
        await activation.value

        let startCount = await engine.startCount()
        let stopCount = await engine.stopCount()
        let overlap = await engine.overlapObserved()
        let state = await manager.state()
        XCTAssertEqual(startCount, 2)
        XCTAssertEqual(stopCount, 1)
        XCTAssertFalse(overlap)
        XCTAssertEqual(state, .running)
        await manager.setApplicationActive(false)
    }

    func testExpiredShutdownLeaseDoesNotCancelCleanupOrReleaseOwnership() async throws {
        let engine = ControlledEmbeddedEngine()
        let leaseManager = ControlledShutdownLeaseManager()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories(),
            shutdownLeaseManager: leaseManager
        )
        try await manager.setEnabled(true)
        await manager.setApplicationActive(true)
        await engine.holdNextStop()

        let deactivation = Task { await manager.setApplicationActive(false) }
        guard await engine.waitForStop() else {
            await engine.releaseStop()
            await deactivation.value
            XCTFail("Stop did not reach the held engine")
            return
        }
        let intentBeforeActivation = await manager.intentGenerationForTesting()
        let activation = Task { await manager.setApplicationActive(true) }
        guard await waitForIntentChange(manager, after: intentBeforeActivation) else {
            await engine.releaseStop()
            await deactivation.value
            await activation.value
            XCTFail("Active intent did not reach the manager before lease expiration")
            return
        }

        await leaseManager.expireCurrentLease()
        let expired = await leaseManager.currentLeaseEnded()
        let startsWhileStopHeld = await engine.startCount()
        let stopCountWhileHeld = await engine.stopCount()
        XCTAssertTrue(expired)
        XCTAssertEqual(startsWhileStopHeld, 1)
        XCTAssertEqual(stopCountWhileHeld, 1)

        await engine.releaseStop()
        await deactivation.value
        await activation.value
        let finalStartCount = await engine.startCount()
        let finalStopCount = await engine.stopCount()
        let overlap = await engine.overlapObserved()
        let finalState = await manager.state()
        let leaseEndTransitions = await leaseManager.currentLeaseEndTransitions()
        XCTAssertEqual(finalStartCount, 2)
        XCTAssertEqual(finalStopCount, 1)
        XCTAssertFalse(overlap)
        XCTAssertEqual(finalState, .running)
        XCTAssertEqual(leaseEndTransitions, 1, "The cleanup lease should end exactly once")
        await manager.setApplicationActive(false)
    }

    func testStartFailureCanRetryAndDiagnosticsStayRedacted() async throws {
        let engine = ControlledEmbeddedEngine()
        await engine.failNextStartBeforeRunning()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories()
        )
        await manager.setApplicationActive(true)
        do {
            try await manager.setEnabled(true)
            XCTFail("Expected first Start to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, EmbeddedSyncthingRuntimeError.startFailed.localizedDescription)
        }
        let failedState = await manager.state()
        XCTAssertEqual(failedState, .unavailable)

        try await manager.setEnabled(true)
        let retriedState = await manager.state()
        XCTAssertEqual(retriedState, .running)
        await manager.setApplicationActive(false)

        let privateValues = [
            "/private/var/mobile/Containers/private-config.json",
            "192.168.1.23:22000",
            "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC",
            StableAPIKeyStore.value,
            "Bearer super-secret-token"
        ]
        let injected = NSError(domain: "private", code: 1, userInfo: [NSLocalizedDescriptionKey: privateValues.joined(separator: " ")])
        let messages = [
            SyncDiagnosticRedactor.safeRefreshMessage(ignoring: injected),
            SyncDiagnosticRedactor.safePendingShareMessage(ignoring: injected)
        ]
        for value in privateValues {
            XCTAssertTrue(messages.allSatisfy { !$0.contains(value) })
        }
    }

    func testUnexpectedAppExitRetainsBridgeHandleUntilInactiveCleanupAndRetry() async throws {
        let engine = ControlledEmbeddedEngine()
        let manager = EmbeddedSyncthingRuntimeManager(
            engine: engine,
            apiKeyStore: StableAPIKeyStore(),
            directories: try temporaryDirectories()
        )
        try await manager.setEnabled(true)
        await manager.setApplicationActive(true)
        await engine.simulateUnexpectedExit()

        let stateAfterExit = await manager.state()
        let handleAfterExit = await engine.ownsHandle()
        XCTAssertEqual(stateAfterExit, .unavailable)
        XCTAssertTrue(handleAfterExit, "A stopped Go handle still requires explicit serialized cleanup")

        await manager.setApplicationActive(false)
        let handleAfterInactiveCleanup = await engine.ownsHandle()
        let stopsAfterCleanup = await engine.stopCount()
        let inactiveState = await manager.state()
        XCTAssertFalse(handleAfterInactiveCleanup)
        XCTAssertEqual(stopsAfterCleanup, 1)
        XCTAssertEqual(inactiveState, .foregroundOnly)

        await manager.setApplicationActive(true)
        let startsAfterRetry = await engine.startCount()
        let isRunningAfterRetry = await engine.isRunning()
        let handleAfterRetry = await engine.ownsHandle()
        let overlap = await engine.overlapObserved()
        XCTAssertEqual(startsAfterRetry, 2)
        XCTAssertTrue(isRunningAfterRetry)
        XCTAssertTrue(handleAfterRetry)
        XCTAssertFalse(overlap)
        await manager.setApplicationActive(false)
    }

    // Worded exactly as Syncthing v2.1.2 builds them: lib/model/folder.go,
    // lib/config/folderconfiguration.go and newPullError's "syncing: " prefix.
    private static let privateDatabasePath = "/private/var/mobile/Containers/Secret/index-v2"
    private static let stoppedFolderError =
        "insufficient space on disk for database (\(privateDatabasePath)): current 0.60 % < required 1 %"
    private static let blockedDownloadError =
        "syncing: insufficient space in folder \"Private Folder\" (abcd-1234) (basic:///private/var/mobile/Secret): current 4.8GB < required 1 %"

    func testStoppedFolderFormReportsLowStorage() {
        XCTAssertEqual(
            SyncDiagnosticRedactor.folderIssueMessage(statusError: Self.stoppedFolderError, fileErrors: []),
            SyncDiagnosticRedactor.lowStorage
        )
    }

    func testBlockedDownloadFormReportsLowStorageWhereverItIsListed() {
        XCTAssertEqual(
            SyncDiagnosticRedactor.folderIssueMessage(statusError: "", fileErrors: [Self.blockedDownloadError]),
            SyncDiagnosticRedactor.lowStorage
        )
        XCTAssertEqual(
            SyncDiagnosticRedactor.folderIssueMessage(
                statusError: nil,
                fileErrors: ["syncing: permission denied", Self.blockedDownloadError]
            ),
            SyncDiagnosticRedactor.lowStorage
        )
    }

    func testUnrelatedErrorsNamingTheSamePhraseDoNotReportLowStorage() {
        let fileError = "syncing: open /Users/me/insufficient space in folder/a.txt: permission denied"
        XCTAssertEqual(
            SyncDiagnosticRedactor.folderIssueMessage(statusError: nil, fileErrors: [fileError]),
            SyncDiagnosticRedactor.folderFailure
        )
        XCTAssertNil(SyncDiagnosticRedactor.folderIssueMessage(
            statusError: "folder path missing: /Users/me/insufficient space on disk for database",
            fileErrors: []
        ))
    }

    func testStaleBlockedDownloadDoesNotOutrankAnotherFolderLevelError() {
        XCTAssertEqual(
            SyncDiagnosticRedactor.folderIssueMessage(
                statusError: "folder marker missing",
                fileErrors: [Self.blockedDownloadError]
            ),
            SyncDiagnosticRedactor.folderFailure
        )
    }

    func testNoErrorsProduceNoMessage() {
        XCTAssertNil(SyncDiagnosticRedactor.folderIssueMessage(statusError: nil, fileErrors: []))
        XCTAssertNil(SyncDiagnosticRedactor.folderIssueMessage(statusError: "", fileErrors: []))
    }

    func testPublishedSnapshotShowsLowStorageWithoutPathsForBothForms() async throws {
        for fixture in [
            (state: "error", statusError: Self.stoppedFolderError, fileError: ""),
            (state: "idle", statusError: "", fileError: Self.blockedDownloadError)
        ] {
            let root = temporaryDirectoryURL()
            let folderRoot = root.appendingPathComponent("Shared", isDirectory: true)
            try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
            let folderID = "low-storage-folder-fixture"
            let configurationStore = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
            try await configurationStore.save(SyncConfiguration(
                preferences: SyncPreferences(backgroundSyncEnabled: true),
                folders: [ManagedSyncFolderRecord(
                    id: UUID(),
                    syncthingFolderID: folderID,
                    libraryID: nil,
                    name: "Low Storage Folder",
                    localURL: folderRoot,
                    mode: .sendReceive,
                    sharedWithSyncthingDeviceIDs: [],
                    isControlFolder: false,
                    createdAt: Date()
                )]
            ))
            SnapshotRedactionURLProtocol.configure(
                folderID: folderID,
                folderPath: folderRoot.path,
                error: fixture.fileError,
                folderState: fixture.state,
                folderStatusError: fixture.statusError
            )
            defer { SnapshotRedactionURLProtocol.reset() }

            let sessionConfiguration = URLSessionConfiguration.ephemeral
            sessionConfiguration.protocolClasses = [SnapshotRedactionURLProtocol.self]
            let coordinator = SyncthingCoordinator(
                configurationStore: configurationStore,
                identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
                serviceManager: SnapshotRedactionServiceManager(),
                indexer: MockMediaLibraryIndexer(),
                manifestRepository: SignedManifestRepository(
                    directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                    sequenceStateURL: root.appendingPathComponent("manifest-state.json")
                ),
                session: URLSession(configuration: sessionConfiguration)
            )

            let snapshot = await coordinator.snapshot()
            XCTAssertEqual(snapshot.folders.first?.health, .needsAttention(SyncDiagnosticRedactor.lowStorage))
            let report = SyncDiagnosticsReport.make(
                snapshot: snapshot,
                appVersion: "test",
                operatingSystem: "test",
                localTestBuild: false
            )
            for privateValue in ["/private/var/mobile", "basic://", "abcd-1234"] {
                XCTAssertFalse(SyncDiagnosticRedactor.lowStorage.contains(privateValue))
                XCTAssertFalse(report.contains(privateValue))
            }
        }
    }

    func testPublishedFolderHealthRedactsDaemonPathAddressIdentityAndCredential() async throws {
        let root = temporaryDirectoryURL()
        let folderRoot = root.appendingPathComponent("Shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
        let folderID = "redaction-folder-fixture"
        let configurationStore = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        try await configurationStore.save(SyncConfiguration(
            preferences: SyncPreferences(backgroundSyncEnabled: true),
            folders: [ManagedSyncFolderRecord(
                id: UUID(),
                syncthingFolderID: folderID,
                libraryID: nil,
                name: "Private Folder",
                localURL: folderRoot,
                mode: .sendReceive,
                sharedWithSyncthingDeviceIDs: [],
                isControlFolder: false,
                createdAt: Date()
            )]
        ))
        let privateValues = [
            "/private/var/mobile/Containers/private-folder/Secret",
            "192.168.1.23:22000",
            "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC",
            "private-test-api-key-value-32-characters"
        ]
        SnapshotRedactionURLProtocol.configure(
            folderID: folderID,
            folderPath: folderRoot.path,
            error: privateValues.joined(separator: " ")
        )
        defer { SnapshotRedactionURLProtocol.reset() }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [SnapshotRedactionURLProtocol.self]
        let coordinator = SyncthingCoordinator(
            configurationStore: configurationStore,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: SnapshotRedactionServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )

        let snapshot = await coordinator.snapshot()
        guard let folder = snapshot.folders.first,
              case let .needsAttention(message) = folder.health else {
            return XCTFail("Expected a folder health issue in the published snapshot")
        }
        XCTAssertEqual(message, SyncDiagnosticRedactor.folderFailure)
        for privateValue in privateValues {
            XCTAssertFalse(message.contains(privateValue))
        }
        let report = SyncDiagnosticsReport.make(
            snapshot: snapshot,
            appVersion: "test",
            operatingSystem: "test",
            localTestBuild: false
        )
        for privateValue in privateValues {
            XCTAssertFalse(report.contains(privateValue))
        }
    }

    func testHeldRefreshCannotPublishRunningSnapshotAfterSceneInactive() async throws {
        let root = temporaryDirectoryURL()
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [SnapshotRedactionURLProtocol.self]
        SnapshotRedactionURLProtocol.configure(holdSystemStatus: true)
        defer { SnapshotRedactionURLProtocol.reset() }
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json")),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: SceneLifecycleSnapshotServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )

        let stream = await coordinator.updates()
        var iterator = stream.makeAsyncIterator()
        let initial = await iterator.next()
        XCTAssertEqual(initial?.serviceState, .disabled)
        guard SnapshotRedactionURLProtocol.waitForHeldSystemStatus() else {
            SnapshotRedactionURLProtocol.releaseHeldSystemStatus()
            XCTFail("The first refresh did not reach its held REST response")
            return
        }

        await coordinator.setApplicationActive(false)
        let inactiveSnapshot = await iterator.next()
        XCTAssertEqual(inactiveSnapshot?.serviceState, .foregroundOnly)
        SnapshotRedactionURLProtocol.releaseHeldSystemStatus()

        let finalSnapshot = await coordinator.snapshot()
        XCTAssertEqual(finalSnapshot.serviceState, .foregroundOnly)
        let publishedStates = await coordinator.publishedServiceStatesForTesting()
        let eventLoopCount = await coordinator.eventLoopStartCountForTesting()
        XCTAssertEqual(publishedStates, [.foregroundOnly])
        XCTAssertEqual(eventLoopCount, 0)
    }

    func testConcurrentCoordinatorSubscribersShareOneRefreshAndEventLoop() async throws {
        let root = temporaryDirectoryURL()
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [SnapshotRedactionURLProtocol.self]
        SnapshotRedactionURLProtocol.configure(holdSystemStatus: true)
        defer { SnapshotRedactionURLProtocol.reset() }
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json")),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: SceneLifecycleSnapshotServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )

        let firstStream = await coordinator.updates()
        let secondStream = await coordinator.updates()
        let thirdStream = await coordinator.updates()
        var first = firstStream.makeAsyncIterator()
        var second = secondStream.makeAsyncIterator()
        var third = thirdStream.makeAsyncIterator()
        let firstInitial = await first.next()
        let secondInitial = await second.next()
        let thirdInitial = await third.next()
        XCTAssertEqual(firstInitial?.serviceState, .disabled)
        XCTAssertEqual(secondInitial?.serviceState, .disabled)
        XCTAssertEqual(thirdInitial?.serviceState, .disabled)
        guard SnapshotRedactionURLProtocol.waitForHeldSystemStatus() else {
            SnapshotRedactionURLProtocol.releaseHeldSystemStatus()
            XCTFail("The coalesced refresh did not reach its held REST response")
            return
        }

        SnapshotRedactionURLProtocol.releaseHeldSystemStatus()
        let ready = await coordinator.snapshot()
        XCTAssertEqual(ready.serviceState, .running)
        guard await waitForEventLoopStart(coordinator) else {
            XCTFail("The coordinator did not start its event loop")
            return
        }
        let statusRequestCount = SnapshotRedactionURLProtocol.requestCount(path: "/rest/system/status")
        let loopCount = await coordinator.eventLoopStartCountForTesting()
        XCTAssertEqual(statusRequestCount, 1)
        XCTAssertEqual(loopCount, 1)

        await coordinator.setApplicationActive(false)
        let finalLoopCount = await coordinator.eventLoopStartCountForTesting()
        XCTAssertEqual(finalLoopCount, 1)
    }

    func testCancelledEventResponseCannotAdvanceCursorAfterReactivation() async throws {
        let root = temporaryDirectoryURL()
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [SnapshotRedactionURLProtocol.self]
        SnapshotRedactionURLProtocol.configure(holdEventRequestCount: 3, eventIDs: [41, 1])
        defer { SnapshotRedactionURLProtocol.reset() }
        let coordinator = SyncthingCoordinator(
            configurationStore: SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json")),
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: SceneLifecycleSnapshotServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )

        let stream = await coordinator.updates()
        var iterator = stream.makeAsyncIterator()
        let initial = await iterator.next()
        XCTAssertEqual(initial?.serviceState, .disabled)
        guard SnapshotRedactionURLProtocol.waitForHeldEventRequest(1) else {
            SnapshotRedactionURLProtocol.releaseHeldEventRequest(1)
            XCTFail("The first event poll did not reach its held REST response")
            return
        }

        let oldGeneration = await coordinator.eventSourceGenerationForTesting()
        let deactivation = Task { await coordinator.setApplicationActive(false) }
        guard await waitForEventSourceGeneration(coordinator, greaterThan: oldGeneration) else {
            SnapshotRedactionURLProtocol.releaseHeldEventRequest(1)
            await deactivation.value
            XCTFail("Deactivation did not invalidate the old event source")
            return
        }

        // Reactivate while the prior URLSession response is still held. This
        // deliberately overlaps the old cancelled request with the new source.
        let activation = Task { await coordinator.setApplicationActive(true) }
        guard SnapshotRedactionURLProtocol.waitForHeldEventRequest(2) else {
            SnapshotRedactionURLProtocol.releaseHeldEventRequest(1)
            SnapshotRedactionURLProtocol.releaseHeldEventRequest(2)
            await deactivation.value
            await activation.value
            XCTFail("The replacement event source did not begin its held REST poll")
            return
        }

        SnapshotRedactionURLProtocol.releaseHeldEventRequest(1)
        SnapshotRedactionURLProtocol.releaseHeldEventRequest(2)
        guard await waitForEventCursor(coordinator, equals: 1) else {
            await deactivation.value
            await activation.value
            XCTFail("The new event source did not advance from its own event ID")
            return
        }
        guard SnapshotRedactionURLProtocol.waitForHeldEventRequest(3) else {
            SnapshotRedactionURLProtocol.releaseHeldEventRequest(3)
            await coordinator.setApplicationActive(false)
            await deactivation.value
            await activation.value
            XCTFail("The restarted loop did not issue its follow-up REST poll")
            return
        }
        guard SnapshotRedactionURLProtocol.waitForDeliveredEventResponses(2) else {
            SnapshotRedactionURLProtocol.releaseHeldEventRequest(3)
            await coordinator.setApplicationActive(false)
            await deactivation.value
            await activation.value
            XCTFail("The held REST responses did not finish after reactivation")
            return
        }
        let cursor = await coordinator.eventCursorForTesting()
        let eventLoopCount = await coordinator.eventLoopStartCountForTesting()
        let eventRequests = SnapshotRedactionURLProtocol.eventRequestSinceValues()
        let deliveredEvents = SnapshotRedactionURLProtocol.deliveredEventResponseIndexes()
        XCTAssertEqual(cursor, 1, "The cancelled source's event ID 41 must not contaminate the reset cursor")
        XCTAssertGreaterThanOrEqual(eventLoopCount, 2)
        XCTAssertGreaterThanOrEqual(eventRequests.count, 2)
        XCTAssertEqual(Array(eventRequests.prefix(3)), [0, 0, 1])
        XCTAssertEqual(Set(deliveredEvents), Set([0, 1]), "Both held REST responses should complete after their release")
        XCTAssertEqual(deliveredEvents.count, 2)

        SnapshotRedactionURLProtocol.releaseHeldEventRequest(3)
        await coordinator.setApplicationActive(false)
        await deactivation.value
        await activation.value
    }

    func testStorageFailsClosedOnSymlinkedOwnedAncestorWithoutChangingTarget() throws {
        let root = temporaryDirectoryURL()
        let trustedBase = root.appendingPathComponent("support", isDirectory: true)
        let target = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: trustedBase, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(
            at: trustedBase.appendingPathComponent("Mississipeer", isDirectory: true),
            withDestinationURL: target
        )

        let directories = EmbeddedSyncthingDirectories(
            trustedBase: trustedBase,
            rootComponents: ["Mississipeer", "EmbeddedSyncthingMobile"]
        )
        XCTAssertThrowsError(try directories.prepare())
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("EmbeddedSyncthingMobile").path))
    }

    func testStorageExcludesOnlyPrivateEngineHomeFromBackup() throws {
        let root = temporaryDirectoryURL()
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let sourceFolder = support.appendingPathComponent("UserMedia", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        let directories = EmbeddedSyncthingDirectories(
            trustedBase: support,
            rootComponents: ["Mississipeer", "EmbeddedSyncthingMobile"]
        )
        let storage = try directories.prepare()
        let mode = try FileManager.default.attributesOfItem(atPath: storage.configDirectory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.dataDirectory.path))
        #if os(iOS)
        let engineBackupState = try XCTUnwrap(directories.root?.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
        let applicationSupportBackupState = try XCTUnwrap(support.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
        let sharedAppRoot = support.appendingPathComponent("Mississipeer", isDirectory: true)
        let sharedAppRootBackupState = try XCTUnwrap(sharedAppRoot.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
        let sourceBackupState = try XCTUnwrap(sourceFolder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
        XCTAssertTrue(engineBackupState)
        XCTAssertFalse(applicationSupportBackupState)
        XCTAssertFalse(sharedAppRootBackupState)
        XCTAssertFalse(sourceBackupState)
        #endif

        let unavailable = EmbeddedSyncthingDirectories(trustedBase: nil, rootComponents: ["Mississipeer"])
        XCTAssertThrowsError(try unavailable.prepare())
    }

    private func temporaryDirectories() throws -> EmbeddedSyncthingDirectories {
        let root = temporaryDirectoryURL()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return EmbeddedSyncthingDirectories(
            trustedBase: root,
            rootComponents: ["engine-home"]
        )
    }

    private func temporaryDirectoryURL() -> URL {
        TestScratch.makeDirectory()
    }

    private func waitForIntentChange(
        _ manager: EmbeddedSyncthingRuntimeManager,
        after generation: UInt64
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if await manager.intentGenerationForTesting() != generation { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    private func waitForEventLoopStart(_ coordinator: SyncthingCoordinator) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if await coordinator.eventLoopStartCountForTesting() > 0 { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    private func waitForEventSourceGeneration(
        _ coordinator: SyncthingCoordinator,
        greaterThan generation: UInt64
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if await coordinator.eventSourceGenerationForTesting() > generation { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    private func waitForEventCursor(_ coordinator: SyncthingCoordinator, equals expected: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if await coordinator.eventCursorForTesting() == expected { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }
}

private actor StableAPIKeyStore: SyncthingAPIKeyPersisting {
    static let value = "private-test-api-key-value-32-characters"
    private(set) var loads = 0

    func loadOrCreateAPIKey() -> String {
        loads += 1
        return Self.value
    }

    func loadCount() -> Int { loads }
}

private actor ControlledEmbeddedEngine: EmbeddedSyncthingEngineDriving {
    private(set) var starts = 0
    private(set) var stops = 0
    private var running = false
    private var handleOwned = false
    private var holdStart = false
    private var holdStop = false
    private var holdRunningProbe = false
    private var failBeforeStart = false
    private var failAfterStart = false
    private var startGate: CheckedContinuation<Void, Never>?
    private var stopGate: CheckedContinuation<Void, Never>?
    private var runningGate: CheckedContinuation<Void, Never>?
    private var startEntered = false
    private var stopEntered = false
    private var runningProbeEntered = false
    private var stopsInProgress = 0
    private var overlap = false
    private var keys: [String] = []

    func holdNextStart() { holdStart = true }
    func holdNextStop() { holdStop = true }
    func holdNextRunningProbe() { holdRunningProbe = true }
    func failNextStartBeforeRunning() { failBeforeStart = true }
    func failNextStartAfterStarting() { failAfterStart = true }

    func start(configDirectory: URL, dataDirectory: URL, apiKey: String) async throws -> SyncthingRuntimeInfo {
        starts += 1
        keys.append(apiKey)
        if stopsInProgress > 0 { overlap = true }
        guard !handleOwned else { throw EmbeddedSyncthingRuntimeError.engineUnavailable }
        startEntered = true
        if holdStart {
            holdStart = false
            await withCheckedContinuation { startGate = $0 }
        }
        if failBeforeStart {
            failBeforeStart = false
            throw EmbeddedSyncthingRuntimeError.engineUnavailable
        }
        handleOwned = true
        running = true
        if failAfterStart {
            failAfterStart = false
            throw EmbeddedSyncthingRuntimeError.runtimeUnavailable
        }
        return SyncthingRuntimeInfo(
            apiBaseURL: URL(string: "http://127.0.0.1:18385")!,
            apiKey: apiKey,
            processIdentifier: nil,
            version: "v2.1.2",
            startedAt: Date(),
            syncPort: nil
        )
    }

    func stop() async throws {
        stops += 1
        stopsInProgress += 1
        stopEntered = true
        if holdStop {
            holdStop = false
            await withCheckedContinuation { stopGate = $0 }
        }
        running = false
        handleOwned = false
        stopsInProgress -= 1
    }

    func isRunning() async -> Bool {
        runningProbeEntered = true
        if holdRunningProbe {
            holdRunningProbe = false
            await withCheckedContinuation { runningGate = $0 }
        }
        return running
    }

    func waitForStart() async -> Bool { await waitUntil { startEntered } }
    func waitForStop() async -> Bool { await waitUntil { stopEntered } }
    func waitForRunningProbe() async -> Bool { await waitUntil { runningProbeEntered } }
    func releaseStart() { startGate?.resume(); startGate = nil }
    func releaseStop() { stopGate?.resume(); stopGate = nil }
    func releaseRunningProbe() { runningGate?.resume(); runningGate = nil }
    func startCount() -> Int { starts }
    func stopCount() -> Int { stops }
    func receivedAPIKeys() -> [String] { keys }
    func overlapObserved() -> Bool { overlap }
    func ownsHandle() -> Bool { handleOwned }
    func simulateUnexpectedExit() { running = false }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return condition()
    }
}

private actor ControlledShutdownLeaseManager: EmbeddedSyncthingShutdownLeaseManaging {
    private var leases: [ControlledShutdownLeaseToken] = []
    private var holdNextEnd = false

    func beginShutdownLease() async -> any EmbeddedSyncthingShutdownLeaseToken {
        let next = ControlledShutdownLeaseToken(holdEnd: holdNextEnd)
        holdNextEnd = false
        leases.append(next)
        return next
    }

    func holdNextLeaseEnd() { holdNextEnd = true }

    func waitForLeaseCount(_ expected: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while leases.count < expected, Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return leases.count >= expected
    }

    func leaseCount() -> Int { leases.count }
    func expireCurrentLease() async { await leases.last?.end() }
    func currentLeaseEnded() async -> Bool { await leases.last?.isEnded() ?? false }
    func leaseEndTransitions(at index: Int) async -> Int {
        guard leases.indices.contains(index) else { return 0 }
        return await leases[index].endTransitions()
    }

    func currentLeaseEndTransitions() async -> Int {
        await leases.last?.endTransitions() ?? 0
    }

    func waitForCurrentEndRequest() async -> Bool {
        guard let lease = leases.last else { return false }
        return await lease.waitForEndRequest()
    }

    func releaseCurrentLeaseEnd() async { await leases.last?.releaseEnd() }
}

private actor ControlledShutdownLeaseToken: EmbeddedSyncthingShutdownLeaseToken {
    private var holdEnd: Bool
    private var ended = false
    private var transitions = 0
    private var endRequested = false
    private var endGate: CheckedContinuation<Void, Never>?

    init(holdEnd: Bool = false) { self.holdEnd = holdEnd }

    func end() async {
        guard !ended else { return }
        if holdEnd {
            holdEnd = false
            endRequested = true
            await withCheckedContinuation { endGate = $0 }
        }
        guard !ended else { return }
        ended = true
        transitions += 1
    }

    func waitForEndRequest() async -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !endRequested, Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return endRequested
    }

    func releaseEnd() {
        holdEnd = false
        endGate?.resume()
        endGate = nil
    }

    func isEnded() -> Bool { ended }
    func endTransitions() -> Int { transitions }
}

private actor SnapshotRedactionServiceManager: BackgroundSyncServiceManaging {
    private var statusReads = 0
    private let runtimeInfo = SyncthingRuntimeInfo(
        apiBaseURL: URL(string: "http://127.0.0.1:18385")!,
        apiKey: "private-test-api-key-value-32-characters",
        processIdentifier: nil,
        version: "v2.1.2",
        startedAt: Date(),
        syncPort: nil
    )

    func state() async -> BackgroundServiceState {
        statusReads += 1
        return statusReads == 1 ? .running : .starting
    }

    func isForegroundOnlyRuntime() async -> Bool { false }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { runtimeInfo }
    func openApprovalSettings() async {}
}

private actor SceneLifecycleSnapshotServiceManager: BackgroundSyncServiceManaging {
    private var active = true
    private let runtimeInfo = SyncthingRuntimeInfo(
        apiBaseURL: URL(string: "http://127.0.0.1:18385")!,
        apiKey: "private-test-api-key-value-32-characters",
        processIdentifier: nil,
        version: "v2.1.2",
        startedAt: Date(),
        syncPort: nil
    )

    func state() async -> BackgroundServiceState { active ? .running : .foregroundOnly }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { runtimeInfo }
    func openApprovalSettings() async {}
    func isForegroundOnlyRuntime() async -> Bool { true }
    func restoreEnabledPreference(_ enabled: Bool) async { _ = enabled }
    func setApplicationActive(_ active: Bool) async { self.active = active }
}

private final class SnapshotRedactionURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Fixture {
        var folderID: String
        var folderPath: String
        var error: String
        var holdSystemStatus: Bool
        var holdEventRequestCount: Int
        var eventIDs: [Int]
        var folderState = "idle"
        var folderStatusError = ""
    }

    private struct RequestContext {
        var fixture: Fixture
        var statusStarted: DispatchSemaphore
        var statusRelease: DispatchSemaphore
        var eventIndex: Int?
        var eventStarted: DispatchSemaphore?
        var eventRelease: DispatchSemaphore?
    }

    private static let lock = NSLock()
    private static var fixture = Fixture(folderID: "", folderPath: "", error: "", holdSystemStatus: false, holdEventRequestCount: 0, eventIDs: [])
    private static var requestCounts: [String: Int] = [:]
    private static var statusStarted = DispatchSemaphore(value: 0)
    private static var statusRelease = DispatchSemaphore(value: 0)
    private static var eventStarted: [DispatchSemaphore] = []
    private static var eventRelease: [DispatchSemaphore] = []
    private static var eventRequestSince: [Int] = []
    private static var deliveredEventResponses: [Int] = []

    static func configure(
        folderID: String = "",
        folderPath: String = "",
        error: String = "",
        holdSystemStatus: Bool = false,
        holdEventRequestCount: Int = 0,
        eventIDs: [Int] = [],
        folderState: String = "idle",
        folderStatusError: String = ""
    ) {
        lock.lock()
        fixture = Fixture(
            folderID: folderID,
            folderPath: folderPath,
            error: error,
            holdSystemStatus: holdSystemStatus,
            holdEventRequestCount: holdEventRequestCount,
            eventIDs: eventIDs,
            folderState: folderState,
            folderStatusError: folderStatusError
        )
        requestCounts = [:]
        statusStarted = DispatchSemaphore(value: 0)
        statusRelease = DispatchSemaphore(value: 0)
        eventStarted = (0..<holdEventRequestCount).map { _ in DispatchSemaphore(value: 0) }
        eventRelease = (0..<holdEventRequestCount).map { _ in DispatchSemaphore(value: 0) }
        eventRequestSince = []
        deliveredEventResponses = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        let releases = [statusRelease] + eventRelease
        fixture = Fixture(folderID: "", folderPath: "", error: "", holdSystemStatus: false, holdEventRequestCount: 0, eventIDs: [])
        requestCounts = [:]
        eventRequestSince = []
        deliveredEventResponses = []
        lock.unlock()
        for release in releases { release.signal() }
    }

    static func waitForHeldSystemStatus() -> Bool {
        lock.lock()
        let started = statusStarted
        lock.unlock()
        return started.wait(timeout: .now() + 3) == .success
    }

    static func releaseHeldSystemStatus() {
        lock.lock()
        let release = statusRelease
        lock.unlock()
        release.signal()
    }

    static func waitForHeldEventRequest(_ oneBasedIndex: Int) -> Bool {
        lock.lock()
        let started = eventStarted.indices.contains(oneBasedIndex - 1) ? eventStarted[oneBasedIndex - 1] : nil
        lock.unlock()
        return started?.wait(timeout: .now() + 3) == .success
    }

    static func releaseHeldEventRequest(_ oneBasedIndex: Int) {
        lock.lock()
        let release = eventRelease.indices.contains(oneBasedIndex - 1) ? eventRelease[oneBasedIndex - 1] : nil
        lock.unlock()
        release?.signal()
    }

    static func eventRequestSinceValues() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return eventRequestSince
    }

    static func deliveredEventResponseIndexes() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return deliveredEventResponses
    }

    static func waitForDeliveredEventResponses(_ expected: Int) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            lock.lock()
            let count = deliveredEventResponses.count
            lock.unlock()
            if count >= expected { return true }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return false
    }

    private static func noteEventResponseDelivered(_ index: Int) {
        lock.lock()
        deliveredEventResponses.append(index)
        lock.unlock()
    }

    static func requestCount(path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCounts[path, default: 0]
    }

    private static func currentFixture(for path: String, request: URLRequest) -> RequestContext {
        lock.lock()
        defer { lock.unlock() }
        requestCounts[path, default: 0] += 1
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        // The Finder tag mirror's own subscription (DEC-0045) is not the event loop under test.
        let isMirrorSubscription = components?.queryItems?.first(where: { $0.name == "events" })?.value
            == FinderTagMirrorQueue.eventTypes.joined(separator: ",")
        if path == "/rest/events", !isMirrorSubscription {
            let since = Int(components?.queryItems?.first(where: { $0.name == "since" })?.value ?? "0") ?? 0
            eventRequestSince.append(since)
            let index = eventRequestSince.count - 1
            return RequestContext(
                fixture: fixture,
                statusStarted: statusStarted,
                statusRelease: statusRelease,
                eventIndex: index,
                eventStarted: eventStarted.indices.contains(index) ? eventStarted[index] : nil,
                eventRelease: eventRelease.indices.contains(index) ? eventRelease[index] : nil
            )
        }
        return RequestContext(fixture: fixture, statusStarted: statusStarted, statusRelease: statusRelease, eventIndex: nil, eventStarted: nil, eventRelease: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var heldContext: RequestContext?
    private var heldPath = ""

    override func startLoading() {
        guard let path = request.url?.path else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let context = Self.currentFixture(for: path, request: request)
        let current = context.fixture
        var hold: (started: DispatchSemaphore, release: DispatchSemaphore)?
        if path == "/rest/system/status", current.holdSystemStatus {
            hold = (context.statusStarted, context.statusRelease)
        }
        if let eventIndex = context.eventIndex, eventIndex < current.holdEventRequestCount,
           let eventStarted = context.eventStarted, let eventRelease = context.eventRelease {
            hold = (eventStarted, eventRelease)
        }
        guard let hold else {
            respond(context: context, path: path)
            return
        }
        // URLSession runs every custom-protocol load on one shared thread, so
        // waiting here would stall unrelated requests behind the held one. Wait
        // off that thread and deliver back on it, as URLProtocol requires.
        heldContext = context
        heldPath = path
        let clientThread = Thread.current
        hold.started.signal()
        DispatchQueue.global().async { [self] in
            _ = hold.release.wait(timeout: .now() + 20)
            perform(#selector(deliverHeldResponse), on: clientThread, with: nil,
                    waitUntilDone: false, modes: [RunLoop.Mode.common.rawValue])
        }
    }

    @objc private func deliverHeldResponse() {
        guard let context = heldContext else { return }
        heldContext = nil
        respond(context: context, path: heldPath)
    }

    private func respond(context: RequestContext, path: String) {
        let current = context.fixture
        let payload: Any
        switch path {
        case "/rest/system/status":
            payload = ["myID": "SYNCTHING-DEVICE-FIXTURE", "uptime": 10.0, "discoveryEnabled": true]
        case "/rest/system/version":
            payload = ["version": "v2.1.2"]
        case "/rest/config/devices":
            payload = [Any]()
        case "/rest/config/folders":
            payload = [[
                "id": current.folderID,
                "label": "Private Folder",
                "path": current.folderPath,
                "type": "sendreceive",
                "devices": [Any](),
                "order": "smallestFirst",
                "paused": false
            ]] as [[String: Any]]
        case "/rest/system/connections":
            payload = ["connections": [String: Any]()]
        case "/rest/cluster/pending/devices", "/rest/cluster/pending/folders":
            payload = [String: Any]()
        case "/rest/db/status":
            payload = ["state": current.folderState, "error": current.folderStatusError, "globalBytes": 0, "globalFiles": 0, "inSyncBytes": 0, "needBytes": 0, "needFiles": 0]
        case "/rest/folder/errors":
            payload = current.error.isEmpty
                ? ["errors": NSNull()]
                : ["errors": [["path": "/private/internal/path", "error": current.error]]]
        case "/rest/events":
            if let eventIndex = context.eventIndex, current.eventIDs.indices.contains(eventIndex) {
                payload = [[
                    "id": current.eventIDs[eventIndex],
                    "type": "StateChanged",
                    "time": "2026-10-03T12:00:00.000Z",
                    "data": [String: Any]()
                ]]
            } else {
                payload = [Any]()
            }
        default:
            payload = [String: Any]()
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: payload)
            guard let URL = request.url,
                  let response = HTTPURLResponse(url: URL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            if let eventIndex = context.eventIndex { Self.noteEventResponseDelivered(eventIndex) }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
