#if os(macOS)
import Foundation
import PeerSyncKit

protocol AgentSyncthingAPI: Sendable {
    func systemStatus() async throws -> SyncthingSystemStatusDTO
    func folders() async throws -> [SyncthingFolderConfigurationDTO]
    func connections() async throws -> SyncthingConnectionsDTO
    func folderStatus(id: String) async throws -> SyncthingFolderStatusDTO
    func folderErrors(id: String) async throws -> [SyncthingFolderErrorDTO]
    func need(folderID: String, page: Int, perPage: Int) async throws -> SyncthingNeedDTO
    func fileInfo(folderID: String, relativePath: String) async throws -> SyncthingFileDTO
    func completion(folderID: String, deviceID: String) async throws -> SyncthingCompletionDTO
    func scan(folderID: String, relativePaths: [String]) async throws
    func setFolderPaused(id: String, paused: Bool) async throws
}
extension SyncthingRESTClient: AgentSyncthingAPI {}

struct AgentSyncReport: Encodable, Sendable {
    var schemaVersion = 1
    var service: String
    var folders: [Folder]

    struct Folder: Encodable, Sendable {
        var id: UUID
        var mode: SyncFolderMode
        var pauseRequested: Bool
        var paused: Bool?
        var agentHolds = 0
        var state: String
        var pendingFiles: Int?
        var pendingBytes: Int64?
        var errorCount: Int?
        var error: String?
        var pending: [Transfer] = []
        var pendingPage: Int
        var morePending: Bool = false
        var peers: [Peer] = []
        var files: [File] = []
    }
    struct Transfer: Encodable, Sendable {
        var file: String
        var phase: String
        var bytes: Int64?
    }
    struct Peer: Encodable, Sendable {
        var id: String
        var connected: Bool
        var state: String
        var completion: Double?
        var pendingItems: Int?
        var pendingBytes: Int64?
        var pendingDeletes: Int?
    }
    struct File: Encodable, Sendable {
        var id: String
        var indexedRevision: String?
        var localIndexMatches: Bool
        var acknowledgedPeers: [String]
        var error: String?
    }
}

struct AgentSyncWaitReport: Encodable, Sendable {
    var schemaVersion = 1
    var revision: String
    var state: String
    var localReady: Bool
    var requiredPeers: [String]
    var acknowledgedPeers: [String]
}

struct AgentSyncPauseReport: Encodable, Sendable {
    var schemaVersion = 1
    var folder: UUID
    var pauseRequested: Bool
    var applied: Bool
}

struct AgentSyncHoldReport: Encodable, Sendable {
    var schemaVersion = 1
    var hold: String
    var folder: UUID
    var applied: Bool
    var expiresAt: String
    var error: AgentSyncFailure?
}

struct AgentSyncRenewReport: Encodable, Sendable {
    var schemaVersion = 1
    var hold: String
    var folders: Int
}

struct AgentSyncReleaseReport: Encodable, Sendable {
    var schemaVersion = 1
    var hold: String
    /// Folders that no agent holds any more.
    var folders: [UUID]
    /// False when the engine could not be told yet. The release itself is saved,
    /// and Mississipeer's helper finishes it.
    var applied: Bool
}

