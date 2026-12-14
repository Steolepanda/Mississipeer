import Foundation
import PeerSyncKit

enum SyncDiagnosticsReport {
    static func make(
        snapshot: SyncSnapshot,
        generatedAt: Date = Date(),
        appVersion: String? = nil,
        operatingSystem: String? = nil,
        localTestBuild: Bool? = nil
    ) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let resolvedAppVersion = appVersion ?? {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
            return "\(version) (\(build))"
        }()
        let resolvedOperatingSystem = operatingSystem ?? ProcessInfo.processInfo.operatingSystemVersionString
        let resolvedLocalTestBuild = localTestBuild
            ?? (Bundle.main.object(forInfoDictionaryKey: "MississipeerLocalTestBuild") as? Bool == true)

        var lines = [
            "Mississipeer diagnostics (redacted)",
            "Generated: \(formatter.string(from: generatedAt))",
            "App: \(singleLine(resolvedAppVersion))",
            "OS: \(singleLine(resolvedOperatingSystem))",
            "Architecture: \(architecture)",
            "Build channel: \(resolvedLocalTestBuild ? "Local Test (not for release)" : "Release")",
            "Service: \(snapshot.serviceState.label)",
            "Background sync: \(snapshot.backgroundSyncEnabled ? "enabled" : "disabled")",
            "Home Hub: \(snapshot.isHomeHub ? "enabled" : "disabled")",
            "Overall sync: \(snapshot.overallStatus.label)",
            "Syncthing: \(singleLine(snapshot.syncthingVersion ?? "not running"))",
            "Local identity: \(snapshot.localSyncthingDeviceID == nil ? "unavailable" : "configured")",
            "Snapshot updated: \(formatter.string(from: snapshot.updatedAt))",
            "Peers: \(snapshot.devices.count)"
        ]

        for (index, device) in snapshot.devices.enumerated() {
            lines.append(
                "Peer \(index + 1): name=\(singleLine(device.name)); " +
                "state=\(device.connectionState.rawValue); " +
                "transport=\(device.connectionTransportLabel); " +
                "trust=\(device.trustState.rawValue)"
            )
        }

        lines.append("Folders: \(snapshot.folders.count)")
        for (index, folder) in snapshot.folders.enumerated() {
            let progress = Int((min(max(folder.progress, 0), 1) * 100).rounded())
            lines.append(
                "Folder \(index + 1): mode=\(folder.mode.rawValue); " +
                "health=\(folder.health.label); progress=\(progress)%; " +
                "items=\(folder.totalItems); conflicts=\(folder.conflictCount); " +
                "paused=\(folder.isPaused); remoteOnly=\(folder.isRemoteOnly); " +
                "localOnly=\(folder.isLocalOnly)"
            )
        }

        lines.append("Pending devices: \(snapshot.pendingDevices.count)")
        lines.append("Pending folders: \(snapshot.pendingFolders.count)")
        lines.append("Pending share operations: \(snapshot.pendingShareOperations.count)")
        for (index, operation) in snapshot.pendingShareOperations.enumerated() {
            lines.append(
                "Pending share \(index + 1): kind=\(operation.kind.rawValue); " +
                "state=\(operation.state.label); folder=\(singleLine(operation.folderName)); " +
                "destination=\(singleLine(operation.destinationName ?? "none"))"
            )
        }
        lines.append("Error details: \(snapshot.errorMessage == nil ? "none" : "present (redacted)")")
        lines.append("Privacy: API keys, filesystem paths, public keys, and full device identifiers are omitted.")
        return lines.joined(separator: "\n")
    }

    private static func singleLine(_ value: String) -> String {
        String(value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .prefix(120))
    }

    private static var architecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}
