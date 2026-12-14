import Foundation
import PeerSyncKit
import SQLite3
import UniformTypeIdentifiers
import XCTest
#if os(macOS)
import AppKit
import SwiftUI
#endif
@testable import Mississipeer

final class MediaExperienceTests: XCTestCase {
    func testScannerIndexesDocumentsByTypeAndPreservesIdentityAndResume() async throws {
        let root = TestScratch.makeDirectory()
        for name in ["Family.pdf", "Course.png", "DJ Set.usdz", "Notes.txt"] {
            try Data("fixture".utf8).write(to: root.appendingPathComponent(name))
        }
        let library = makeLibrary(root: root)
        let scanner = AVFoundationMediaScanner()
        let first = try await scanner.scan(library: library, rootURL: root, existing: [])
        XCTAssertEqual(Set(first.mediaItems.map(\.playbackKind)), [.pdf, .image, .model, .document])
        XCTAssertEqual(first.mediaItems.first(where: { $0.fileName == "Family.pdf" })?.mediaKind, .pdf)
        var saved = first.mediaItems
        saved[0].playbackPosition = 12
        saved[0].lastPlayedAt = Date(timeIntervalSince1970: 123)
        let second = try await scanner.scan(library: library, rootURL: root, existing: saved)
        XCTAssertEqual(first.mediaItems.map(\.id), second.mediaItems.map(\.id))
        XCTAssertEqual(second.mediaItems[0].playbackPosition, 12)
        XCTAssertEqual(second.mediaItems[0].lastPlayedAt, saved[0].lastPlayedAt)
        XCTAssertEqual(AVFoundationMetadataExtractor.documentKind(for: .pdf), .pdf)
        XCTAssertEqual(AVFoundationMetadataExtractor.documentKind(for: .usdz), .model)
    }

    @MainActor
    func testTypeAvailabilitySearchAndSortCompose() async {
        let library = makeLibrary(root: TestScratch.makeDirectory())
        let kinds: [MediaPlaybackKind] = [.audio, .video, .image, .pdf, .model, .document]
        var items = kinds.map { makeItem(library: library, kind: $0) }
        items[3].title = "Guide"
        items[3].isAvailableLocally = false
        items[3].hostedByDeviceIDs = [UUID()]
        let model = LibraryViewModel(indexer: ExperienceIndexer(state: state(library, items)))
        await model.load()
        for (filter, kind) in zip([LibraryFilter.music, .movies, .images, .pdfs, .models, .documents], kinds) {
            model.filter = filter
            XCTAssertEqual(model.filteredMedia.map(\.playbackKind), [kind])
        }
        model.filter = .pdfs
        model.searchText = "Guide"
        model.availability = .onDevice
        XCTAssertTrue(model.filteredMedia.isEmpty)
        model.availability = .elsewhere
        XCTAssertEqual(model.filteredMedia.map(\.title), ["Guide"])
        model.clearFilters()
        XCTAssertEqual(model.filteredMedia.count, 6)
    }

    func testOnlyRegisteredFoldersAreVisibleWithoutDeletingHistoricalState() {
        let registered = makeLibrary(root: TestScratch.makeDirectory())
        let historical = makeLibrary(root: TestScratch.makeDirectory())
        var old = makeItem(library: historical, kind: .audio)
        old.playbackPosition = 42
        old.lastPlayedAt = Date(timeIntervalSince1970: 456)
        let current = makeItem(library: registered, kind: .video)
        let original = MediaLibraryState(libraries: [registered, historical], mediaItems: [current, old],
                                        statusByLibraryID: [:], databaseError: nil)
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [folder(registered)]
        let visible = original.registered(in: snapshot)
        XCTAssertEqual(visible.mediaItems.map(\.id), [current.id])
        XCTAssertEqual(visible.libraries.map(\.id), [registered.id])
        XCTAssertEqual(original.mediaItems[1].playbackPosition, 42)
        XCTAssertEqual(original.mediaItems[1].lastPlayedAt, old.lastPlayedAt)
        snapshot.folders = []
        XCTAssertTrue(original.registered(in: snapshot).mediaItems.isEmpty)
    }