/// The CLI shares the app's locked configuration store and typed REST actor.
/// It never launches an engine, enrolls a device, or changes sharing policy.
actor AgentSyncService {
    static let pollInterval: TimeInterval = 5 // existing helper supervision interval
    static let defaultWaitTimeout: TimeInterval = 300 // DEC-0024, caller-overridable
    private let configurationStore: SyncConfigurationStore
    private let api: any AgentSyncthingAPI
    private let revisions: AgentSyncRevisionStore

    init(configurationStore: SyncConfigurationStore, api: any AgentSyncthingAPI,
         revisions: AgentSyncRevisionStore) {
        self.configurationStore = configurationStore
        self.api = api
        self.revisions = revisions
    }

    func resolveFolder(path: String) async throws -> UUID {
        let url = SyncPathValidator.canonical(URL(fileURLWithPath: path))
        let configuration = try await configurationStore.load()
        let matches = configuration.folders.filter { record in
            guard !record.isControlFolder, let root = record.localURL else { return false }
            let canonical = SyncPathValidator.canonical(root)
            let prefix = canonical.path.hasSuffix("/") ? canonical.path : canonical.path + "/"
            return url == canonical || url.path.hasPrefix(prefix)
        }
        guard matches.count == 1 else { throw AgentSyncFailure.unknownFolder }
        return matches[0].id
    }

    private struct Context {
        var record: ManagedSyncFolderRecord
        var daemon: SyncthingFolderConfigurationDTO
        var localDevice: String
        var peers: [String: String] // opaque public key -> private daemon ID
        var binding: String
    }

    private func context(_ id: UUID) async throws -> Context {
        let configuration = try await configurationStore.load()
        guard let record = configuration.folders.first(where: { $0.id == id && !$0.isControlFolder }),
              let root = record.localURL else { throw AgentSyncFailure.unknownFolder }
        async let folders = api.folders()
        async let system = api.systemStatus()
        let (all, status) = try await (folders, system)
        guard SyncthingDeviceIDValidator.isValid(status.myID),
              let daemon = all.first(where: { $0.id == record.syncthingFolderID }),
              SyncPathValidator.canonical(URL(fileURLWithPath: daemon.path)) == SyncPathValidator.canonical(root),
              daemon.type == record.mode.syncthingValue else { throw AgentSyncFailure.configurationChanged }
        let members = Set(daemon.devices.map(\.deviceID)).subtracting([status.myID])
        let intended = Set(record.sharedWithSyncthingDeviceIDs).subtracting([status.myID])
        guard members == intended, members.allSatisfy(SyncthingDeviceIDValidator.isValid) else {
            throw AgentSyncFailure.configurationChanged
        }
        return Context(record: record, daemon: daemon, localDevice: status.myID,
                       peers: Dictionary(uniqueKeysWithValues: members.map { (AgentSyncKey.of($0), $0) }),
                       binding: AgentSyncKey.of(record.syncthingFolderID + "\n" + SyncPathValidator.canonical(root).path))
    }

    func status(folder: UUID?, paths: [String], page: Int) async throws -> AgentSyncReport {
        guard page > 0, paths.count <= 256, paths.allSatisfy(SyncthingRelativePathSafety.isValid),
              paths.isEmpty || folder != nil else { throw AgentSyncFailure.usage }
        let configuration = try await configurationStore.load()
        let records = configuration.folders.filter { !$0.isControlFolder && $0.localURL != nil && (folder == nil || $0.id == folder) }
        if folder != nil && records.isEmpty { throw AgentSyncFailure.unknownFolder }
        var report = AgentSyncReport(service: "running", folders: [])
        for record in records {
            var item = AgentSyncReport.Folder(id: record.id, mode: record.mode,
                pauseRequested: record.isPaused, state: "unavailable", pendingPage: page)
            do {
                let ctx = try await context(record.id)
                item.paused = ctx.daemon.paused
                item.agentHolds = ((try? configurationStore.holds.load())?.holds ?? []).filter { $0.folder == record.id }.count
                if ctx.daemon.paused {
                    item.state = "paused"
                } else {
                    let status = try await api.folderStatus(id: record.syncthingFolderID)
                    item.state = Self.safeState(status.state)
                    item.pendingFiles = status.needFiles
                    item.pendingBytes = status.needBytes
                    item.errorCount = status.errors
                    let errors = try await api.folderErrors(id: record.syncthingFolderID)
                    item.errorCount = max(status.errors ?? 0, errors.count)
                    if item.errorCount ?? 0 > 0 { item.error = "folderError" }
                    let need = try await api.need(folderID: record.syncthingFolderID, page: page, perPage: 100)
                    let entries = need.progress.map { AgentSyncReport.Transfer(file: AgentSyncKey.of($0.name), phase: "downloading", bytes: $0.size) }
                        + need.queued.map { AgentSyncReport.Transfer(file: AgentSyncKey.of($0.name), phase: "queued", bytes: $0.size) }
                        + need.rest.map { AgentSyncReport.Transfer(file: AgentSyncKey.of($0.name), phase: "pending", bytes: $0.size) }
                    item.pending = Array(entries.prefix(100))
                    item.morePending = entries.count >= 100
                }
                let connections = try await api.connections()
                for key in ctx.peers.keys.sorted() {
                    let device = ctx.peers[key]!
                    let connected = connections.connections[device]?.connected == true
                    let completion = try? await api.completion(folderID: ctx.daemon.id, deviceID: device)
                    item.peers.append(AgentSyncReport.Peer(id: key, connected: connected,
                        state: connected ? Self.safePeerState(completion?.remoteState) : "offline",
                        completion: completion?.completion, pendingItems: completion?.needItems,
                        pendingBytes: completion?.needBytes, pendingDeletes: completion?.needDeletes))
                }
                for path in paths {
                    do {
                        let info = try await api.fileInfo(folderID: ctx.daemon.id, relativePath: path)
                        let target = try Self.indexedFile(info.global, path: path)
                        let key = AgentSyncKey.digest(try JSONEncoder.agentJSON.encode(target))
                        let eligible = Set(item.peers.filter { $0.connected && $0.state == "valid" }.map(\.id))
                        item.files.append(AgentSyncReport.File(id: AgentSyncKey.of(path), indexedRevision: key,
                            localIndexMatches: Self.matches(info.local, target),
                            acknowledgedPeers: Self.acknowledgements(info, peers: ctx.peers).intersection(eligible).sorted()))
                    } catch {
                        item.files.append(AgentSyncReport.File(id: AgentSyncKey.of(path), localIndexMatches: false,
                            acknowledgedPeers: [], error: "unavailable"))
                    }
                }
            } catch {
                item.error = (error as? AgentSyncFailure)?.rawValue ?? "unavailable"
                report.service = "unavailable"
            }
            report.folders.append(item)
        }
        // An empty configuration must not claim a running daemon.
        if records.isEmpty, (try? await api.systemStatus()) == nil { report.service = "unavailable" }
        return report
    }

    func capture(folder: UUID, paths: [String], peers: [String], checkpoint: Bool) async throws -> String {
        guard !paths.isEmpty, paths.count <= 256, Set(paths).count == paths.count,
              paths.allSatisfy(SyncthingRelativePathSafety.isValid) else { throw AgentSyncFailure.usage }
        let ctx = try await context(folder)
        guard !ctx.daemon.paused, !ctx.record.isPaused else { throw AgentSyncFailure.configurationChanged }
        let chosen = peers.isEmpty ? ctx.peers.keys.sorted() : Array(Set(peers)).sorted()
        guard chosen.allSatisfy({ ctx.peers[$0] != nil }) else { throw AgentSyncFailure.membershipChanged }
        if checkpoint { try await api.scan(folderID: ctx.daemon.id, relativePaths: paths) }
        var files: [AgentSyncRevision.File] = []
        for path in paths.sorted() {
            let info = try await api.fileInfo(folderID: ctx.daemon.id, relativePath: path)
            let target = try Self.indexedFile(info.global, path: path)
            if checkpoint {
                guard Self.matches(info.local, target),
                      try AgentSyncFileBytes.matches(target, under: ctx.record.localURL!) else {
                    throw AgentSyncFailure.unindexedChange
                }
            }
            files.append(target)
        }
        let revision = AgentSyncRevision(folder: folder, binding: ctx.binding,
            origin: AgentSyncKey.of(ctx.localDevice), peers: chosen, files: files)
        try await revalidate(revision, original: ctx)
        let configuration = try await configurationStore.load()
        try await revisions.requireOutsideSyncedRoots(configuration.folders.compactMap(\.localURL))
        return try await revisions.save(revision)
    }

    func check(_ revision: AgentSyncRevision, localOnly: Bool) async throws -> AgentSyncWaitReport {
        try revision.validate()
        if !localOnly && revision.peers.isEmpty { throw AgentSyncFailure.noPeers }
        let ctx = try await context(revision.folder)
        try Self.validateContext(ctx, revision)
        if ctx.daemon.paused || ctx.record.isPaused {
            return AgentSyncWaitReport(revision: try revision.id, state: "paused", localReady: false,
                                       requiredPeers: localOnly ? [] : revision.peers, acknowledgedPeers: [])
        }
        let folderStatus = try await api.folderStatus(id: ctx.daemon.id)
        if (folderStatus.errors ?? 0) > 0 || Self.safeState(folderStatus.state) == "error" {
            throw AgentSyncFailure.folderError
        }
        var localReady = true
        var acknowledged = Set(revision.peers)
        for file in revision.files {
            let info = try await api.fileInfo(folderID: ctx.daemon.id, relativePath: file.path)
            guard Self.matches(info.global, file) else { throw AgentSyncFailure.superseded }
            if Self.matches(info.local, file) {
                guard try AgentSyncFileBytes.matches(file, under: ctx.record.localURL!) else {
                    throw AgentSyncFailure.unindexedChange
                }
            } else {
                localReady = false
            }
            acknowledged.formIntersection(Self.acknowledgements(info, peers: ctx.peers))
        }
        if !localOnly {
            let connections = try await api.connections()
            for key in revision.peers {
                let device = ctx.peers[key]!
                let completion = try await api.completion(folderID: ctx.daemon.id, deviceID: device)
                if connections.connections[device]?.connected != true || completion.remoteState != "valid" {
                    acknowledged.remove(key)
                }
            }
        }
        let done = localReady && (localOnly || acknowledged == Set(revision.peers))
        if done {
            try await revalidate(revision, original: ctx)
            for file in revision.files {
                guard try AgentSyncFileBytes.matches(file, under: ctx.record.localURL!) else {
                    throw AgentSyncFailure.unindexedChange
                }
            }
        }
        return AgentSyncWaitReport(revision: try revision.id, state: done ? "synced" : "waiting",
            localReady: localReady, requiredPeers: localOnly ? [] : revision.peers,
            acknowledgedPeers: acknowledged.sorted())
    }

    func wait(id: String, localOnly: Bool, timeout: TimeInterval) async throws -> AgentSyncWaitReport {
        guard timeout.isFinite && timeout > 0 else { throw AgentSyncFailure.usage }
        let revision = try await revisions.load(id)
        return try await Self.withDeadline(timeout: timeout) { [self] in
            while true {
                try Task.checkCancellation()
                do {
                    let result = try await self.check(revision, localOnly: localOnly)
                    if result.state == "synced" { return result }
                } catch let failure as AgentSyncFailure {
                    throw failure
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A daemon handover or restart cannot turn into a success.
                    // Retry its temporary transport failure within the deadline.
                }
                try await Task.sleep(for: .seconds(Self.pollInterval))
            }
        }
    }

    func setPaused(folder: UUID, paused: Bool, timeout: TimeInterval) async throws -> AgentSyncPauseReport {
        guard timeout.isFinite, timeout > 0, timeout <= 86400 else { throw AgentSyncFailure.usage }
        return try await Self.withDeadline(timeout: timeout) { [self] in
            // Validate the live binding before persisting any intent. A CLI never
            // invents folders or silently changes an unavailable engine's config.
            let ctx = try await self.context(folder)
            _ = try await self.configurationStore.update { latest in
                guard let index = latest.folders.firstIndex(where: { $0.id == folder && !$0.isControlFolder }),
                      latest.folders[index].localURL == ctx.record.localURL,
                      latest.folders[index].syncthingFolderID == ctx.record.syncthingFolderID else {
                    throw AgentSyncFailure.configurationChanged
                }
                latest.folders[index].isPaused = paused
            }
            // Lifting this pause must not end another agent's hold (DEC-0040).
            if !paused, self.configurationStore.holds.isHeld(folder) { throw AgentSyncFailure.folderHeld }
            try await self.api.setFolderPaused(id: ctx.daemon.id, paused: paused)
            while true {
                let current = try await self.context(folder)
                guard current.record.isPaused == paused else { throw AgentSyncFailure.configurationChanged }
                if current.daemon.paused == paused {
                    return AgentSyncPauseReport(folder: folder, pauseRequested: paused, applied: true)
                }
                try await Task.sleep(for: .seconds(Self.pollInterval))
            }
        }
    }

    // MARK: Holds (DEC-0040)

    /// Saves the hold first, so the helper applies it even if the engine cannot
    /// be reached now; `applied` says whether the folder is still already.
    /// Returns nil when the owner overrode this session and gave it no new work.
    func hold(folder: UUID, session: String, agent: String, explicit: Bool = true,
              timeout: TimeInterval) async throws -> AgentSyncHoldReport? {
        guard timeout.isFinite, timeout > 0, timeout <= 86400, AgentHold.isValidSession(session) else { throw AgentSyncFailure.usage }
        guard try await configurationStore.load().folders.contains(where: {
            $0.id == folder && !$0.isControlFolder && $0.localURL != nil
        }) else { throw AgentSyncFailure.unknownFolder }
        let now = Date()
        guard try configurationStore.holds.acquire(folder: folder, session: session, agent: agent, explicit: explicit, now: now) else { return nil }
        var report = AgentSyncHoldReport(hold: session, folder: folder, applied: false,
            expiresAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(AgentHold.lifetime)))
        do {
            try await Self.withDeadline(timeout: timeout) { [self] in
                let ctx = try await self.context(folder)
                if !ctx.daemon.paused { try await self.api.setFolderPaused(id: ctx.daemon.id, paused: true) }
                while try await !self.context(folder).daemon.paused {
                    try await Task.sleep(for: .seconds(Self.pollInterval))
                }
            }
            report.applied = true
        } catch {
            report.error = (error as? AgentSyncFailure) ?? .unavailable
        }
        return report
    }

    func renew(session: String) throws -> AgentSyncRenewReport {
        let count = try configurationStore.holds.renew(session: session)
        guard count > 0 else { throw AgentSyncFailure.holdNotFound }
        return AgentSyncRenewReport(hold: session, folders: count)
    }

    /// Ends a session's holds and resumes folders nothing else keeps paused.
    /// Releasing an unknown hold succeeds: the wanted state already holds.
    func release(session: String, timeout: TimeInterval) async throws -> AgentSyncReleaseReport {
        guard timeout.isFinite, timeout > 0, timeout <= 86400 else { throw AgentSyncFailure.usage }
        let holds = configurationStore.holds
        let free = try holds.release(session: session)
        var report = AgentSyncReleaseReport(hold: session, folders: free, applied: true)
        guard !free.isEmpty else { return report }
        do {
            try await Self.withDeadline(timeout: timeout) { [self] in
                for folder in free {
                    let configuration = try await self.configurationStore.load()
                    guard let record = configuration.folders.first(where: { $0.id == folder }) else {
                        try holds.forget(folder)
                        continue
                    }
                    if !record.isPaused, !holds.isHeld(folder) {
                        try await self.api.setFolderPaused(id: record.syncthingFolderID, paused: false)
                        // Another agent may have started during the request.
                        if holds.isHeld(folder) {
                            try await self.api.setFolderPaused(id: record.syncthingFolderID, paused: true)
                        }
                    }
                    try holds.finishedResuming(folder)
                }
            }
        } catch {
            report.applied = false
        }
        return report
    }

    /// One Claude Code hook event. A prompt from the owner starts a hold, each
    /// tool call keeps it alive, and the end of the turn or session releases it.
    /// Folders Mississipeer does not manage are ignored.
    func handleHook(_ input: AgentHookInput, projectDirectory: String?, now: Date = Date()) async throws {
        guard let event = AgentHookEvent(rawValue: input.hook_event_name),
              AgentHold.isValidSession(input.session_id) else { return }
        switch event {
        case .stop, .sessionEnd:
            _ = try await release(session: input.session_id, timeout: 20)
        case .userPromptSubmit, .preToolUse:
            let existing = try configurationStore.holds.load().holds.filter { $0.session == input.session_id }
            if event == .preToolUse, let oldest = existing.map(\.renewedAt).min() {
                // Every tool call comes through here, so almost all stop at a file read.
                if now.timeIntervalSince(oldest) >= AgentHold.renewInterval {
                    _ = try configurationStore.holds.renew(session: input.session_id, now: now)
                }
                return
            }
            let folder = try await resolveFolder(path: projectDirectory ?? input.cwd)
            _ = try await hold(folder: folder, session: input.session_id, agent: "Claude Code",
                               explicit: event == .userPromptSubmit, timeout: 20)
        }
    }

    func forget(id: String) async throws { try await revisions.forget(id) }

    static func withDeadline<T: Sendable>(timeout: TimeInterval,
        operation: @escaping @Sendable () async throws -> T) async throws -> T {
        guard timeout.isFinite, timeout > 0, timeout <= 86400 else { throw AgentSyncFailure.usage }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw AgentSyncFailure.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func revalidate(_ revision: AgentSyncRevision, original: Context) async throws {
        let current = try await context(revision.folder)
        try Self.validateContext(current, revision)
        guard current.peers.keys.sorted() == original.peers.keys.sorted(),
              !current.daemon.paused, !current.record.isPaused else {
            throw AgentSyncFailure.configurationChanged
        }
        for file in revision.files {
            let info = try await api.fileInfo(folderID: current.daemon.id, relativePath: file.path)
            guard Self.matches(info.global, file) else { throw AgentSyncFailure.superseded }
        }
    }

    private static func validateContext(_ ctx: Context, _ revision: AgentSyncRevision) throws {
        guard ctx.binding == revision.binding, AgentSyncKey.of(ctx.localDevice) == revision.origin else {
            throw AgentSyncFailure.configurationChanged
        }
        guard revision.peers.allSatisfy({ ctx.peers[$0] != nil }) else { throw AgentSyncFailure.membershipChanged }
    }

    private static func indexedFile(_ raw: SyncthingFileRecordDTO?, path: String) throws -> AgentSyncRevision.File {
        guard let raw, raw.name == path, raw.type == "FILE_INFO_TYPE_FILE",
              raw.invalid == false, raw.ignored == false, raw.mustRescan == false,
              let deleted = raw.deleted, let size = raw.size, let vector = raw.version, !vector.isEmpty,
              let count = raw.numBlocks, count >= 0,
              deleted || raw.blocksHash?.count == 32 else { throw AgentSyncFailure.unindexedChange }
        let file = AgentSyncRevision.File(path: path, version: vector.sorted(), deleted: deleted,
                                         size: size, blocksHash: raw.blocksHash, blockCount: count)
        guard deleted || file.blockSize != nil else { throw AgentSyncFailure.unindexedChange }
        return file
    }

    private static func matches(_ raw: SyncthingFileRecordDTO?, _ file: AgentSyncRevision.File) -> Bool {
        guard let value = try? indexedFile(raw, path: file.path) else { return false }
        return value == file
    }

    private static func acknowledgements(_ info: SyncthingFileDTO, peers: [String: String]) -> Set<String> {
        let ids = Set((info.availability ?? []).filter { $0.fromTemporary == false }.map(\.id))
        return Set(peers.filter { ids.contains($0.value) }.map(\.key))
    }

    private static func safeState(_ value: String?) -> String {
        let allowed = ["idle", "scanning", "scan-waiting", "syncing", "sync-waiting", "cleaning", "clean-waiting", "error"]
        return value.flatMap { allowed.contains($0) ? $0 : nil } ?? "unknown"
    }
    private static func safePeerState(_ value: String?) -> String {
        value.flatMap { ["valid", "paused", "notSharing", "unknown"].contains($0) ? $0 : nil } ?? "unknown"
    }
}
#endif
