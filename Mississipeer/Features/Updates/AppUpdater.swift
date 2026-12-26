#if os(macOS)
import AppKit
import Combine
import Sparkle

/// Checks for, downloads and installs new versions of the Mac app with Sparkle (DEC-0050).
/// Sparkle keeps both preferences itself; this only mirrors them for SwiftUI.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = true
    @Published private(set) var checksAutomatically = false
    @Published private(set) var installsAutomatically = false
    @Published private(set) var lastCheck: Date?

    private let controller: SPUStandardUpdaterController?

    /// False in a build that carries no update feed.
    var isAvailable: Bool { controller != nil }

    static let unavailableMessage =
        "This copy was built for development, so it has no update feed. It is replaced by building and installing a new one."

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        // Hosted unit tests run inside the app and must never look for updates.
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !underTest, UpdateFeedConfiguration(info: info) != nil else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checksAutomatically)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$installsAutomatically)
        updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
    }

    func checkForUpdates() {
        guard let controller else {
            let alert = NSAlert()
            alert.messageText = "This Copy Doesn’t Update Itself"
            alert.informativeText = Self.unavailableMessage
            alert.runModal()
            return
        }
        controller.updater.checkForUpdates()
    }

    func setChecksAutomatically(_ value: Bool) {
        controller?.updater.automaticallyChecksForUpdates = value
    }

    func setInstallsAutomatically(_ value: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = value
    }
}
#endif
