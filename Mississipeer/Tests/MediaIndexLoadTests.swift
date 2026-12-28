#if os(macOS)
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// DEC-0053: the saved index is read once, a scan writes only what changed, and
/// Folders does not wait for either.
final class MediaIndexLoadTests: XCTestCase {
    func testStartUpScanReadsEachLibraryOnceAndWritesNoUnchangedRow() async throws {
        let fixture = try await Fixture(libraries: 10, filesEach: 3)
        let first = fixture.indexer()
        await first.start()
        await first.waitForStartupScan()
        let before = try await fixture.database.loadSnapshot()
        XCTAssertEqual(before.mediaItems.count, 30)

        let played = before.mediaItems[4]
        var checkpoint = PlaybackState.empty
        checkpoint.position = 42
        try await fixture.database.savePlaybackState(checkpoint, for: played.id)
        let playlist = Playlist(
            id: UUID(), name: "Mix", items: [PlaylistItem(id: UUID(), mediaItemID: played.id, position: 0, addedAt: Date())],
            createdAt: Date(), updatedAt: Date()
        )
        try await fixture.database.upsertPlaylist(playlist)
        let saved = try await fixture.database.loadSnapshot()

        // The next launch, with nothing changed on disk.
        let database = MeteredDatabase(SQLiteAppDatabase(fileURL: fixture.databaseURL))
        let second = fixture.indexer(database: database)
        await second.start()
        await second.waitForStartupScan()
        for _ in 0..<5 { _ = await second.currentState() }

        let meter = await database.meter
        XCTAssertEqual(meter.snapshotLoads, 0, "The whole index is never read at once")
        XCTAssertEqual(meter.libraryLoads, 1)
        XCTAssertEqual(meter.itemLoads.count, 10)
        XCTAssertEqual(Set(meter.itemLoads).count, 10, "Each library's rows are read once")
        XCTAssertEqual(meter.rowsWritten, 0)
        XCTAssertEqual(meter.rowsRemoved, 0)

        let state = await second.currentState()
        XCTAssertEqual(state.mediaItems.map(\.title), saved.mediaItems.map(\.title), "Same order as a full read")
        XCTAssertEqual(Set(state.mediaItems), Set(saved.mediaItems))
        XCTAssertEqual(state.mediaItems.first { $0.id == played.id }?.playbackPosition, 42)
        let after = try await SQLiteAppDatabase(fileURL: fixture.databaseURL).loadSnapshot()
        XCTAssertEqual(Set(after.mediaItems), Set(saved.mediaItems))
        XCTAssertEqual(after.playlists, saved.playlists)
        XCTAssertEqual(after.playbackStates, saved.playbackStates)
    }