    func testSequentialQueueRepeatOneAndRepeatAll() {
        let ids = [UUID(), UUID(), UUID()]
        var queue = PlaybackQueue()
        queue.update(ids)
        queue.select(ids[0])
        XCTAssertEqual(queue.next(repeatMode: .one, atEnd: true), ids[0])
        XCTAssertEqual(queue.next(repeatMode: .one, atEnd: false), ids[1])
        queue.select(ids[2])
        XCTAssertNil(queue.next(repeatMode: .off, atEnd: true))
        XCTAssertEqual(queue.next(repeatMode: .all, atEnd: true), ids[0])
        XCTAssertEqual(queue.previous(), ids[1])
        queue.update([ids[0]])
        XCTAssertNil(queue.currentID)
    }

    func testShuffleVisitsEveryItemOncePerCycle() throws {
        let ids = (0..<20).map { _ in UUID() }
        var queue = PlaybackQueue()
        queue.update(ids)
        queue.select(ids[0])
        queue.setShuffle(true)
        var visited = [ids[0]]
        for _ in 1..<ids.count {
            let next = try XCTUnwrap(queue.next(repeatMode: .off, atEnd: true))
            XCTAssertFalse(visited.contains(next))
            visited.append(next)
            queue.select(next)
        }
        XCTAssertEqual(Set(visited), Set(ids))
        XCTAssertNil(queue.next(repeatMode: .off, atEnd: true))
        XCTAssertNotEqual(queue.next(repeatMode: .all, atEnd: true), visited.last)
        queue.setShuffle(false)
        XCTAssertEqual(queue.order, ids)
    }

    @MainActor
    func testPlaybackCompletionAdvancesAndRepeatOneRestarts() async throws {
        let library = makeLibrary(root: TestScratch.makeDirectory())
        let items = (0..<2).map { makeItem(library: library, kind: .audio, name: "Track \($0).mp3") }
        for item in items { try Data("fixture".utf8).write(to: XCTUnwrap(item.localURL)) }
        let store = MockPlaybackStateStore()
        let service = MediaPlayerService(stateStore: store)
        let model = PlayerViewModel(service: service, indexer: ExperienceIndexer(state: state(library, items)))
        await model.prepare()
        await model.select(items[0], autoplay: false)
        service.seek(to: 24)
        await service.checkpoint()
        await service.handlePlaybackEnded()
        XCTAssertEqual(model.selectedItem?.id, items[1].id)
        let completed = try await store.state(for: items[0].id)
        XCTAssertEqual(completed?.position, 0)
        model.cycleRepeat() // all
        model.cycleRepeat() // one
        service.seek(to: 18)
        await service.handlePlaybackEnded()
        XCTAssertEqual(model.selectedItem?.id, items[1].id)
        XCTAssertEqual(service.playbackState.position, 0)
        await service.stop()
    }

