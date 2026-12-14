import Foundation

/// One agent's request to keep a folder still while it works (DEC-0040).
struct AgentHold: Codable, Hashable, Sendable {
    /// A hold nobody renews stops counting after this long, so an agent that
    /// crashed cannot keep a folder from syncing.
    static let lifetime: TimeInterval = 1800
    /// Hooks renew at most this often.
    static let renewInterval: TimeInterval = 60
    /// After a hold expires, how long the files must be unchanged.
    static let quietPeriod: TimeInterval = 120

    var folder: UUID
    /// The caller's key for this hold; renew and release name it.
    var session: String
    /// Shown in the Folders list.
    var agent: String
    var startedAt: Date
    var renewedAt: Date

    /// A clock set far back counts as expired rather than holding for days.
    func isExpired(at now: Date) -> Bool { abs(now.timeIntervalSince(renewedAt)) >= Self.lifetime }

    static func isValidSession(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        }
    }

    static func displayName(_ value: String) -> String {
        let cleaned = String(String.UnicodeScalarView(value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        })).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Agent" : String(cleaned.prefix(40))
    }
}

struct AgentHoldDocument: Codable, Sendable {
    static let currentVersion = 1
    struct Override: Codable, Hashable, Sendable {
        var folder: UUID
        var session: String
        var at: Date
    }

    var version = Self.currentVersion
    var holds: [AgentHold] = []
    /// Folders whose last hold ended but whose engine pause is not confirmed
    /// lifted yet. Kept on disk so a crash between the two cannot strand them.
    var resuming: [UUID] = []
    /// Sessions the owner overrode with Sync Now. They may not hold that folder
    /// again until the owner gives the agent new work.
    var overrides: [Override] = []

    func isHeld(_ folder: UUID) -> Bool { holds.contains { $0.folder == folder } }
}

enum AgentHoldError: Error { case unsupportedVersion, tooManyHolds, invalidSession }

/// The device-local list of holds, shared by the app, the helper and the agent
/// CLI. It is separate from `configuration.json` because holds are renewed often
/// and must never risk the sync configuration. A folder with any hold listed
/// here is paused in the engine; `isPaused`, the owner's own pause, is never touched.
struct AgentHoldStore: Sendable {
    static let maximumHolds = 64
    let fileURL: URL
    private let lockURL: URL

    init(directory: URL) {
        fileURL = directory.appendingPathComponent("agent-holds.json")
        lockURL = fileURL.appendingPathExtension("lock")
    }

    func load() throws -> AgentHoldDocument {
        // Atomic replacement makes an unlocked read see one whole document.
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return AgentHoldDocument() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(AgentHoldDocument.self, from: Data(contentsOf: fileURL))
        guard document.version <= AgentHoldDocument.currentVersion else { throw AgentHoldError.unsupportedVersion }
        return document
    }

    func isHeld(_ folder: UUID) -> Bool { (try? load())?.isHeld(folder) ?? false }

    /// Starts or renews a hold. An `explicit` request follows new work from the
    /// owner and clears an earlier override; otherwise an overridden session gets
    /// false and nothing changes.
    @discardableResult
    func acquire(folder: UUID, session: String, agent: String, explicit: Bool = true, now: Date = Date()) throws -> Bool {
        guard AgentHold.isValidSession(session) else { throw AgentHoldError.invalidSession }
        return try update { document in
            if explicit {
                document.overrides.removeAll { $0.folder == folder && $0.session == session }
            } else if document.overrides.contains(where: { $0.folder == folder && $0.session == session }) {
                return false
            }
            if let index = document.holds.firstIndex(where: { $0.folder == folder && $0.session == session }) {
                document.holds[index].renewedAt = now
            } else {
                guard document.holds.count < Self.maximumHolds else { throw AgentHoldError.tooManyHolds }
                document.holds.append(AgentHold(
                    folder: folder, session: session, agent: AgentHold.displayName(agent), startedAt: now, renewedAt: now
                ))
            }
            document.resuming.removeAll { $0 == folder }
            return true
        }
    }

    /// Renews every hold of a session and returns how many there were.
    func renew(session: String, now: Date = Date()) throws -> Int {
        try update { document in
            var count = 0
            for index in document.holds.indices where document.holds[index].session == session {
                document.holds[index].renewedAt = now
                count += 1
            }
            return count
        }
    }

    /// Ends a session's holds and returns the folders no hold covers any more.
    func release(session: String) throws -> [UUID] {
        try update { document in
            let folders = Set(document.holds.filter { $0.session == session }.map(\.folder))
            document.holds.removeAll { $0.session == session }
            return Self.markFree(folders, in: &document)
        }
    }