    func testARescanWritesOnlyTheRowsThatChanged() async throws {
        let fixture = try await Fixture(libraries: 3, filesEach: 4)
        let database = MeteredDatabase(fixture.database)
        let indexer = fixture.indexer(database: database)
        await indexer.start()
        await indexer.waitForStartupScan()
        let library = fixture.libraries[1]
        let saved = await indexer.currentState().mediaItems.filter { $0.libraryID == library.id }
        let kept = try XCTUnwrap(saved.first { $0.fileName == "Track 1.mp3" })
        let gone = try XCTUnwrap(saved.first { $0.fileName == "Track 2.mp3" })
        await database.reset()

        // Played after the index was loaded, so the row in memory is older.
        var checkpoint = PlaybackState.empty
        checkpoint.position = 17
        try await fixture.database.savePlaybackState(checkpoint, for: kept.id)
        let root = try XCTUnwrap(library.rootURL)
        try Data("edited, and longer".utf8).write(to: root.appendingPathComponent("Track 1.mp3"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Track 2.mp3"))
        try Data("new".utf8).write(to: root.appendingPathComponent("A New One.mp3"))
        await indexer.rescan(libraryID: library.id)

        let meter = await database.meter
        XCTAssertEqual(meter.rowsWritten, 2)
        XCTAssertEqual(meter.rowsRemoved, 1)
        XCTAssertEqual(meter.itemLoads, [])
        let state = await indexer.currentState()
        XCTAssertEqual(state.mediaItems.count, 12)
        XCTAssertFalse(state.mediaItems.contains { $0.id == gone.id })
        XCTAssertEqual(state.mediaItems.first?.title, "A New One")
        let edited = try XCTUnwrap(state.mediaItems.first { $0.id == kept.id }, "An edited file keeps its row")
        XCTAssertEqual(edited.fileSize, 18)
        XCTAssertEqual(edited.playbackPosition, 17)
        XCTAssertNotNil(edited.lastPlayedAt)
        let stored = try await SQLiteAppDatabase(fileURL: fixture.databaseURL).loadSnapshot()
        XCTAssertEqual(Set(stored.mediaItems), Set(state.mediaItems), "Memory and database agree")
        XCTAssertEqual(stored.mediaItems.map(\.title), state.mediaItems.map(\.title))
    }

    func testAFolderOnAnUnpluggedDriveKeepsItsRowsAndPlayback() async throws {
        let fixture = try await Fixture(libraries: 2, filesEach: 3)
        let first = fixture.indexer()
        await first.start()
        await first.waitForStartupScan()
        let library = fixture.libraries[0]
        let root = try XCTUnwrap(library.rootURL)
        let rows = await first.currentState().mediaItems.filter { $0.libraryID == library.id }
        var checkpoint = PlaybackState.empty
        checkpoint.position = 9
        try await fixture.database.savePlaybackState(checkpoint, for: rows[0].id)

        let unplugged = root.deletingLastPathComponent().appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: root, to: unplugged)
        try? FileManager.default.removeItem(at: root)
        // A bookmark follows a moved folder, which an unplugged drive does not do.
        let second = fixture.indexer(access: SecurityScopedLibraryAccess(coder: PathBookmarkCoder()))
        await second.start()
        await second.waitForStartupScan()
        await second.rescan(libraryID: library.id)

        let state = await second.currentState()
        XCTAssertEqual(Set(state.mediaItems.filter { $0.libraryID == library.id }.map(\.id)), Set(rows.map(\.id)))
        XCTAssertEqual(state.mediaItems.first { $0.id == rows[0].id }?.playbackPosition, 9)
        XCTAssertNotEqual(state.statusByLibraryID[library.id], .idle)
        XCTAssertEqual(state.statusByLibraryID[fixture.libraries[1].id], .idle)
        let stored = try await fixture.database.loadSnapshot()
        XCTAssertEqual(stored.mediaItems.count, 6)
        XCTAssertEqual(stored.playbackStates[rows[0].id]?.position, 9)
    }

    func testANewRowCanTakeThePathOfARemovedOne() async throws {
        let fixture = try await Fixture(libraries: 1, filesEach: 1)
        let indexer = fixture.indexer()
        await indexer.start()
        await indexer.waitForStartupScan()
        let old = try await XCTUnwrapAsync(await indexer.currentState().mediaItems.first)
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        data["id"] = UUID().uuidString
        let new = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: data))
        try await fixture.database.updateMediaIndex(for: fixture.libraries[0], changed: [new], removed: [old.id])
        let rows = try await fixture.database.loadMediaItems(libraryID: fixture.libraries[0].id)
        XCTAssertEqual(rows.map(\.id), [new.id])
    }

    @MainActor
    func testFoldersShowBeforeTheMediaIndexIsLoaded() async throws {
        let fixture = try await Fixture(libraries: 2, filesEach: 1, bindsLibraries: false)
        let indexer = SlowIndexer()
        let state = fixture.root.appendingPathComponent("state", isDirectory: true)
        let coordinator = SyncthingCoordinator(
            configurationStore: fixture.store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: state.appendingPathComponent("identity.json")),
            serviceManager: StoppedIndexTestService(), indexer: indexer,
            manifestRepository: SignedManifestRepository(
                directoryURL: state.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: state.appendingPathComponent("manifest-state.json")
            )
        )
        let viewModel = SyncViewModel(engine: coordinator, controller: coordinator, indexer: indexer)
        let load = Task { await viewModel.load() }
        for _ in 0..<100 where viewModel.snapshot.folders.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(viewModel.snapshot.folders.count, 2, "Folders does not wait for the index")
        let isLoading = await !indexer.hasStarted()
        XCTAssertTrue(isLoading)

        // Once it is loaded, each folder is still bound to its library.
        await indexer.finishLoading(with: fixture.libraries)
        await load.value
        XCTAssertEqual(viewModel.libraryState.libraries.count, 2)
        var bound: [UUID] = []
        for _ in 0..<100 where bound.count < 2 {
            bound = try await fixture.store.load().folders.compactMap(\.libraryID)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(Set(bound), Set(fixture.libraries.map(\.id)))
    }
}

private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }

private struct Fixture {
    let root = TestScratch.makeDirectory()
    let databaseURL: URL
    let database: SQLiteAppDatabase
    let store: SyncConfigurationStore
    let libraries: [Library]

