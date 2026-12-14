import PeerSyncKit
import XCTest
@testable import Mississipeer

/// The literal names existing installations depend on. A failure here means an update
/// would lose someone's engine, settings, keys or share links: fix the code, not the test.
final class MississipeerNamesTests: XCTestCase {
    private let names = PeerSyncNames.mississipeer

    func testNamesNeverChange() throws {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        XCTAssertEqual(names, PeerSyncNames(
            syncDirectory: support.appendingPathComponent("Mississipeer", isDirectory: true)
                .appendingPathComponent("Sync", isDirectory: true),
            embeddedEngineFolders: ["Mississipeer", "EmbeddedSyncthingMobile"],
            guiPorts: 8385...8585,
            syncPorts: 22001...22999,
            guiUserPrefix: "mississipeer",
            helperBundleIdentifier: "com.steolepanda.mississipeer.sync-agent",
            helperAppName: "MississipeerSyncAgent",
            identityKeychainService: "com.steolepanda.mississipeer.device-identity",
            apiKeychainService: "com.steolepanda.mississipeer.syncthing-api",
            keychainGroupSuffix: "com.steolepanda.mississipeer.shared",
            inviteURLScheme: "mississipeer",
            proofLabelPrefix: "Mississipeer Share Join v2:"
        ))
    }

    func testFilesNeverMove() {
        let root = names.syncDirectory.path
        XCTAssertTrue(root.hasSuffix("/Application Support/Mississipeer/Sync"))
        XCTAssertEqual(SyncPaths.syncDirectory().path, root)
        XCTAssertEqual(SyncPaths.runtimeFileURL().path, root + "/runtime.json")
        XCTAssertEqual(SyncPaths.heartbeatFileURL().path, root + "/heartbeat.json")
        XCTAssertEqual(SyncPaths.syncthingHomeURL().path, root + "/Syncthing")
        XCTAssertEqual(SyncPaths.configurationFileURL().path, root + "/configuration.json")
        XCTAssertEqual(SyncPaths.localTestIdentityFileURL().path, root + "/local-test-identity.json")
        XCTAssertEqual(SyncPaths.manifestDirectory().path, root + "/Control/manifests")
        // Used only by the helper, which has no test bundle.
        XCTAssertEqual(names.supervisorLockFile.path, root + "/agent.lock")
        XCTAssertEqual(names.settingsFile.path, root + "/daemon-settings.json")
        XCTAssertEqual(names.engineLogFile.path, root + "/syncthing.log")
        XCTAssertEqual(names.diagnosticFile.path, root + "/agent-error.log")
    }

    func testCodeUsesTheNames() {
        XCTAssertEqual(KeychainAccessGroup.suffix, "com.steolepanda.mississipeer.shared")
        XCTAssertEqual(ShareJoinProof.labelPrefix, "Mississipeer Share Join v2:")
        XCTAssertEqual(SyncthingRelease.version, "v2.1.2")
        XCTAssertEqual(EmbeddedSyncthingRuntimeManager.supportedVersion, "v2.1.2")
        XCTAssertEqual(SyncServiceManagerFactory.localTestAgent.label, "com.steolepanda.mississipeer.local-test.sync-agent")
    }

    /// The built app must declare the same names the code looks for.
    func testBuiltAppDeclaresTheNames() throws {
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        XCTAssertTrue(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.contains(names.inviteURLScheme))
        #if os(macOS)
        let helper = names.helperExecutable(inAppAt: Bundle.main.bundleURL)
        XCTAssertEqual(
            helper.path,
            Bundle.main.bundlePath
                + "/Contents/Library/LoginItems/MississipeerSyncAgent.app/Contents/MacOS/MississipeerSyncAgent"
        )
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helper.path))
        let helperApp = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(Bundle(url: helperApp)?.bundleIdentifier, names.helperBundleIdentifier)
        // Agents and Claude Code hooks call the tool by this path.
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mississipeerctl")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: tool.path))
        #endif
    }
}
