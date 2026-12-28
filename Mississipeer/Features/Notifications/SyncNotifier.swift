#if os(macOS)
import AppKit
import SwiftUI
import UserNotifications

/// Shows the notifications that `SyncNotificationRules` decides on (DEC-0058).
/// macOS asks the owner for permission when the first one is due.
@MainActor
final class SyncNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SyncNotifier()
    private static let knownConflictsKey = "notify.knownConflicts"
    /// A problem is told about after a minute, also when nothing else changes.
    private static let checkInterval: Duration = .seconds(30)

    private var tasks: [Task<Void, Never>] = []
    private var rules = SyncNotificationRules(knownConflicts: nil)
    private var latest: SyncSnapshot?
    private var nameable: Set<UUID>?

    static func isOn(_ kind: SyncNotificationKind) -> Bool {
        UserDefaults.standard.object(forKey: kind.defaultsKey) as? Bool ?? true
    }

    /// `engine` is the privacy-filtered one (DEC-0033).
    func start(engine: any SyncEngineProtocol) {
        guard tasks.isEmpty, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        rules = SyncNotificationRules(
            knownConflicts: UserDefaults.standard.dictionary(forKey: Self.knownConflictsKey) as? [String: Int]
        )
        UNUserNotificationCenter.current().delegate = self
        tasks = [
            Task { [weak self] in
                for await snapshot in await engine.updates() {
                    guard let self else { return }
                    self.latest = snapshot
                    self.check()
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.checkInterval)
                    guard let self else { return }
                    self.check()
                }
            }
        ]
    }

    private func check() {
        guard let latest else { return }
        if latest.serviceState == .running {
            let folders = SyncNotificationRules.nameableFolders(latest)
            if folders != nameable {
                nameable = folders
                withdrawNotifications(exceptFor: folders)
            }
        }
        let before = rules.knownConflicts
        let due = rules.evaluate(latest)
        if rules.knownConflicts != before || UserDefaults.standard.object(forKey: Self.knownConflictsKey) == nil {
            UserDefaults.standard.set(rules.knownConflicts, forKey: Self.knownConflictsKey)
        }
        // The window in front already shows it.
        guard !NSApp.isActive else { return }
        for notification in due where Self.isOn(notification.kind) { post(notification) }
    }

    /// A folder made private later must not stay named in Notification Center.
    private func withdrawNotifications(exceptFor folders: Set<UUID>) {
        Task {
            let center = UNUserNotificationCenter.current()
            let ids = await center.deliveredNotifications().compactMap { delivered -> String? in
                guard let text = delivered.request.content.userInfo["link"] as? String,
                      case let .folder(id, _)? = URL(string: text).flatMap(MainWindowLink.init),
                      !folders.contains(id) else { return nil }
                return delivered.request.identifier
            }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    private func post(_ notification: SyncNotification) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            let link: MainWindowLink = notification.folderID.map { .folder($0, conflicts: notification.kind == .conflict) } ?? .folders
            content.userInfo = ["link": link.url.absoluteString]
            try? await center.add(UNNotificationRequest(identifier: notification.id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let text = response.notification.request.content.userInfo["link"] as? String,
              let link = URL(string: text).flatMap(MainWindowLink.init) else { return }
        await link.open()
    }
}

struct NotificationSettingsSection: View {
    var body: some View {
        Section("Notifications") {
            ForEach(SyncNotificationKind.allCases) { NotificationToggle(kind: $0) }
            Text("Shown while Mississipeer is in the background. macOS asks for permission the first time. Private folders are never named.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct NotificationToggle: View {
    let kind: SyncNotificationKind
    @AppStorage private var isOn: Bool

    init(kind: SyncNotificationKind) {
        self.kind = kind
        _isOn = AppStorage(wrappedValue: true, kind.defaultsKey)
    }

    var body: some View { Toggle(kind.label, isOn: $isOn) }
}
#endif