    init(libraries count: Int, filesEach: Int, bindsLibraries: Bool = true) async throws {
        databaseURL = root.appendingPathComponent("index.sqlite")
        database = SQLiteAppDatabase(fileURL: databaseURL)
        store = SyncConfigurationStore(fileURL: root.appendingPathComponent("state/configuration.json"))
        let access = SecurityScopedLibraryAccess()
        var libraries: [Library] = []
        for number in 0..<count {
            let folder = root.appendingPathComponent("Folder \(number)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in 0..<filesEach { try Data("fixture".utf8).write(to: folder.appendingPathComponent("Track \(file).mp3")) }
            let library = Library(
                id: UUID(), name: folder.lastPathComponent, source: .localFolder, rootURL: SyncPathValidator.canonical(folder),
                securityScopedBookmark: try await access.bookmark(for: folder), mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil
            )
            libraries.append(library)
            try await database.upsertLibrary(library)
        }
        self.libraries = libraries
        _ = try await store.update { configuration in
            configuration.folders = libraries.map {
                ManagedSyncFolderRecord(
                    id: UUID(), syncthingFolderID: "test-\($0.id)", libraryID: bindsLibraries ? $0.id : nil, name: $0.name,
                    localURL: $0.rootURL, mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date()
                )
            }
        }
    }

    func indexer(database: (any AppDatabase)? = nil, access: SecurityScopedLibraryAccess = SecurityScopedLibraryAccess()) -> LocalMediaLibraryIndexer {
        LocalMediaLibraryIndexer(
            database: database ?? self.database, scanner: AVFoundationMediaScanner(extractor: IndexTestExtractor()),
            access: access, monitor: SilentMonitor(), configurationStore: store
        )
    }
}

/// Without file events, so each test decides when a library is scanned.
private final class SilentMonitor: LibraryFileMonitoring, @unchecked Sendable {
    func setChangeHandler(_ handler: @escaping @Sendable (Set<UUID>) -> Void) {}
    func update(roots: [UUID: URL]) {}
    func stop() {}
}

private struct PathBookmarkCoder: SecurityScopedBookmarkCoding {
    func makeBookmark(for URL: URL) throws -> Data { Data() }
    func resolve(_ bookmark: Data, fallbackURL: URL?) throws -> BookmarkResolution {
        BookmarkResolution(URL: try XCTUnwrap(fallbackURL), isStale: false)
    }
    func startAccessing(_ URL: URL) -> Bool { true }
    func stopAccessing(_ URL: URL) {}
}

private struct IndexTestExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool { URL.pathExtension == "mp3" }
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(duration: 60, playbackKind: .audio)
    }
}

private actor MeteredDatabase: AppDatabase {
    struct Meter {
        var snapshotLoads = 0, libraryLoads = 0, rowsWritten = 0, rowsRemoved = 0
        var itemLoads: [UUID] = []
    }
    private let base: any AppDatabase
    private(set) var meter = Meter()
    init(_ base: any AppDatabase) { self.base = base }
    func reset() { meter = Meter() }

    func loadSnapshot() async throws -> AppSnapshot { meter.snapshotLoads += 1; return try await base.loadSnapshot() }
    func loadLibraries() async throws -> [Library] { meter.libraryLoads += 1; return try await base.loadLibraries() }
    func loadMediaItems(libraryID: UUID) async throws -> [MediaItem] {
        meter.itemLoads.append(libraryID)
        return try await base.loadMediaItems(libraryID: libraryID)
    }
    func updateMediaIndex(for library: Library, changed: [MediaItem], removed: Set<UUID>) async throws {
        meter.rowsWritten += changed.count
        meter.rowsRemoved += removed.count
        try await base.updateMediaIndex(for: library, changed: changed, removed: removed)
    }
    func loadPlayedItems() async throws -> [MediaItem] { try await base.loadPlayedItems() }
    func saveSnapshot(_ snapshot: AppSnapshot) async throws { try await base.saveSnapshot(snapshot) }
    func loadPlaylists() async throws -> [Playlist] { try await base.loadPlaylists() }
    func upsertPlaylist(_ playlist: Playlist) async throws { try await base.upsertPlaylist(playlist) }
    func deletePlaylist(id: UUID) async throws { try await base.deletePlaylist(id: id) }
    func upsertLibrary(_ library: Library) async throws { try await base.upsertLibrary(library) }
    func removeLibrary(id: UUID) async throws { try await base.removeLibrary(id: id) }
    func playbackState(for mediaItemID: UUID) async throws -> PlaybackState? { try await base.playbackState(for: mediaItemID) }
    func savePlaybackState(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        try await base.savePlaybackState(state, for: mediaItemID)
    }
}

/// An indexer whose saved index takes as long to load as the test wants.
private actor SlowIndexer: MediaLibraryIndexing {
    private var state = MediaLibraryState.empty
    private var isLoaded = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func finishLoading(with libraries: [Library]) {
        state.libraries = libraries
        isLoaded = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
    func hasStarted() async -> Bool { isLoaded }
    func start() async { if !isLoaded { await withCheckedContinuation { waiting.append($0) } } }
    func currentState() async -> MediaLibraryState { state }
    func updates() async -> AsyncStream<MediaLibraryState> { AsyncStream { $0.yield(state) } }
    func addFolders(at URLs: [URL]) async {}
    func rescan(libraryID: UUID) async {}
    func rescanAll() async {}
    func removeLibrary(id: UUID) async {}
}

private actor StoppedIndexTestService: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws {}
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}
#endif