    /// The owner chose to sync now: every hold on the folder ends.
    func overrideHolds(on folder: UUID, now: Date = Date()) throws {
        // An unreadable list holds nothing, so it must not block the owner.
        guard isHeld(folder) else { return }
        try update { document in
            let sessions = document.holds.filter { $0.folder == folder }.map(\.session)
            document.holds.removeAll { $0.folder == folder }
            document.overrides.append(contentsOf: sessions.map { .init(folder: folder, session: $0, at: now) })
            document.overrides = Array(document.overrides.suffix(Self.maximumHolds))
            _ = Self.markFree([folder], in: &document)
        }
    }

    /// Drops a folder's holds that are still expired once the lock is held, so a
    /// renewal racing this keeps its hold.
    func dropExpired(on folder: UUID, now: Date = Date()) throws {
        try update { document in
            document.holds.removeAll { $0.folder == folder && $0.isExpired(at: now) }
            _ = Self.markFree([folder], in: &document)
        }
    }

    /// Forgets a folder that is no longer managed.
    func forget(_ folder: UUID) throws {
        try update { document in
            document.holds.removeAll { $0.folder == folder }
            document.resuming.removeAll { $0 == folder }
            document.overrides.removeAll { $0.folder == folder }
        }
    }

    func finishedResuming(_ folder: UUID) throws {
        guard try load().resuming.contains(folder) else { return }
        try update { $0.resuming.removeAll { $0 == folder } }
    }

    private static func markFree(_ folders: Set<UUID>, in document: inout AgentHoldDocument) -> [UUID] {
        let free = folders.filter { !document.isHeld($0) }
        document.resuming = Array(Set(document.resuming).union(free)).sorted { $0.uuidString < $1.uuidString }
        return free.sorted { $0.uuidString < $1.uuidString }
    }

    @discardableResult
    private func update<Result>(_ body: (inout AgentHoldDocument) throws -> Result) throws -> Result {
        try ConfigurationFileLock.withLock(at: lockURL) {
            var document = try load()
            let result = try body(&document)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(document).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return result
        }
    }
}

/// What the enforcer reads from `configuration.json`. Decode-only: it never
/// writes the configuration.
struct AgentHoldFolderFacts: Decodable, Sendable {
    var id: UUID
    var syncthingFolderID: String
    var localURL: URL?
    var isPaused: Bool?
}

/// Run by the helper on each supervision pass. Keeps held folders paused in the
/// engine, retires holds nobody renewed, and lifts the pause once none are left.
actor AgentHoldEnforcer {
    private let store: AgentHoldStore
    private let rest: any ShareEnrollmentREST
    private let folders: @Sendable () -> [AgentHoldFolderFacts]?
    /// When an expired but recently changed folder is worth walking again.
    private var nextQuietCheck: [UUID: Date] = [:]

    init(store: AgentHoldStore, rest: any ShareEnrollmentREST, folders: @escaping @Sendable () -> [AgentHoldFolderFacts]?) {
        self.store = store
        self.rest = rest
        self.folders = folders
    }

    func reconcile(now: Date = Date()) async throws {
        var document = try store.load()
        guard !document.holds.isEmpty || !document.resuming.isEmpty, let facts = folders() else { return }
        let byID = Dictionary(facts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for folder in Set(document.holds.map(\.folder)) {
            guard let fact = byID[folder] else { try store.forget(folder); continue }
            let holds = document.holds.filter { $0.folder == folder }
            guard holds.contains(where: { $0.isExpired(at: now) }) else { nextQuietCheck[folder] = nil; continue }
            if holds.allSatisfy({ $0.isExpired(at: now) }) {
                if let next = nextQuietCheck[folder], now < next { continue }
                if let root = fact.localURL,
                   let change = ProjectFolderRules.recentChange(in: root, period: AgentHold.quietPeriod, now: now) {
                    nextQuietCheck[folder] = change.addingTimeInterval(AgentHold.quietPeriod)
                    continue
                }
            }
            nextQuietCheck[folder] = nil
            try store.dropExpired(on: folder, now: now)
        }

        document = try store.load()
        let raw = try JSONSerialization.jsonObject(
            with: try await rest.get("rest/config/folders", query: [])
        ) as? [[String: Any]] ?? []
        func enginePaused(_ fact: AgentHoldFolderFacts) -> Bool? {
            raw.first { $0["id"] as? String == fact.syncthingFolderID }.map { $0["paused"] as? Bool ?? false }
        }
        for folder in Set(document.holds.map(\.folder)) {
            guard let fact = byID[folder], enginePaused(fact) == false else { continue }
            try await setPaused(true, fact)
        }
        for folder in document.resuming {
            if let fact = byID[folder], fact.isPaused != true, enginePaused(fact) == true {
                try await setPaused(false, fact)
                // An agent may have started between the read and the write.
                if store.isHeld(folder) { try await setPaused(true, fact); continue }
            }
            try store.finishedResuming(folder)
        }
    }

    private func setPaused(_ paused: Bool, _ fact: AgentHoldFolderFacts) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["paused": paused])
        try await rest.send("rest/config/folders/\(fact.syncthingFolderID.shareEnrollmentPathEncoded)",
                            query: [], method: "PATCH", body: body)
    }
}
