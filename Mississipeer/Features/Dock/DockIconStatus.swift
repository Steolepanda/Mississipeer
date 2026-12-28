import Foundation

/// How the Mac app's Dock icon looks (DEC-0052).
enum DockIconMode: String, CaseIterable, Identifiable, Sendable {
    case normal, status, activity

    static let defaultsKey = "dockIconMode"
    var id: Self { self }

    var label: String {
        switch self {
        case .normal: "Normal"
        case .status: "Status color"
        case .activity: "Status and activity"
        }
    }
}

/// What the Dock icon says about sync. Separate from `SyncStatus`, which counts
/// an unplugged drive and two versions of a file as needing attention: here red
/// is only for something that is really broken.
enum DockIconStatus: Equatable, Sendable {
    /// Everything on this Mac that can sync now is up to date.
    case upToDate
    /// The fraction downloaded, or nil when only sending or indexing.
    case syncing(progress: Double?)
    /// Nothing is wrong, but nothing can sync: paused, or no device online.
    case waiting(String)
    case problem(String)

    /// How long the engine may be starting or restarting before it is a problem.
    static let engineGrace: TimeInterval = 60

    var label: String {
        switch self {
        case .upToDate: "Up to date"
        case let .syncing(progress):
            progress.map { "Syncing · \(Int($0 * 100))%" } ?? "Syncing"
        case let .waiting(reason), let .problem(reason): reason
        }
    }

    /// Whole percents, so the icon is not drawn again for less.
    var rounded: DockIconStatus {
        guard case let .syncing(progress?) = self else { return self }
        return .syncing(progress: (progress * 100).rounded(.down) / 100)
    }

    /// - Parameters:
    ///   - engineDownFor: seconds since the engine last ran, 0 while it runs.
    ///   - mountedVolumes: paths of the volumes connected now.
    static func make(
        snapshot: SyncSnapshot,
        engineDownFor: TimeInterval,
        isSending: Bool,
        mountedVolumes: Set<String>
    ) -> DockIconStatus {
        guard snapshot.serviceState == .running else {
            return engineDownFor > engineGrace
                ? .problem("The sync engine is not running")
                : .waiting("Starting sync")
        }
        let local = snapshot.folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly }
        // A folder on a drive or card that is not plugged in is simply not here.
        let present = local.filter { !isOnAbsentVolume($0, mountedVolumes: mountedVolumes) }
        let pausedDevices = Set(snapshot.devices.filter { $0.connectionState == .paused }.map { "\($0.name) paused sync" })

        for folder in present {
            switch folder.health {
            case .unavailable:
                return .problem("\(folder.name): the folder is missing")
            case let .needsAttention(message) where !pausedDevices.contains(message):
                return .problem("\(folder.name): \(folder.health.label)")
            default: continue
            }
        }

        let active = present.filter { !$0.isPaused }
        if isSending || active.contains(where: isSyncing) {
            return .syncing(progress: downloadProgress(active))
        }
        guard !local.isEmpty else { return .waiting("No folders yet") }
        guard !present.isEmpty else { return .waiting("Waiting for a drive") }
        guard !active.isEmpty else { return .waiting("Paused") }
        guard active.contains(where: { $0.peerCounts.online > 0 }) else { return .waiting("No devices online") }
        if let behind = active.first(where: { $0.needBytes > 0 || $0.needFiles > 0 }) {
            return .waiting("\(behind.name): waiting for a device")
        }
        return .upToDate
    }

    static func isOnAbsentVolume(_ folder: SyncFolder, mountedVolumes: Set<String>) -> Bool {
        guard case .unavailable = folder.health, let parts = folder.localURL?.pathComponents,
              parts.count > 2, parts[1] == "Volumes" else { return false }
        return !mountedVolumes.contains("/Volumes/\(parts[2])")
    }

    private static func isSyncing(_ folder: SyncFolder) -> Bool {
        switch folder.activity {
        case .downloading, .receivingFileList: return true
        // Regular rescans are over before the engine reports a fraction.
        case let .indexing(fraction): return fraction != nil
        case .idle: return folder.health == .syncing && folder.peerCounts.online > 0
        }
    }

    /// One fraction for all downloading folders, weighted by size.
    private static func downloadProgress(_ folders: [SyncFolder]) -> Double? {
        var left = 0.0
        var total = 0.0
        for folder in folders {
            guard case let .downloading(fraction) = folder.activity, folder.needBytes > 0 else { continue }
            let need = Double(folder.needBytes)
            left += need
            total += need / max(0.001, 1 - min(1, max(0, fraction)))
        }
        return total > 0 ? 1 - left / total : nil
    }
}