    func testSQLiteVersionOneUpgradePreservesPlaybackAndRefusesNewerSchema() async throws {
        let root = TestScratch.makeDirectory()
        let file = root.appendingPathComponent("library.sqlite")
        let library = makeLibrary(root: root)
        let item = makeItem(library: library, kind: .audio)
        var checkpoint = PlaybackState.empty
        checkpoint.mediaItemID = item.id
        checkpoint.position = 37
        let first = SQLiteAppDatabase(fileURL: file, seedSnapshot: AppSnapshot(
            libraries: [library], mediaItems: [item], playbackStates: [item.id: checkpoint],
            playlists: [], devices: [], downloads: []))
        _ = try await first.loadSnapshot()
        try setVersion(1, file: file)
        let upgraded = SQLiteAppDatabase(fileURL: file)
        let snapshot = try await upgraded.loadSnapshot()
        XCTAssertEqual(snapshot.playbackStates[item.id]?.position, 37)
        XCTAssertEqual(snapshot.mediaItems.first?.id, item.id)
        try setVersion(3, file: file)
        do {
            _ = try await SQLiteAppDatabase(fileURL: file).loadSnapshot()
            XCTFail("Newer database schema must be refused")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Unsupported schema")) }
    }

    #if os(macOS)
    @MainActor
    func testNativeLibraryLayoutsRenderAtWideAndCompactWidths() async throws {
        let library = makeLibrary(root: TestScratch.makeDirectory())
        let kinds: [MediaPlaybackKind] = [.audio, .video, .image, .pdf, .model, .document]
        let names = ["Evening Jazz", "Mountain Walk", "Holiday Photo", "Travel Guide", "Room Model", "Trip Notes"]
        let items = zip(kinds, names).map { makeItem(library: library, kind: $0.0, name: $0.1) }
        let indexer = ExperienceIndexer(state: state(library, items))
        let container = AppContainer(database: InMemoryAppDatabase(snapshot: .empty),
            syncEngine: MockSyncEngine(), syncthingController: MockSyncthingController(),
            libraryIndexer: indexer, playbackStateStore: MockPlaybackStateStore())
        for width in [980, 540] {
            let view = LibraryView(indexer: indexer, onPlay: { _ in }).environmentObject(container)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 740),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = window.contentView!.bounds
            // Allow the SwiftUI tasks and native list layout to commit before
            // rendering; this is a test-only wait, not a product interval.
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 1_000)
            try bytes.write(to: URL(fileURLWithPath: "/private/tmp/mississipeer-library-\(width).png"))
            window.close()
        }
    }

    func testDisconnectedLibraryReusesIndexAndPlaybackWhenRegisteredAgain() async throws {
        let root = TestScratch.makeDirectory()
        let file = root.appendingPathComponent("Track.mp3")
        try Data("fixture".utf8).write(to: file)
        let library = makeLibrary(root: root)
        let item = makeItem(library: library, kind: .audio, name: "Track.mp3")
        let database = InMemoryAppDatabase(snapshot: AppSnapshot(
            libraries: [library], mediaItems: [item], playbackStates: [:], playlists: [], devices: [], downloads: []))
        var checkpoint = PlaybackState.empty
        checkpoint.position = 23
        try await database.savePlaybackState(checkpoint, for: item.id)
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("sync.json"))
        let indexer = LocalMediaLibraryIndexer(database: database,
            scanner: AVFoundationMediaScanner(extractor: ExperienceMetadataExtractor()),
            access: SecurityScopedLibraryAccess(), configurationStore: store)
        await indexer.start()
        let hidden = await indexer.currentState()
        XCTAssertTrue(hidden.libraries.isEmpty)
        await indexer.addFolders(at: [root])
        let refused = await indexer.currentState()
        XCTAssertTrue(refused.libraries.isEmpty)
        _ = try await store.update { configuration in
            configuration.folders.append(ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: "test", libraryID: nil, name: library.name,
                localURL: root, mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date()))
        }
        await indexer.addFolders(at: [root])
        let visible = await indexer.currentState()
        XCTAssertEqual(visible.libraries.map(\.id), [library.id])
        XCTAssertEqual(visible.mediaItems.first?.id, item.id)
        XCTAssertEqual(visible.mediaItems.first?.playbackPosition, 23)
        XCTAssertNotNil(visible.mediaItems.first?.lastPlayedAt)
        let persisted = try await database.loadSnapshot()
        XCTAssertEqual(persisted.libraries.count, 1)
        _ = try await store.update { $0.folders = [] }
        let disconnected = await indexer.currentState()
        XCTAssertTrue(disconnected.libraries.isEmpty)
        let retained = try await database.loadSnapshot()
        XCTAssertEqual(retained.playbackStates[item.id]?.position, 23)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    /// A file whose metadata never loads (seen on an external drive) must not
    /// hold up start(): Folders, Media and the first sync refresh all wait on it.
    func testStartReturnsWhileAScanIsStuck() async throws {
        let root = TestScratch.makeDirectory()
        try Data("fixture".utf8).write(to: root.appendingPathComponent("Stuck.mp3"))
        let library = makeLibrary(root: root)
        let database = InMemoryAppDatabase(snapshot: AppSnapshot(
            libraries: [library], mediaItems: [], playbackStates: [:], playlists: [], devices: [], downloads: []))
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("sync.json"))
        _ = try await store.update { configuration in
            configuration.folders = [ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: "test", libraryID: library.id, name: library.name,
                localURL: root, mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date())]
        }
        let indexer = LocalMediaLibraryIndexer(database: database,
            scanner: AVFoundationMediaScanner(extractor: StuckMetadataExtractor()),
            access: SecurityScopedLibraryAccess(), configurationStore: store)
        await indexer.start()
        let state = await indexer.currentState()
        XCTAssertEqual(state.libraries.map(\.id), [library.id], "start() returned with the library listed")
    }

    /// DEC-0033: a folder moved in or out of private storage keeps every row,
    /// its playback position and its ID; only the absolute location changes.
    func testRelocatedLibraryKeepsRowsAndPlaybackPositions() async throws {
        let root = TestScratch.makeDirectory()
        let old = root.appendingPathComponent("Old", isDirectory: true)
        let new = root.appendingPathComponent("New", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: old.appendingPathComponent("Track.mp3"))
        let library = makeLibrary(root: old)
        let item = makeItem(library: library, kind: .audio, name: "Track.mp3")
        let database = InMemoryAppDatabase(snapshot: AppSnapshot(
            libraries: [library], mediaItems: [item], playbackStates: [:], playlists: [], devices: [], downloads: []))
        var checkpoint = PlaybackState.empty
        checkpoint.position = 41
        try await database.savePlaybackState(checkpoint, for: item.id)
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("sync.json"))
        let recordID = UUID()
        _ = try await store.update { configuration in
            configuration.folders = [ManagedSyncFolderRecord(
                id: recordID, syncthingFolderID: "test", libraryID: library.id, name: library.name,
                localURL: old, mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date())]
        }
        let indexer = LocalMediaLibraryIndexer(database: database,
            scanner: AVFoundationMediaScanner(extractor: ExperienceMetadataExtractor()),
            access: SecurityScopedLibraryAccess(), configurationStore: store)
        await indexer.start()

        try FileManager.default.moveItem(at: old, to: new)
        _ = try await store.update { configuration in
            configuration.folders[0].localURL = new
            configuration.folders[0].isPrivate = true
        }
        await indexer.relocateLibrary(id: library.id, to: new)

        let state = await indexer.currentState()
        XCTAssertEqual(state.libraries.first?.rootURL.map(SyncPathValidator.canonical), SyncPathValidator.canonical(new))
        XCTAssertEqual(state.mediaItems.map(\.id), [item.id], "Same row, same ID")
        XCTAssertEqual(state.mediaItems.first?.playbackPosition, 41)
        XCTAssertEqual(state.mediaItems.first?.localURL.map(SyncPathValidator.canonical),
                       SyncPathValidator.canonical(new.appendingPathComponent("Track.mp3")))
        let persisted = try await database.loadSnapshot()
        XCTAssertEqual(persisted.playbackStates[item.id]?.position, 41)
    }

    func testAddingFolderRegistersBeforeIndexingEvenWhenSyncIsDisabled() async throws {
        let root = TestScratch.makeDirectory()
        let mediaRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaRoot, withIntermediateDirectories: true)
        let aliasRoot = root.appendingPathComponent("Library Alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: aliasRoot, withDestinationURL: mediaRoot)
        let aliasHasDifferentSpelling = aliasRoot != mediaRoot
        let aliasHasSameCanonicalRoot = SyncPathValidator.canonical(aliasRoot)
            == SyncPathValidator.canonical(mediaRoot)
        XCTAssertTrue(aliasHasDifferentSpelling)
        XCTAssertTrue(aliasHasSameCanonicalRoot)
        let configuration = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        let indexer = RegistrationCheckingIndexer(store: configuration, root: mediaRoot)
        let coordinator = SyncthingCoordinator(
            configurationStore: configuration,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: DisabledExperienceService(), indexer: indexer)
        try await coordinator.addFolder(at: aliasRoot, mode: .sendOnly)
        let persisted = try await configuration.load()
        XCTAssertEqual(persisted.folders.filter { !$0.isControlFolder }.count, 1)
        let libraryID = indexer.library.id
        let registeredBeforeIndexing = await indexer.wasRegisteredBeforeIndexing
        XCTAssertEqual(persisted.folders.first?.libraryID, libraryID)
        XCTAssertTrue(registeredBeforeIndexing)
        XCTAssertFalse(persisted.preferences.backgroundSyncEnabled)
        XCTAssertTrue(persisted.shares.isEmpty)
    }
    #endif

    private func makeLibrary(root: URL) -> Library {
        Library(id: UUID(), name: "Library", source: .localFolder, rootURL: root,
                securityScopedBookmark: nil, mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
    }
    private func makeItem(library: Library, kind: MediaPlaybackKind, name: String = "Item") -> MediaItem {
        MediaItem(id: UUID(), libraryID: library.id, source: .downloaded, title: name,
                  fileName: name, relativePath: name, mediaKind: kind.mediaKind, playbackKind: kind,
                  duration: kind.isTimeBased ? 60 : 0, fileSize: 7,
                  localURL: library.rootURL?.appendingPathComponent(name), isAvailableLocally: true,
                  hostedByDeviceIDs: [], playbackPosition: 0)
    }
    private func state(_ library: Library, _ items: [MediaItem]) -> MediaLibraryState {
        MediaLibraryState(libraries: [library], mediaItems: items, statusByLibraryID: [library.id: .idle], databaseError: nil)
    }
    private func folder(_ library: Library) -> SyncFolder {
        SyncFolder(id: UUID(), syncthingFolderID: "test", libraryID: library.id, name: library.name,
                   localURL: library.rootURL, mode: .sendOnly, health: .paused, progress: 1,
                   totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: 0,
                   isPaused: true, isRemoteOnly: false)
    }
    private func setVersion(_ version: Int, file: URL) throws {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "PRAGMA user_version = \(version)", nil, nil, nil), SQLITE_OK)
    }
}

