import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// DEC-0050. The whole update is tested by Scripts/test-app-update.sh.
final class AppUpdateTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    func testFeedNeedsASafeAddressAndAWholeKey() {
        func feed(_ url: String?, _ key: String?) -> UpdateFeedConfiguration? {
            var info: [String: Any] = [:]
            info["SUFeedURL"] = url
            info["SUPublicEDKey"] = key
            return UpdateFeedConfiguration(info: info)
        }
        XCTAssertNotNil(feed("https://example.com/beta.xml", key))
        XCTAssertNotNil(feed("http://127.0.0.1:8080/beta.xml", key))
        XCTAssertNil(feed("http://example.com/beta.xml", key))
        XCTAssertNil(feed("file:///tmp/beta.xml", key))
        XCTAssertNil(feed("https://example.com/beta.xml", nil))
        XCTAssertNil(feed("https://example.com/beta.xml", ""))
        XCTAssertNil(feed("https://example.com/beta.xml", Data(count: 31).base64EncodedString()))
        XCTAssertNil(feed(nil, key))
    }

    func testABuildFromXcodeHasNoUpdateFeed() {
        XCTAssertNil(UpdateFeedConfiguration(info: Bundle.main.infoDictionary ?? [:]))
    }

    #if os(macOS)
    func testANewBuildRestartsTheBackgroundHelperOnce() async throws {
        let calls = try await helperCalls(lastBuild: "2", backgroundSync: true, launches: 2)
        XCTAssertEqual(calls, [false, true])
    }

    func testNothingRestartsWithoutAnUpdateOrWithoutBackgroundSync() async throws {
        let sameBuild = try await helperCalls(lastBuild: "3", backgroundSync: true)
        XCTAssertEqual(sameBuild, [])
        let firstRecord = try await helperCalls(lastBuild: nil, backgroundSync: true)
        XCTAssertEqual(firstRecord, [])
        let switchedOff = try await helperCalls(lastBuild: "2", backgroundSync: false)
        XCTAssertEqual(switchedOff, [])
    }

    func testAFailedRestartIsTriedAgainAtTheNextLaunch() async throws {
        let calls = try await helperCalls(lastBuild: "2", backgroundSync: true, launches: 2, failures: 1)
        XCTAssertEqual(calls, [false, true, false, true])
    }

    /// Starts the coordinator as build 3 and returns what it asked of the login item.
    private func helperCalls(
        lastBuild: String?, backgroundSync: Bool, launches: Int = 1, failures: Int = 0
    ) async throws -> [Bool] {
        let suite = "AppUpdateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(lastBuild, forKey: AppBuildRecord.defaultsKey)
        let root = TestScratch.makeDirectory()
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        _ = try await store.update { $0.preferences.backgroundSyncEnabled = backgroundSync }
        let manager = RecordingServiceManager(failures: failures)
        for _ in 0..<launches {
            let coordinator = SyncthingCoordinator(
                configurationStore: store,
                identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
                serviceManager: manager,
                indexer: MockMediaLibraryIndexer(),
                appBuildRecord: AppBuildRecord(defaults: defaults, currentBuild: "3")
            )
            _ = await coordinator.snapshot()
        }
        return await manager.calls
    }
    #endif
}

#if os(macOS)
private actor RecordingServiceManager: BackgroundSyncServiceManaging {
    private(set) var calls: [Bool] = []
    private var failures: Int

    init(failures: Int) { self.failures = failures }

    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws {
        calls.append(enabled)
        if enabled, failures > 0 {
            failures -= 1
            throw BackgroundSyncServiceError.notRunning
        }
    }
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}
#endif
