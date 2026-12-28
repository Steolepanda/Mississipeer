import Combine
import Foundation
import LocalAuthentication
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Private mode (DEC-0033). Folders marked private are hidden from Folders and
/// Media until the device owner unlocks with Face ID, Touch ID, or the device
/// passcode or Mac login password. There is no separate app passcode: nothing
/// secret is stored and a forgotten code cannot lock the owner out.
///
/// This hides folders inside Mississipeer. It does not encrypt them. On Mac the
/// files stay visible in Finder; on iPhone and iPad they are moved out of the
/// Files-visible root, so the Files app and other apps' file browsers cannot
/// list them.
protocol DeviceOwnerAuthenticating: Sendable {
    /// False when the device has no passcode or password to check against.
    func canAuthenticate() -> Bool
    func authenticate(reason: String) async throws
}

enum PrivateModeError: LocalizedError, Equatable {
    case unavailable
    case cancelled
    case failed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            #if os(iOS)
            "Set a device passcode in Settings to use Private."
            #else
            "Private needs a login password or Touch ID on this Mac."
            #endif
        case .cancelled: nil
        case .failed: "Private stayed locked."
        }
    }
}

struct LocalDeviceOwnerAuthenticator: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticate(reason: String) async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw PrivateModeError.unavailable
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
                throw PrivateModeError.failed
            }
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback: throw PrivateModeError.cancelled
            case .passcodeNotSet: throw PrivateModeError.unavailable
            default: throw PrivateModeError.failed
            }
        }
    }
}

@MainActor
final class PrivateModeLock: ObservableObject {
    @Published private(set) var isUnlocked = false
    @Published private(set) var isAuthenticating = false
    /// Increases each time private mode locks, so views showing a private
    /// folder can be dismissed.
    @Published private(set) var lockGeneration = 0
    /// Sent on each lock. True when private mode locked by itself because the
    /// owner left; the app then opens on the Folders list when they return.
    let didLock = PassthroughSubject<Bool, Never>()

    private let authenticator: any DeviceOwnerAuthenticating
    private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(authenticator: any DeviceOwnerAuthenticating = LocalDeviceOwnerAuthenticator(), observesSystemLock: Bool = true) {
        self.authenticator = authenticator
        if observesSystemLock { observeLeaving() }
    }

    var canAuthenticate: Bool { authenticator.canAuthenticate() }

    /// Unlocks after the device owner authenticates. Cancelling is silent.
    func unlock() async throws {
        guard !isUnlocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            try await authenticator.authenticate(reason: "Show your private folders.")
        } catch PrivateModeError.cancelled {
            return
        }
        isUnlocked = true
        broadcast()
    }

    func lock(automatically: Bool = false) {
        guard isUnlocked else { return }
        isUnlocked = false
        lockGeneration += 1
        broadcast()
        didLock.send(automatically)
    }

    /// The current state first, then every change.
    func changes() -> AsyncStream<Bool> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.yield(isUnlocked)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations.removeValue(forKey: id) }
            }
        }
    }

    private func broadcast() {
        for continuation in continuations.values { continuation.yield(isUnlocked) }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor @Sendable (PrivateModeLock) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        observers.append((center, token))
    }

    #if os(iOS)
    /// Locks before the system takes the app switcher's picture.
    private func observeLeaving() {
        observe(.default, UIApplication.didEnterBackgroundNotification) { $0.lock(automatically: true) }
    }
    #else
    /// A Mac app stays frontmost-capable while the owner walks away, so private
    /// mode also locks when the app is hidden, the screen locks or sleeps, the
    /// Mac sleeps, or the user session switches, and when its last window is
    /// closed or minimised.
    private func observeLeaving() {
        let workspace = NSWorkspace.shared.notificationCenter
        let local = NotificationCenter.default
        let distributed = DistributedNotificationCenter.default()
        let events: [(NotificationCenter, Notification.Name)] = [
            (local, NSApplication.didHideNotification),
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (distributed, Notification.Name("com.apple.screenIsLocked")),
        ]
        for (center, name) in events {
            observe(center, name) { $0.lock(automatically: true) }
        }
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            observe(local, name) { lock in
                // A closing window still counts as visible until it has closed.
                Task { @MainActor in
                    let hasOpenWindow = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain }
                    if !hasOpenWindow { lock.lock(automatically: true) }
                }
            }
        }
    }
    #endif
}

/// Every view model reads sync state through this wrapper, so a private folder
/// and every media library bound to it disappear from the interface in one
/// place while private mode is locked (DEC-0033). The underlying engine keeps
/// syncing private folders exactly as before.
actor PrivacyFilteredSyncEngine: SyncEngineProtocol {
    private let base: any SyncEngineProtocol
    private let lock: PrivateModeLock

    init(base: any SyncEngineProtocol, lock: PrivateModeLock) {
        self.base = base
        self.lock = lock
    }

    static func visible(_ snapshot: SyncSnapshot, unlocked: Bool) -> SyncSnapshot {
        unlocked ? snapshot : snapshot.hidingPrivateFolders()
    }

    func status() async -> SyncStatus { await base.status() }

    func snapshot() async -> SyncSnapshot {
        let snapshot = await base.snapshot()
        return Self.visible(snapshot, unlocked: await lock.isUnlocked)
    }

    func synchronize() async throws { try await base.synchronize() }

    /// Totals for all folders together, like the download speed in a snapshot.
    func transferTotals() async -> TransferTotals? { await base.transferTotals() }

    func updates() async -> AsyncStream<SyncSnapshot> {
        let base = self.base
        let lock = self.lock
        var captured: AsyncStream<SyncSnapshot>.Continuation?
        let stream = AsyncStream<SyncSnapshot> { captured = $0 }
        guard let continuation = captured else { return stream }
        let latest = LatestPrivacyInputs(continuation)
        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await snapshot in await base.updates() {
                        await latest.set(snapshot: snapshot)
                    }
                }
                group.addTask {
                    for await unlocked in await lock.changes() {
                        await latest.set(unlocked: unlocked)
                    }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Starts locked, so nothing private is shown before the lock state is known.
/// It also sends each result itself: if the callers did, a snapshot filtered
/// just before a lock could be delivered after it and show private folders again.
private actor LatestPrivacyInputs {
    private let continuation: AsyncStream<SyncSnapshot>.Continuation
    private var snapshot: SyncSnapshot?
    private var unlocked = false

    init(_ continuation: AsyncStream<SyncSnapshot>.Continuation) { self.continuation = continuation }

    func set(snapshot: SyncSnapshot) {
        self.snapshot = snapshot
        send()
    }

    func set(unlocked: Bool) {
        guard unlocked != self.unlocked else { return }
        self.unlocked = unlocked
        send()
    }

    private func send() {
        guard let snapshot else { return }
        continuation.yield(PrivacyFilteredSyncEngine.visible(snapshot, unlocked: unlocked))
    }
}
