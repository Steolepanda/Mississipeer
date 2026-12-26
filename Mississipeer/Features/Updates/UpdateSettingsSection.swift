#if os(macOS)
import SwiftUI

struct UpdateSettingsSection: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: Self.version)
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updater.checksAutomatically },
                set: updater.setChecksAutomatically
            ))
            .disabled(!updater.isAvailable)
            Toggle("Install updates automatically", isOn: Binding(
                get: { updater.checksAutomatically && updater.installsAutomatically },
                set: updater.setInstallsAutomatically
            ))
            .disabled(!updater.isAvailable || !updater.checksAutomatically)
            if updater.isAvailable {
                LabeledContent("Last checked") {
                    if let lastCheck = updater.lastCheck {
                        Text(lastCheck, format: .dateTime.day().month().hour().minute())
                    } else {
                        Text("Never")
                    }
                }
                Button("Check for Updates…", action: updater.checkForUpdates)
                    .disabled(!updater.canCheckForUpdates)
            }
            Text(updater.isAvailable
                ? "Mississipeer looks for a new version on GitHub once a day. With automatic installation, it downloads the update and installs it when you quit."
                : AppUpdater.unavailableMessage)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "–"
        let build = info["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }
}
#endif
