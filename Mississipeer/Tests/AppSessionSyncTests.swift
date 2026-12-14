import Darwin
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// DEC-0023: sync runs whenever the app is open, independent of the login item. The helper
/// arguments, supervisor lock and service manager are tested in PeerSyncKit.
final class AppSessionSyncTests: XCTestCase {
    func testAppSessionRuntimeCreatesControlFolderAndObservesAStartingDaemon() async throws {
        let root = TestScratch.makeDirectory()
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        let manager = AppSessionServiceManager(approvalRequired: true)
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: manager,
            indexer: MockMediaLibraryIndexer()
        )

        let snapshot = await coordinator.snapshot()
        XCTAssertEqual(snapshot.serviceState, .starting)
        XCTAssertFalse(snapshot.backgroundSyncEnabled, "The login item stays off; sync runs for the open app")
        XCTAssertTrue(snapshot.backgroundApprovalRequired)
        let configuration = try await store.load()
        XCTAssertNotNil(configuration.controlFolderID)
        XCTAssertEqual(configuration.folders.filter(\.isControlFolder).count, 1)
        let launches = await manager.ensureCalls
        XCTAssertGreaterThan(launches, 0)

        #if DEBUG
        // The event loop must run while the daemon is still starting;
        // otherwise nothing would refresh the snapshot once it answers.
        var started = 0
        for _ in 0..<50 {
            started = await coordinator.eventLoopStartCountForTesting()
            if started > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(started, 1)
        #endif

        // A second bootstrap path must not add another control folder.
        _ = await coordinator.snapshot()
        let reloaded = try await store.load()
        XCTAssertEqual(reloaded.folders.filter(\.isControlFolder).count, 1)
    }

    func testRuntimeWithoutAppSessionDoesNotCreateControlFolderOrObserve() async throws {
        let root = TestScratch.makeDirectory()
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: NoAppSessionServiceManager(),
            indexer: MockMediaLibraryIndexer()
        )

        let snapshot = await coordinator.snapshot()
        XCTAssertEqual(snapshot.serviceState, .disabled)
        XCTAssertFalse(snapshot.backgroundApprovalRequired)
        let configuration = try await store.load()
        XCTAssertNil(configuration.controlFolderID)
        #if DEBUG
        try await Task.sleep(for: .milliseconds(100))
        let started = await coordinator.eventLoopStartCountForTesting()
        XCTAssertEqual(started, 0)
        #endif
    }
}

private actor AppSessionServiceManager: BackgroundSyncServiceManaging {
    let approvalRequired: Bool
    private(set) var ensureCalls = 0

    init(approvalRequired: Bool) { self.approvalRequired = approvalRequired }

    func state() async -> BackgroundServiceState { .starting }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
    func ensureAppSessionRuntime() async -> Bool {
        ensureCalls += 1
        return true
    }
    func backgroundRegistrationRequiresApproval() async -> Bool { approvalRequired }
}

private actor NoAppSessionServiceManager: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}
