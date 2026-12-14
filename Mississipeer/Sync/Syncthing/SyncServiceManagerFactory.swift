import Foundation
import PeerSyncKit

enum SyncServiceManagerFactory {
    /// Stands in for the login item in an ad-hoc signed Local Test build (DEC-0009).
    static let localTestAgent = LocalTestLaunchAgent(label: "com.steolepanda.mississipeer.local-test.sync-agent")

    static func makeProduction() -> any BackgroundSyncServiceManaging {
        #if os(iOS)
        EmbeddedSyncthingRuntimeManager.mississipeer()
        #else
        // Hosted unit tests run inside the app; they must never start the
        // owner's real sync engine as a side effect.
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let isLocalTestBuild = Bundle.main.object(forInfoDictionaryKey: "MississipeerLocalTestBuild") as? Bool == true
        return SyncthingServiceManager(
            names: .mississipeer,
            appSessionHelperURL: underTest ? nil : PeerSyncNames.mississipeer.helperExecutable(inAppAt: Bundle.main.bundleURL),
            localTestAgent: isLocalTestBuild ? localTestAgent : nil
        )
        #endif
    }
}
