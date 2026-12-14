import SwiftUI

/// The private-mode lock, when the app provides one (DEC-0033). Views rendered
/// on their own, such as previews and tests, get `nil` and show no lock.
private struct PrivateModeLockKey: EnvironmentKey {
    static let defaultValue: PrivateModeLock? = nil
}

extension EnvironmentValues {
    var privateModeLock: PrivateModeLock? {
        get { self[PrivateModeLockKey.self] }
        set { self[PrivateModeLockKey.self] = newValue }
    }
}

/// One lock button, the same in Folders and Media: closed while private
/// folders are hidden, open while they are shown.
struct PrivateModeButton: View {
    @ObservedObject var lock: PrivateModeLock
    @State private var errorMessage: String?

    var body: some View {
        Button {
            if lock.isUnlocked {
                lock.lock()
            } else {
                Task {
                    do { try await lock.unlock() } catch { errorMessage = error.localizedDescription }
                }
            }
        } label: {
            Label(
                lock.isUnlocked ? "Hide Private Folders" : "Show Private Folders",
                systemImage: lock.isUnlocked ? "lock.open.fill" : "lock.fill"
            )
        }
        .disabled(lock.isAuthenticating)
        .help(lock.isUnlocked ? "Hide private folders" : "Show private folders")
        .alert("Private", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}

#if os(iOS)
/// Covers each window while private folders are shown and the app is not in
/// front, so the app switcher never shows them. A window of its own is the only
/// thing that also covers sheets, Quick Look and full-screen video. It stays
/// until the app is in front again, when the private screens under it are gone.
@MainActor
final class PrivacyCoverWindows {
    private let lock: PrivateModeLock
    private var windows: [ObjectIdentifier: UIWindow] = [:]
    private var observers: [NSObjectProtocol] = []

    init(lock: PrivateModeLock) {
        self.lock = lock
        observe(UIScene.willDeactivateNotification) { $0.cover($1) }
        observe(UIScene.didActivateNotification) { $0.uncover($1) }
        observe(UIScene.didDisconnectNotification) { $0.uncover($1) }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func isCovering(_ scene: UIScene) -> Bool { windows[ObjectIdentifier(scene)] != nil }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor @Sendable (PrivacyCoverWindows, UIScene) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let self, let scene = note.object as? UIScene { action(self, scene) }
            }
        })
    }

    private func cover(_ scene: UIScene) {
        guard lock.isUnlocked, !isCovering(scene), let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: PrivacyCover())
        window.isHidden = false
        windows[ObjectIdentifier(scene)] = window
    }

    private func uncover(_ scene: UIScene) {
        windows.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}

private struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            Image(systemName: "lock.fill")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// A section's navigation stack, replaced whenever private mode locks. The stack
/// itself has to go: it keeps an opened folder, and any sheet or preview opened
/// from it, even when the list at its root is rebuilt.
struct PrivateModeNavigationStack<Content: View>: View {
    @ObservedObject var lock: PrivateModeLock
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack { content() }
            .id(lock.lockGeneration)
    }
}
#endif

/// The small lock shown beside a private folder's name while it is visible.
struct PrivateFolderBadge: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Private")
    }
}

/// Hosts a section that can show private folders: adds the lock button. On the
/// Mac, where a section has no navigation stack, it also rebuilds the section
/// whenever private mode locks, which closes any private folder it was showing.
/// `PrivateModeNavigationStack` does that on iPhone and iPad.
struct PrivateModeSectionHost<Content: View>: View {
    @ObservedObject var lock: PrivateModeLock
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            #if os(macOS)
            .id(lock.lockGeneration)
            #endif
            .toolbar {
                ToolbarItem(placement: .automatic) { PrivateModeButton(lock: lock) }
            }
    }
}
