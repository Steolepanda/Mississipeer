import SwiftUI

@main
struct MississipeerApp: App {
    @StateObject private var container = AppContainer()
    #if os(macOS)
    @StateObject private var updater = AppUpdater()
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    #endif
    #if os(iOS)
    /// Lets the full-screen video player turn the interface sideways.
    @UIApplicationDelegateAdaptor(MississipeerAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @AppStorage(MenuBarIcon.defaultsKey) private var showsMenuBarIcon = true
    #endif
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system

    private static let mainWindowID = "main"

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            let content = RootView()
                .environmentObject(container)
                .environment(\.privateModeLock, container.privateMode)
                .tint(AppTheme.accent)
                .preferredColorScheme(appearance.colorScheme)
                #if os(macOS)
                .environmentObject(updater)
                // A link or an export file opens in the window that is there.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif

            if #available(iOS 17.0, macOS 14.0, *) {
                content
                    .task { await applyInitialScenePhase() }
                    .onChange(of: scenePhase) { _, phase in scenePhaseDidChange(phase) }
            } else {
                content
                    .task { await applyInitialScenePhase() }
                    .onChange(of: scenePhase) { phase in scenePhaseDidChange(phase) }
            }
        }

        #if os(macOS)
        .defaultSize(width: 1_180, height: 760)
        .commands {
            MainWindowCommands(container: container, windowID: Self.mainWindowID)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…", action: updater.checkForUpdates)
                    .disabled(!updater.canCheckForUpdates)
            }
            CommandMenu("Playback") {
                Button("Play / Pause") { container.playerViewModel.togglePlayback() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(!container.mediaPlayer.hasPlayableItem)
                Button("Back 15 Seconds") { container.playerViewModel.skip(by: -15) }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                    .disabled(!container.mediaPlayer.hasPlayableItem)
                Button("Forward 30 Seconds") { container.playerViewModel.skip(by: 30) }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                    .disabled(!container.mediaPlayer.hasPlayableItem)
                Button("Next Item") { Task { await container.playerViewModel.next() } }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                    .disabled(!container.mediaPlayer.hasPlayableItem)
                Button("Previous Item") { Task { await container.playerViewModel.previous() } }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
                    .disabled(!container.mediaPlayer.hasPlayableItem)
            }
        }
        #endif

        #if os(macOS)
        MenuBarExtra(isInserted: Binding(
            get: { showsMenuBarIcon && MenuBarIcon.isAvailable }, set: { showsMenuBarIcon = $0 }
        )) {
            MenuBarPanel(container: container)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
        #endif
    }

    private func applyInitialScenePhase() async {
        #if os(macOS)
        DockIconController.shared.start(engine: container.alwaysLockedSyncEngine)
        SyncNotifier.shared.start(engine: container.alwaysLockedSyncEngine)
        DriveObserver.shared.start(controller: container.syncthingController)
        #endif
        guard let foreground = ApplicationScenePolicy.foregroundIntent(for: scenePhase) else { return }
        await container.setApplicationActive(foreground)
    }

    private func scenePhaseDidChange(_ phase: ScenePhase) {
        if phase != .active {
            Task { await container.mediaPlayer.checkpoint() }
        }
        #if os(iOS)
        guard let foreground = ApplicationScenePolicy.foregroundIntent(for: phase) else { return }
        Task { await container.setApplicationActive(foreground) }
        #endif
    }
}
