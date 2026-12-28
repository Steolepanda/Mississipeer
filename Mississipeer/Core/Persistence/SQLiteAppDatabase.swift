import Foundation
import SQLite3

enum AppDatabaseError: LocalizedError {
    case open(String)
    case sqlite(String)
    case corruptRecord(String)

    var errorDescription: String? {
        switch self {
        case .open(let message): "Could not open the media database: \(message)"
        case .sqlite(let message): "The media database reported an error: \(message)"
        case .corruptRecord(let table): "A record in \(table) could not be decoded."
        }
    }
}

actor SQLiteAppDatabase: AppDatabase {
    private struct AuxiliarySnapshot: Codable {
        var playlists: [Playlist]
        var devices: [Device]
        var downloads: [DownloadItem]
    }

    private let fileURL: URL
    private let seedSnapshot: AppSnapshot?
    private let removesDemoContent: Bool
    private var connection: OpaquePointer?
    private var isReady = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(fileURL: URL, seedSnapshot: AppSnapshot? = nil, removesDemoContent: Bool = false) {
        self.fileURL = fileURL
        self.seedSnapshot = seedSnapshot
        self.removesDemoContent = removesDemoContent
    }

    static func applicationDatabase() -> SQLiteAppDatabase {
        // Never fall back to the temporary directory: the OS purges it, which
        // would silently discard resume positions and playlists. If creation
        // fails here, opening the database creates the directory or reports
        // the failure.
        let baseURL = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let fileURL = baseURL.appendingPathComponent("Mississipeer", isDirectory: true)
            .appendingPathComponent("Mississipeer.sqlite")
        #if os(macOS)
        migrateLegacySandboxDatabaseIfNeeded(to: fileURL)
        #endif
        return SQLiteAppDatabase(
            fileURL: fileURL,
            seedSnapshot: nil,
            removesDemoContent: true
        )
    }

    #if os(macOS)
    private static func migrateLegacySandboxDatabaseIfNeeded(to destination: URL) {
        let oldBase = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.steolepanda.mississipeer/Data/Library/Application Support/Mississipeer", isDirectory: true)
        let source = oldBase.appendingPathComponent("Mississipeer.sqlite")
        migrateDatabaseIfNeeded(from: source, to: destination)
    }

    static func migrateDatabaseIfNeeded(from source: URL, to destination: URL) {
        guard source.standardizedFileURL != destination.standardizedFileURL,
              !FileManager.default.fileExists(atPath: destination.path),
              FileManager.default.fileExists(atPath: source.path) else { return }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let sourceFile = URL(fileURLWithPath: source.path + suffix)
                let destinationFile = URL(fileURLWithPath: destination.path + suffix)
                if FileManager.default.fileExists(atPath: sourceFile.path) {
                    try FileManager.default.copyItem(at: sourceFile, to: destinationFile)
                }
            }
        } catch {
            // The old database remains untouched. SQLite will create a new database and
            // diagnostics will surface any subsequent open error rather than risking loss.
        }
    }
    #endif

    deinit {
        if let connection { sqlite3_close(connection) }
    }

    func loadSnapshot() async throws -> AppSnapshot {
        try prepareIfNeeded()
        let libraries = try readLibraries()
        var mediaItems = try readMediaItems(sql: "SELECT payload FROM media_items")
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let states: [PlaybackState] = try decodedRows(sql: "SELECT payload FROM playback_states")
        var playbackStates: [UUID: PlaybackState] = [:]
        for state in states {
            if let id = state.mediaItemID { playbackStates[id] = state }
        }

        for index in mediaItems.indices {
            if let state = playbackStates[mediaItems[index].id] {
                mediaItems[index].playbackPosition = state.position
            }
        }

        let auxiliary = try loadAuxiliary()
        return AppSnapshot(
            libraries: libraries,
            mediaItems: mediaItems,
            playbackStates: playbackStates,
            playlists: auxiliary.playlists,
            devices: auxiliary.devices,
            downloads: auxiliary.downloads
        )
    }

    func saveSnapshot(_ snapshot: AppSnapshot) async throws {
        try prepareIfNeeded()
        try transaction {
            try execute("DELETE FROM playback_states")
            try execute("DELETE FROM media_items")
            try execute("DELETE FROM libraries")
            for library in snapshot.libraries { try write(library) }
            for item in snapshot.mediaItems { try write(item) }
            for (id, state) in snapshot.playbackStates { try write(state, mediaItemID: id) }
            try writeAuxiliary(snapshot)
        }
    }

    func loadPlaylists() async throws -> [Playlist] {
        try prepareIfNeeded()
        return try loadAuxiliary().playlists
    }

    func upsertPlaylist(_ playlist: Playlist) async throws {
        try prepareIfNeeded()
        try transaction {
            var auxiliary = try loadAuxiliary()
            if let index = auxiliary.playlists.firstIndex(where: { $0.id == playlist.id }) {
                auxiliary.playlists[index] = playlist
            } else {
                auxiliary.playlists.append(playlist)
            }
            try writeAuxiliary(auxiliary)
        }
    }

    func deletePlaylist(id: UUID) async throws {
        try prepareIfNeeded()
        try transaction {
            var auxiliary = try loadAuxiliary()
            auxiliary.playlists.removeAll { $0.id == id }
            try writeAuxiliary(auxiliary)
        }
    }

    func upsertLibrary(_ library: Library) async throws {
        try prepareIfNeeded()
        try write(library)
    }

    func loadLibraries() async throws -> [Library] {
        try prepareIfNeeded()
        return try readLibraries()
    }

    func loadMediaItems(libraryID: UUID) async throws -> [MediaItem] {
        try prepareIfNeeded()
        return try readMediaItems(
            sql: "SELECT payload FROM media_items WHERE library_id = ?",
            bindings: [.text(libraryID.uuidString)]
        )
    }

    func loadPlayedItems() async throws -> [MediaItem] {
        try prepareIfNeeded()
        let states: [PlaybackState] = try decodedRows(sql: "SELECT payload FROM playback_states")
        let positions = Dictionary(
            states.compactMap { state in state.mediaItemID.map { ($0, state.position) } },
            uniquingKeysWith: { _, last in last }
        )
        return try readMediaItems(
            sql: "SELECT payload FROM media_items WHERE id IN (SELECT media_item_id FROM playback_states)"
        ).map { item in
            var item = item
            if let position = positions[item.id] { item.playbackPosition = position }
            return item
        }
    }

    // DEC-0021: file URLs saved inside an earlier iOS app container are rebased.
    private func readLibraries() throws -> [Library] {
        try decodedRows(sql: "SELECT payload FROM libraries")
            .map { (library: Library) -> Library in
                var library = library
                library.rootURL = ApplicationContainerPath.rebasedForCurrentContainer(library.rootURL)
                return library
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func readMediaItems(sql: String, bindings: [Binding] = []) throws -> [MediaItem] {
        try decodedRows(sql: sql, bindings: bindings).map { (item: MediaItem) -> MediaItem in
            var item = item
            item.localURL = ApplicationContainerPath.rebasedForCurrentContainer(item.localURL)
            return item
        }
    }

    func updateMediaIndex(for library: Library, changed: [MediaItem], removed: Set<UUID>) async throws {
        try prepareIfNeeded()
        try transaction {
            try write(library)
            // First, so a new row can take the path of one that goes.
            for id in removed {
                try execute("DELETE FROM media_items WHERE id = ?", bindings: [.text(id.uuidString)])
            }
            for incoming in changed {
                var item = incoming
                let persisted: [MediaItem] = try decodedRows(
                    sql: "SELECT payload FROM media_items WHERE id = ?",
                    bindings: [.text(item.id.uuidString)]
                )
                if let persisted = persisted.first {
                    item.playbackPosition = persisted.playbackPosition
                    item.lastPlayedAt = persisted.lastPlayedAt
                }
                try write(item)
            }
        }
    }

    func removeLibrary(id: UUID) async throws {
        try prepareIfNeeded()
        try execute("DELETE FROM libraries WHERE id = ?", bindings: [.text(id.uuidString)])
    }

    func playbackState(for mediaItemID: UUID) async throws -> PlaybackState? {
        try prepareIfNeeded()
        let rows: [PlaybackState] = try decodedRows(
            sql: "SELECT payload FROM playback_states WHERE media_item_id = ?",
            bindings: [.text(mediaItemID.uuidString)]
        )
        return rows.first
    }

    func savePlaybackState(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        try prepareIfNeeded()
        try transaction {
            try write(state, mediaItemID: mediaItemID)
            let items: [MediaItem] = try decodedRows(
                sql: "SELECT payload FROM media_items WHERE id = ?",
                bindings: [.text(mediaItemID.uuidString)]
            )
            if var item = items.first {
                item.playbackPosition = state.position
                if state.position > 0 { item.lastPlayedAt = Date() }
                try write(item)
            }
        }
    }

    private func prepareIfNeeded() throws {
        guard !isReady else { return }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var opened: OpaquePointer?
        guard sqlite3_open_v2(
            fileURL.path,
            &opened,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let opened { sqlite3_close(opened) }
            throw AppDatabaseError.open(message)
        }
        connection = opened
        do {
            _ = try stringRows(sql: "PRAGMA foreign_keys = ON")
            _ = try stringRows(sql: "PRAGMA journal_mode = WAL")
            _ = try stringRows(sql: "PRAGMA busy_timeout = 5000")
            try migrate()
            if removesDemoContent { try removeLegacyDemoContentIfNeeded() }
            isReady = true
            if try metadataValue(for: "did_seed") == nil {
                if let seedSnapshot { try writeInitialSnapshot(seedSnapshot) }
                try setMetadataValue("1", for: "did_seed")
            }
        } catch {
            sqlite3_close(opened)
            connection = nil
            throw error
        }
    }

    private func removeLegacyDemoContentIfNeeded() throws {
        guard try metadataValue(for: "did_remove_demo_content") == nil else { return }

        try transaction {
            let demoMediaIDs = Set(try stringRows(
                sql: "SELECT id FROM media_items WHERE library_id IN (SELECT id FROM libraries WHERE source = ?)",
                bindings: [.text(LibrarySource.demo.rawValue)]
            ).compactMap(UUID.init(uuidString:)))
            let demoDeviceIDs = Set(SampleData.devices.map(\.id))
            let demoPlaylistIDs = Set(SampleData.playlists.map(\.id))
            var auxiliary = try loadAuxiliary()
            auxiliary.downloads.removeAll { demoMediaIDs.contains($0.mediaItemID) }
            auxiliary.devices.removeAll { demoDeviceIDs.contains($0.id) }
            auxiliary.playlists.removeAll { demoPlaylistIDs.contains($0.id) }
            for index in auxiliary.playlists.indices {
                auxiliary.playlists[index].items.removeAll { demoMediaIDs.contains($0.mediaItemID) }
            }
            try writeAuxiliary(auxiliary)
            try execute("DELETE FROM libraries WHERE source = ?", bindings: [.text(LibrarySource.demo.rawValue)])
            try setMetadataValue("1", for: "did_remove_demo_content")
        }
    }

    private func migrate() throws {
        let version = Int(try stringRows(sql: "PRAGMA user_version").first ?? "0") ?? 0
        guard version <= 2 else { throw AppDatabaseError.sqlite("Unsupported schema version \(version)") }
        if version == 0 {
            try transaction {
                try execute("""
                    CREATE TABLE app_metadata (
                        key TEXT PRIMARY KEY,
                        value TEXT NOT NULL
                    )
                    """)
                try execute("""
                    CREATE TABLE libraries (
                        id TEXT PRIMARY KEY,
                        source TEXT NOT NULL,
                        root_path TEXT,
                        bookmark BLOB,
                        payload BLOB NOT NULL
                    )
                    """)
                try execute("""
                    CREATE TABLE media_items (
                        id TEXT PRIMARY KEY,
                        library_id TEXT REFERENCES libraries(id) ON DELETE CASCADE,
                        relative_path TEXT NOT NULL,
                        modification_date REAL,
                        file_size INTEGER NOT NULL,
                        payload BLOB NOT NULL,
                        UNIQUE(library_id, relative_path)
                    )
                    """)
                try execute("""
                    CREATE INDEX media_library_path
                    ON media_items(library_id, relative_path)
                    """)
                try execute("""
                    CREATE TABLE playback_states (
                        media_item_id TEXT PRIMARY KEY REFERENCES media_items(id) ON DELETE CASCADE,
                        payload BLOB NOT NULL
                    )
                    """)
                try execute("""
                    CREATE TABLE auxiliary_snapshot (
                        id INTEGER PRIMARY KEY CHECK(id = 1),
                        payload BLOB NOT NULL
                    )
                    """)
                try execute("PRAGMA user_version = 1")
            }
        }
        if version < 2 {
            // v2 admits image/PDF/3D/document enum values in media payloads.
            // Existing rows and playback checkpoints remain untouched.
            try execute("PRAGMA user_version = 2")
        }
    }

    private func writeInitialSnapshot(_ snapshot: AppSnapshot) throws {
        try transaction {
            for library in snapshot.libraries { try write(library) }
            for item in snapshot.mediaItems { try write(item) }
            for (id, state) in snapshot.playbackStates { try write(state, mediaItemID: id) }
            try writeAuxiliary(snapshot)
        }
    }

    private func write(_ library: Library) throws {
        try execute(
            """
            INSERT INTO libraries(id, source, root_path, bookmark, payload)
            VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                source = excluded.source,
                root_path = excluded.root_path,
                bookmark = excluded.bookmark,
                payload = excluded.payload
            """,
            bindings: [
                .text(library.id.uuidString),
                .text(library.source.rawValue),
                library.rootURL.map { .text($0.path) } ?? .null,
                library.securityScopedBookmark.map(Binding.blob) ?? .null,
                .blob(try encoder.encode(library))
            ]
        )
    }

    private func write(_ item: MediaItem) throws {
        try execute(
            """
            INSERT INTO media_items(id, library_id, relative_path, modification_date, file_size, payload)
            VALUES(?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                library_id = excluded.library_id,
                relative_path = excluded.relative_path,
                modification_date = excluded.modification_date,
                file_size = excluded.file_size,
                payload = excluded.payload
            """,
            bindings: [
                .text(item.id.uuidString),
                item.libraryID.map { .text($0.uuidString) } ?? .null,
                .text(item.relativePath),
                item.fileModificationDate.map { .double($0.timeIntervalSince1970) } ?? .null,
                .int64(item.fileSize),
                .blob(try encoder.encode(item))
            ]
        )
    }

    private func write(_ state: PlaybackState, mediaItemID: UUID) throws {
        var persisted = state
        persisted.mediaItemID = mediaItemID
        try execute(
            """
            INSERT INTO playback_states(media_item_id, payload) VALUES(?, ?)
            ON CONFLICT(media_item_id) DO UPDATE SET payload = excluded.payload
            """,
            bindings: [.text(mediaItemID.uuidString), .blob(try encoder.encode(persisted))]
        )
    }

    private func loadAuxiliary() throws -> AuxiliarySnapshot {
        let rows: [AuxiliarySnapshot] = try decodedRows(sql: "SELECT payload FROM auxiliary_snapshot WHERE id = 1")
        return rows.first ?? AuxiliarySnapshot(playlists: [], devices: [], downloads: [])
    }

    private func writeAuxiliary(_ snapshot: AppSnapshot) throws {
        try writeAuxiliary(AuxiliarySnapshot(
            playlists: snapshot.playlists,
            devices: snapshot.devices,
            downloads: snapshot.downloads
        ))
    }

    private func writeAuxiliary(_ auxiliary: AuxiliarySnapshot) throws {
        try execute(
            """
            INSERT INTO auxiliary_snapshot(id, payload) VALUES(1, ?)
            ON CONFLICT(id) DO UPDATE SET payload = excluded.payload
            """,
            bindings: [.blob(try encoder.encode(auxiliary))]
        )
    }

    private enum Binding {
        case text(String)
        case blob(Data)
        case double(Double)
        case int64(Int64)
        case null
    }

    private func execute(_ sql: String, bindings: [Binding] = []) throws {
        try withStatement(sql, bindings: bindings) { statement in
            guard sqlite3_step(statement) == SQLITE_DONE else { throw sqliteError() }
        }
    }

    private func decodedRows<T: Decodable>(sql: String, bindings: [Binding] = []) throws -> [T] {
        try withStatement(sql, bindings: bindings) { statement in
            var values: [T] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 0) else {
                    throw AppDatabaseError.corruptRecord(sql)
                }
                let count = Int(sqlite3_column_bytes(statement, 0))
                values.append(try decoder.decode(T.self, from: Data(bytes: bytes, count: count)))
            }
            return values
        }
    }

    private func stringRows(sql: String, bindings: [Binding] = []) throws -> [String] {
        try withStatement(sql, bindings: bindings) { statement in
            var values: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let text = sqlite3_column_text(statement, 0) {
                    values.append(String(cString: text))
                } else {
                    values.append(String(sqlite3_column_int64(statement, 0)))
                }
            }
            return values
        }
    }

    private func withStatement<T>(
        _ sql: String,
        bindings: [Binding],
        body: (OpaquePointer) throws -> T
    ) throws -> T {
        guard let connection else { throw AppDatabaseError.open("Database is closed") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw sqliteError() }
        defer { sqlite3_finalize(statement) }
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch binding {
            case .text(let value):
                result = sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
            case .blob(let value):
                result = value.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), sqliteTransient)
                }
            case .double(let value): result = sqlite3_bind_double(statement, index, value)
            case .int64(let value): result = sqlite3_bind_int64(statement, index, value)
            case .null: result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw sqliteError() }
        }
        return try body(statement)
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func metadataValue(for key: String) throws -> String? {
        try stringRows(sql: "SELECT value FROM app_metadata WHERE key = ?", bindings: [.text(key)]).first
    }

    private func setMetadataValue(_ value: String, for key: String) throws {
        try execute(
            "INSERT OR REPLACE INTO app_metadata(key, value) VALUES(?, ?)",
            bindings: [.text(key), .text(value)]
        )
    }

    private func sqliteError() -> AppDatabaseError {
        guard let connection else { return .open("Database is closed") }
        return .sqlite(String(cString: sqlite3_errmsg(connection)))
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
