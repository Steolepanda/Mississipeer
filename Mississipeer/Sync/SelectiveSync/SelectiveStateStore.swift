import Foundation
import SQLite3

struct SelectiveFileIdentity: Codable, Hashable, Sendable {
    let folderID: String
    let libraryID: UUID
    let relativePath: String

    init(folderID: String, libraryID: UUID, relativePath: String) throws {
        guard Self.isValidFolderID(folderID), Self.isSupportedRelativePath(relativePath) else {
            throw SelectiveStateStoreError.invalidIdentity
        }
        self.folderID = folderID
        self.libraryID = libraryID
        self.relativePath = relativePath
    }

    private enum CodingKeys: String, CodingKey { case folderID, libraryID, relativePath }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let folderID = try values.decode(String.self, forKey: .folderID)
        let libraryID = try values.decode(UUID.self, forKey: .libraryID)
        let relativePath = try values.decode(String.self, forKey: .relativePath)
        do { try self.init(folderID: folderID, libraryID: libraryID, relativePath: relativePath) }
        catch {
            throw DecodingError.dataCorruptedError(forKey: .relativePath, in: values,
                                                   debugDescription: "Stored selective file identity is invalid")
        }
    }

    static func isValidFolderID(_ value: String) -> Bool {
        !value.isEmpty && !value.utf8.contains(0) && !value.contains("..") && !value.contains("/") && !value.contains("\\")
    }

    /// Syncthing ignore files are line-oriented. Paths containing a line break
    /// are not representable as a single safe selection pattern and fail closed.
    static func isSupportedRelativePath(_ value: String) -> Bool {
        guard !value.isEmpty, !value.utf8.contains(0), !value.contains("\\"), !value.contains("\n"), !value.contains("\r") else { return false }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

enum SelectiveLocalIntent: String, Codable, Sendable {
    case remoteOnly
    case available
    case keepOffline
}

enum SelectiveAcquisitionOrigin: String, Codable, Hashable, Sendable {
    case peerDownload
    case sourceOriginal
    case unknown
}

struct SelectiveAcquiredFingerprint: Codable, Hashable, Sendable {
    let size: Int64
    let modifiedNanoseconds: Int64
    let device: UInt64
    let inode: UInt64
    let sha256: String
    let origin: SelectiveAcquisitionOrigin

    var isRemovablePeerCache: Bool {
        origin == .peerDownload && size >= 0 && device != 0 && inode != 0
            && sha256.count == 64 && sha256.allSatisfy(\.isHexDigit)
    }
}

struct SelectiveFileSelection: Codable, Hashable, Sendable {
    let identity: SelectiveFileIdentity
    var intent: SelectiveLocalIntent
    var acquiredFingerprint: SelectiveAcquiredFingerprint?
    var generation: Int64
    var updatedAt: Date
}

enum SelectiveOperationStage: String, Codable, CaseIterable, Sendable {
    case prepared
    case exclusionApplied
    case scanCompleted
    case paused
    case quarantining
    case quarantined
    case metadataDropped
    case complete
    case pauseReleased
    case restoreRequired
    case blocked

    var isTerminal: Bool { self == .pauseReleased || self == .blocked }
}

struct SelectiveCacheOperation: Codable, Hashable, Sendable {
    let id: UUID
    let identity: SelectiveFileIdentity
    let generation: Int64
    let fingerprint: SelectiveAcquiredFingerprint
    var stage: SelectiveOperationStage
    var quarantineName: String?
    var createdAt: Date
    var updatedAt: Date
}

enum SelectiveStateStoreError: Error, Equatable {
    case invalidIdentity
    case unsupportedSchema(Int32)
    case sqlite(String)
    case corruptRecord
    case duplicateOperation
    case missingOperation
    case staleGeneration
    case invalidStageTransition(SelectiveOperationStage, SelectiveOperationStage)
}

actor SelectiveStateStore {
    static let schemaVersion: Int32 = 1
    static let busyTimeoutMilliseconds: Int32 = 5_000

    private let fileURL: URL
    private var database: OpaquePointer?
    private var isOpen = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    func saveSelection(_ selection: SelectiveFileSelection) throws {
        try prepare()
        let payload = try encoder.encode(selection)
        try execute(
            """
            INSERT INTO selective_files(folder_id, library_id, relative_path, generation, updated_at, payload)
            VALUES(?, ?, ?, ?, ?, ?)
            ON CONFLICT(folder_id, library_id, relative_path) DO UPDATE SET
              generation=excluded.generation, updated_at=excluded.updated_at, payload=excluded.payload
            """,
            values: [
                .text(selection.identity.folderID), .text(selection.identity.libraryID.uuidString),
                .text(selection.identity.relativePath), .integer(selection.generation),
                .real(selection.updatedAt.timeIntervalSince1970), .blob(payload)
            ]
        )
    }

    func selection(for identity: SelectiveFileIdentity) throws -> SelectiveFileSelection? {
        try prepare()
        let rows = try blobs(
            "SELECT payload FROM selective_files WHERE folder_id=? AND library_id=? AND relative_path=?",
            values: [.text(identity.folderID), .text(identity.libraryID.uuidString), .text(identity.relativePath)]
        )
        guard let payload = rows.first else { return nil }
        return try decode(SelectiveFileSelection.self, from: payload)
    }

    func allSelections() throws -> [SelectiveFileSelection] {
        try prepare()
        return try blobs("SELECT payload FROM selective_files ORDER BY folder_id, library_id, relative_path")
            .map { try decode(SelectiveFileSelection.self, from: $0) }
    }

    func begin(_ operation: SelectiveCacheOperation) throws {
        try prepare()
        guard operation.stage == .prepared else {
            throw SelectiveStateStoreError.invalidStageTransition(.prepared, operation.stage)
        }
        let current = try selection(for: operation.identity)
        guard current?.generation == operation.generation,
              current?.acquiredFingerprint == operation.fingerprint,
              current?.intent == .remoteOnly else {
            throw SelectiveStateStoreError.staleGeneration
        }
        let existingOperation = try self.operation(id: operation.id)
        guard existingOperation == nil else { throw SelectiveStateStoreError.duplicateOperation }
        try transaction {
            let payload = try encoder.encode(operation)
            try execute(
                "INSERT INTO selective_operations(operation_id, folder_id, library_id, relative_path, generation, stage, created_at, updated_at, payload) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                values: [
                    .text(operation.id.uuidString), .text(operation.identity.folderID),
                    .text(operation.identity.libraryID.uuidString), .text(operation.identity.relativePath),
                    .integer(operation.generation), .text(operation.stage.rawValue),
                    .real(operation.createdAt.timeIntervalSince1970), .real(operation.updatedAt.timeIntervalSince1970), .blob(payload)
                ]
            )
        }
    }

    func operation(id: UUID) throws -> SelectiveCacheOperation? {
        try prepare()
        let rows = try blobs("SELECT payload FROM selective_operations WHERE operation_id=?", values: [.text(id.uuidString)])
        guard let payload = rows.first else { return nil }
        return try decode(SelectiveCacheOperation.self, from: payload)
    }

    func latestOperation() throws -> SelectiveCacheOperation? {
        try prepare()
        let rows = try blobs("SELECT payload FROM selective_operations ORDER BY updated_at DESC LIMIT 1")
        guard let payload = rows.first else { return nil }
        return try decode(SelectiveCacheOperation.self, from: payload)
    }

    func pendingOperations() throws -> [SelectiveCacheOperation] {
        try prepare()
        return try blobs(
            "SELECT payload FROM selective_operations WHERE stage NOT IN ('pauseReleased','blocked') ORDER BY created_at"
        ).map { try decode(SelectiveCacheOperation.self, from: $0) }
    }

    func advanceOperation(id: UUID, from expected: SelectiveOperationStage, to next: SelectiveOperationStage,
                          quarantineName: String? = nil) throws -> SelectiveCacheOperation {
        try prepare()
        guard Self.allowedTransition(from: expected, to: next) else {
            throw SelectiveStateStoreError.invalidStageTransition(expected, next)
        }
        guard var current = try operation(id: id) else { throw SelectiveStateStoreError.missingOperation }
        guard current.stage == expected else {
            throw SelectiveStateStoreError.invalidStageTransition(current.stage, next)
        }
        current.stage = next
        if let quarantineName { current.quarantineName = quarantineName }
        current.updatedAt = Date()
        let payload = try encoder.encode(current)
        try transaction {
            try execute(
                "UPDATE selective_operations SET stage=?, payload=?, updated_at=? WHERE operation_id=? AND stage=?",
                values: [.text(next.rawValue), .blob(payload), .real(current.updatedAt.timeIntervalSince1970),
                         .text(id.uuidString), .text(expected.rawValue)]
            )
            guard sqlite3_changes(database) == 1 else { throw SelectiveStateStoreError.missingOperation }
            if next == .complete {
                // The intent is stored only in the payload; schema v1 has no intent column.
                try execute(
                    "UPDATE selective_files SET updated_at=?, payload=? WHERE folder_id=? AND library_id=? AND relative_path=? AND generation=?",
                    values: [
                        .real(current.updatedAt.timeIntervalSince1970),
                        .blob(try encoder.encode(SelectiveFileSelection(
                            identity: current.identity, intent: .remoteOnly,
                            acquiredFingerprint: current.fingerprint, generation: current.generation,
                            updatedAt: current.updatedAt
                        ))), .text(current.identity.folderID), .text(current.identity.libraryID.uuidString),
                        .text(current.identity.relativePath), .integer(current.generation)
                    ]
                )
            }
        }
        return current
    }

    static func allowedTransition(from: SelectiveOperationStage, to: SelectiveOperationStage) -> Bool {
        switch (from, to) {
        case (.prepared, .exclusionApplied),
             (.exclusionApplied, .scanCompleted),
             (.scanCompleted, .paused),
             (.paused, .quarantining),
             (.quarantining, .quarantined),
             (.quarantined, .metadataDropped),
             (.metadataDropped, .complete),
             (.complete, .pauseReleased),
             (.quarantining, .restoreRequired),
             (.quarantined, .restoreRequired),
             (.restoreRequired, .blocked),
             (.prepared, .blocked), (.exclusionApplied, .blocked),
             (.scanCompleted, .blocked), (.paused, .blocked), (.quarantining, .blocked),
             (.metadataDropped, .blocked): true
        default: false
        }
    }

    private func prepare() throws {
        guard !isOpen else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var opened: OpaquePointer?
        let result = sqlite3_open_v2(fileURL.path, &opened, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw SelectiveStateStoreError.sqlite("database open failed")
        }
        database = opened
        guard sqlite3_busy_timeout(opened, Self.busyTimeoutMilliseconds) == SQLITE_OK else {
            let error = sqliteError()
            sqlite3_close(opened)
            database = nil
            throw error
        }
        try execute("PRAGMA foreign_keys=ON")
        let version = try scalarInt("PRAGMA user_version")
        guard version <= Self.schemaVersion else {
            sqlite3_close(opened)
            database = nil
            throw SelectiveStateStoreError.unsupportedSchema(Int32(version))
        }
        try executeDiscardingRows("PRAGMA journal_mode=WAL")
        if version == 0 {
            try transaction {
                try execute("""
                    CREATE TABLE selective_files(
                      folder_id TEXT NOT NULL,
                      library_id TEXT NOT NULL,
                      relative_path TEXT NOT NULL,
                      generation INTEGER NOT NULL,
                      updated_at REAL NOT NULL DEFAULT 0,
                      payload BLOB NOT NULL,
                      PRIMARY KEY(folder_id, library_id, relative_path)
                    )
                    """)
                try execute("""
                    CREATE TABLE selective_operations(
                      operation_id TEXT PRIMARY KEY,
                      folder_id TEXT NOT NULL,
                      library_id TEXT NOT NULL,
                      relative_path TEXT NOT NULL,
                      generation INTEGER NOT NULL,
                      stage TEXT NOT NULL,
                      created_at REAL NOT NULL DEFAULT 0,
                      updated_at REAL NOT NULL DEFAULT 0,
                      payload BLOB NOT NULL
                    )
                    """)
                try execute("CREATE INDEX selective_operations_pending ON selective_operations(stage, created_at)")
                try execute("PRAGMA user_version=1")
            }
        }
        isOpen = true
    }

    private enum SQLiteValue {
        case text(String)
        case integer(Int64)
        case real(Double)
        case blob(Data)
    }

    private func execute(_ sql: String, values: [SQLiteValue] = []) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw sqliteError() }
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw sqliteError() }
    }

    /// `PRAGMA journal_mode=…` reports the resulting mode as a row, so it can
    /// never satisfy `execute`'s single-step `SQLITE_DONE` requirement.
    private func executeDiscardingRows(_ sql: String) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw sqliteError() }
        defer { sqlite3_finalize(statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: continue
            case SQLITE_DONE: return
            default: throw sqliteError()
            }
        }
    }

    private func blobs(_ sql: String, values: [SQLiteValue] = []) throws -> [Data] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw sqliteError() }
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var rows: [Data] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let pointer = sqlite3_column_blob(statement, 0) else { throw SelectiveStateStoreError.corruptRecord }
                rows.append(Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0))))
            case SQLITE_DONE: return rows
            default: throw sqliteError()
            }
        }
    }

    private func scalarInt(_ sql: String) throws -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw sqliteError() }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw sqliteError() }
        return Int(sqlite3_column_int(statement, 0))
    }

    private func bind(_ values: [SQLiteValue], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let string): result = sqlite3_bind_text(statement, index, string, -1, selectiveSQLiteTransient)
            case .integer(let integer): result = sqlite3_bind_int64(statement, index, integer)
            case .real(let real): result = sqlite3_bind_double(statement, index, real)
            case .blob(let data):
                result = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), selectiveSQLiteTransient)
                }
            }
            guard result == SQLITE_OK else { throw sqliteError() }
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try decoder.decode(type, from: data) }
        catch { throw SelectiveStateStoreError.corruptRecord }
    }

    private func sqliteError() -> SelectiveStateStoreError {
        let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite unavailable"
        return .sqlite(message)
    }
}

private let selectiveSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
