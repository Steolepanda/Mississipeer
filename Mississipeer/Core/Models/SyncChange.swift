import Foundation
import PeerSyncKit

/// One file that changed in a synced folder (DEC-0057).
struct SyncChange: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case updated, deleted }

    /// The engine keeps these apart from its other events, with their own numbering.
    static let eventTypes = ["LocalChangeDetected", "RemoteChangeDetected"]

    var syncthingFolderID: String
    /// Folder-relative.
    var path: String
    var kind: Kind
    /// Nil when it changed on this device.
    var deviceName: String?
    var at: Date

    var id: String { "\(syncthingFolderID)/\(path)@\(at.timeIntervalSince1970)" }
    var name: String { (path as NSString).lastPathComponent }

    var summary: String {
        switch (kind, deviceName) {
        case (.updated, nil): "Changed on this Mac"
        case (.deleted, nil): "Deleted on this Mac"
        case let (.updated, name?): "Received from \(name)"
        case let (.deleted, name?): "Deleted by \(name)"
        }
    }

    /// `deviceNames` is keyed by the short device ID the engine puts in these events.
    static func changes(
        in events: [SyncthingEventDTO], folderIDs: Set<String>, localDeviceID: String?, deviceNames: [String: String]
    ) -> [SyncChange] {
        events.compactMap { event in
            guard eventTypes.contains(event.type), case let .object(data)? = event.data,
                  case let .string(folderID)? = data["folderID"] ?? data["folder"], folderIDs.contains(folderID),
                  case let .string(path)? = data["path"], !path.isEmpty,
                  case let .string(action)? = data["action"] else { return nil }
            if case .string("dir")? = data["type"] { return nil }
            var author: String?
            if case let .string(id)? = data["modifiedBy"], !id.isEmpty { author = id }
            let isLocal = event.type == "LocalChangeDetected" || author.map { localDeviceID?.hasPrefix($0) == true } == true
            return SyncChange(
                syncthingFolderID: folderID, path: path, kind: action == "deleted" ? .deleted : .updated,
                deviceName: isLocal ? nil : author.flatMap { deviceNames[$0] } ?? "another device",
                at: event.time
            )
        }
    }

    /// A folder that is hidden, removed or not synced here shows nothing (DEC-0033).
    static func visible(_ changes: [SyncChange], in snapshot: SyncSnapshot) -> [SyncChange] {
        let folders = Set(snapshot.folders.filter { !$0.isRemoteOnly }.map(\.syncthingFolderID))
        return changes.filter { folders.contains($0.syncthingFolderID) }
    }
}

/// Changes next to each other that say the same thing, shown as one row.
struct SyncChangeGroup: Hashable, Identifiable, Sendable {
    static let minimumCount = 4

    var changes: [SyncChange]
    var id: String { changes[0].id }

    static func groups(_ changes: [SyncChange]) -> [SyncChangeGroup] {
        var runs: [[SyncChange]] = []
        for change in changes {
            if let last = runs.last?.last, last.syncthingFolderID == change.syncthingFolderID,
               last.kind == change.kind, last.deviceName == change.deviceName {
                runs[runs.count - 1].append(change)
            } else {
                runs.append([change])
            }
        }
        return runs.flatMap { run in
            run.count >= minimumCount ? [SyncChangeGroup(changes: run)] : run.map { SyncChangeGroup(changes: [$0]) }
        }
    }
}

/// The newest changes, kept on this Mac only. The file holds file names, so only
/// the owner can read it, and it is never part of diagnostics.
struct SyncChangeLog: Sendable {
    static let capacity = 500
    static let saveDelay: Duration = .seconds(10)

    private let fileURL: URL
    private(set) var changes: [SyncChange]

    init(fileURL: URL) {
        self.fileURL = fileURL
        changes = (try? JSONDecoder().decode([SyncChange].self, from: Data(contentsOf: fileURL))) ?? []
    }

    /// The engine sends its last events again after the app reconnects. True when something was new.
    mutating func add(_ new: [SyncChange]) -> Bool {
        var known = Set(changes)
        let unseen = new.filter { known.insert($0).inserted }
        guard !unseen.isEmpty else { return false }
        changes = Array((changes + unseen).sorted { $0.at > $1.at }.prefix(Self.capacity))
        return true
    }

    func save() {
        guard let data = try? JSONEncoder().encode(changes) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
