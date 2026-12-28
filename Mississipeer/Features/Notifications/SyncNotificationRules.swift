import Foundation

enum SyncNotificationKind: String, CaseIterable, Identifiable, Sendable {
    case conflict, problem, offer, download

    var id: Self { self }
    var defaultsKey: String { "notify.\(rawValue)" }
    var label: String {
        switch self {
        case .conflict: "Two versions of a file"
        case .problem: "A folder stops syncing"
        case .offer: "A device offers a folder"
        case .download: "A large download finishes"
        }
    }
}

struct SyncNotification: Equatable, Sendable {
    var kind: SyncNotificationKind
    /// The same for the same subject, so a newer notification replaces the older one.
    var id: String
    var title: String
    var body: String
    var folderID: UUID?
}

/// Decides what is worth a notification, from one snapshot to the next (DEC-0058).
/// A private folder is never named, also while private mode is unlocked: a
/// notification stays on screen after it is locked again.
struct SyncNotificationRules: Sendable {
    /// Shorter problems, such as an engine restart, pass on their own.
    static let problemDelay: TimeInterval = 60
    static let largeDownload: Int64 = 500_000_000

    /// Conflicts already told about, by folder. Kept between launches, because
    /// counting starts again at each launch.
    private(set) var knownConflicts: [String: Int]
    private var sawConflicts = Set<UUID>()
    /// On the very first run existing conflicts are only noted.
    private let firstRunUntil: Date?
    private var problemSince: [UUID: Date] = [:]
    private var toldProblems = Set<UUID>()
    private var knownOffers: Set<String>?
    private var largestNeed: [UUID: Int64] = [:]

    /// `knownConflicts` is nil when nothing was ever saved.
    init(knownConflicts: [String: Int]?, now: Date = Date()) {
        self.knownConflicts = knownConflicts ?? [:]
        firstRunUntil = knownConflicts == nil ? now.addingTimeInterval(SyncFolderConflictCounts.recountInterval) : nil
    }

    mutating func evaluate(_ snapshot: SyncSnapshot, now: Date = Date()) -> [SyncNotification] {
        guard snapshot.serviceState == .running else { return [] }
        let folders = snapshot.folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly && !$0.isPrivate }
        let isFirstLook = knownOffers == nil
        var result = folders.compactMap { conflict(in: $0, now: now) }
        result += problems(in: folders, devices: snapshot.devices, isFirstLook: isFirstLook, now: now)
        result += folders.compactMap { finishedDownload(of: $0) }

        let offers = Set(snapshot.pendingFolders.map(\.id))
        for offer in snapshot.pendingFolders where knownOffers?.contains(offer.id) == false {
            let device = snapshot.devices.first { $0.syncthingDeviceID == offer.offeredBySyncthingDeviceID }?.name ?? "Another device"
            result.append(SyncNotification(
                kind: .offer, id: "offer-\(offer.id)", title: "\(device) offers a folder",
                // Not named: it may be private on that device, which this Mac cannot know.
                body: "Open Folders to see it and choose where to put it.", folderID: nil
            ))
        }
        knownOffers = offers
        return result
    }

    /// Folders a notification may name.
    static func nameableFolders(_ snapshot: SyncSnapshot) -> Set<UUID> {
        Set(snapshot.folders.filter { !$0.isPrivate }.map(\.id))
    }

    private mutating func conflict(in folder: SyncFolder, now: Date) -> SyncNotification? {
        let count = folder.conflictCount
        // Zero can mean "not counted yet" until a count was seen in this run.
        guard count > 0 || sawConflicts.contains(folder.id) else { return nil }
        sawConflicts.insert(folder.id)
        let known = knownConflicts[folder.id.uuidString] ?? 0
        guard count != known else { return nil }
        knownConflicts[folder.id.uuidString] = count
        guard count > known, firstRunUntil.map({ now >= $0 }) ?? true else { return nil }
        return SyncNotification(
            kind: .conflict, id: "conflict-\(folder.id)", title: "Two versions in \(folder.name)",
            body: count == 1 ? "A file was changed on two devices. Compare the versions and choose one."
                : "\(count) files were changed on two devices. Compare the versions and choose.",
            folderID: folder.id
        )
    }

    private mutating func problems(in folders: [SyncFolder], devices: [PairedDevice], isFirstLook: Bool, now: Date) -> [SyncNotification] {
        // Another device pausing sync is that owner's choice, not a problem here.
        let pausedDevices = Set(devices.filter { $0.connectionState == .paused }.map { "\($0.name) paused sync" })
        var result: [SyncNotification] = []
        for folder in folders {
            let message: String?
            switch folder.health {
            case let .needsAttention(text) where !pausedDevices.contains(text): message = folder.health.label
            case .unavailable where !folder.isDriveDisconnected: message = "The folder is missing."
            default: message = nil
            }
            guard let message else {
                problemSince[folder.id] = nil
                toldProblems.remove(folder.id)
                continue
            }
            // What is already wrong at launch is on screen in Folders.
            if isFirstLook { toldProblems.insert(folder.id) }
            let since = problemSince[folder.id] ?? now
            problemSince[folder.id] = since
            guard !toldProblems.contains(folder.id), now.timeIntervalSince(since) >= Self.problemDelay else { continue }
            toldProblems.insert(folder.id)
            result.append(SyncNotification(
                kind: .problem, id: "problem-\(folder.id)", title: "\(folder.name) is not syncing", body: message, folderID: folder.id
            ))
        }
        return result
    }

    private mutating func finishedDownload(of folder: SyncFolder) -> SyncNotification? {
        if folder.needBytes > 0 {
            // Counted only while files really arrive, not when a choice is undone.
            if case .downloading = folder.activity { largestNeed[folder.id] = max(largestNeed[folder.id] ?? 0, folder.needBytes) }
            return nil
        }
        // Without a status from the engine everything reads as zero.
        guard folder.totalBytes > 0, folder.needFiles == 0, !folder.isPaused, let size = largestNeed.removeValue(forKey: folder.id),
              size >= Self.largeDownload else { return nil }
        return SyncNotification(
            kind: .download, id: "download-\(folder.id)", title: "\(folder.name) finished downloading",
            body: ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + " arrived.", folderID: folder.id
        )
    }
}