private struct StuckMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool { URL.pathExtension == "mp3" }
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        // Test-only: never finishes within the test, like a hung asset load.
        try await Task.sleep(for: .seconds(3_600))
        return ExtractedMediaMetadata(duration: 60, playbackKind: .audio)
    }
}

private struct ExperienceMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool { URL.pathExtension == "mp3" }
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(duration: 60, playbackKind: .audio)
    }
}

private actor ExperienceIndexer: MediaLibraryIndexing {
    let state: MediaLibraryState
    init(state: MediaLibraryState) { self.state = state }
    func currentState() async -> MediaLibraryState { state }
    func updates() async -> AsyncStream<MediaLibraryState> { AsyncStream { $0.yield(state); $0.finish() } }
    func start() async {}
    func addFolders(at URLs: [URL]) async {}
    func rescan(libraryID: UUID) async {}
    func rescanAll() async {}
    func removeLibrary(id: UUID) async {}
}

#if os(macOS)
private actor RegistrationCheckingIndexer: MediaLibraryIndexing {
    let store: SyncConfigurationStore
    let library: Library
    private(set) var wasRegisteredBeforeIndexing = false
    private var libraries: [Library] = []
    init(store: SyncConfigurationStore, root: URL) {
        self.store = store
        library = Library(id: UUID(), name: root.lastPathComponent, source: .localFolder, rootURL: root,
                          securityScopedBookmark: nil, mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
    }
    func addFolders(at URLs: [URL]) async {
        if let configuration = try? await store.load(),
           let registeredRoot = configuration.folders.first(where: { !$0.isControlFolder })?.localURL,
           let libraryRoot = library.rootURL {
            wasRegisteredBeforeIndexing = SyncPathValidator.canonical(registeredRoot)
                == SyncPathValidator.canonical(libraryRoot)
        } else {
            wasRegisteredBeforeIndexing = false
        }
        libraries = [library]
    }
    func currentState() async -> MediaLibraryState { MediaLibraryState(libraries: libraries, mediaItems: [], statusByLibraryID: [:], databaseError: nil) }
    func updates() async -> AsyncStream<MediaLibraryState> { AsyncStream { $0.finish() } }
    func start() async {}
    func rescan(libraryID: UUID) async {}
    func rescanAll() async {}
    func removeLibrary(id: UUID) async {}
}
private actor DisabledExperienceService: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws {}
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}
#endif
