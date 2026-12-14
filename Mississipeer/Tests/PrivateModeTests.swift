import Foundation
import PeerSyncKit
#if os(iOS)
import QuickLook
import SwiftUI
#endif
import XCTest
@testable import Mississipeer

/// Private mode (DEC-0033): what is hidden while locked, the lock itself, the
/// persisted flag, and on iPhone/iPad the crash-safe move out of the Files root.
@MainActor
final class PrivateModeTests: XCTestCase {
    // MARK: Persisted flag

    func testOlderFolderRecordsDecodeAsNotPrivate() throws {
        let json = #"{"id":"\#(UUID().uuidString)","syncthingFolderID":"f","name":"Music","mode":"sendOnly"}"#
        let record = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: Data(json.utf8))
        XCTAssertFalse(record.isPrivate)
        XCTAssertNil(record.pendingPrivacyMoveURL)
    }

    func testPrivateFlagAndPendingMoveRoundTrip() throws {
        let target = URL(fileURLWithPath: "/tmp/private/Music", isDirectory: true)
        let record = ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "f", libraryID: nil, name: "Music", localURL: nil,
            mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date(),
            isPrivate: true, pendingPrivacyMoveURL: target
        )
        let decoded = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: JSONEncoder().encode(record))
        XCTAssertTrue(decoded.isPrivate)
        XCTAssertEqual(decoded.pendingPrivacyMoveURL, target)
    }

    // MARK: What locked private mode hides

    func testLockedSnapshotHidesPrivateFoldersAndTheirMedia() {
        let open = folder(name: "Holidays", isPrivate: false)
        let hidden = folder(name: "Private", isPrivate: true)
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [open, hidden]

        let visible = snapshot.hidingPrivateFolders()
        XCTAssertEqual(visible.folders.map(\.name), ["Holidays"])
        XCTAssertTrue(snapshot.hasPrivateFolders)
        XCTAssertFalse(visible.hasPrivateFolders)

        let state = MediaLibraryState(
            libraries: [library(for: open), library(for: hidden)],
            mediaItems: [item(in: open), item(in: hidden)],
            statusByLibraryID: [:],
            databaseError: nil
        )
        XCTAssertEqual(state.registered(in: visible).mediaItems.map(\.libraryID), [open.libraryID])
        XCTAssertEqual(state.registered(in: snapshot).mediaItems.count, 2, "Unlocked shows both")
    }

    func testFilteredEngineHidesUntilUnlockedAndHidesAgainOnLock() async throws {
        let authenticator = FakeAuthenticator()
        let lock = PrivateModeLock(authenticator: authenticator, observesSystemLock: false)
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [folder(name: "Open", isPrivate: false), folder(name: "Private", isPrivate: true)]
        let engine = PrivacyFilteredSyncEngine(base: FixedSyncEngine(snapshot: snapshot), lock: lock)

        let lockedNames = await engine.snapshot().folders.map(\.name)
        XCTAssertEqual(lockedNames, ["Open"])

        var iterator = await engine.updates().makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first?.folders.map(\.name), ["Open"], "The stream starts locked")

        try await lock.unlock()
        let unlocked = await iterator.next()
        XCTAssertEqual(unlocked?.folders.map(\.name), ["Open", "Private"])
        let unlockedNames = await engine.snapshot().folders.map(\.name)
        XCTAssertEqual(unlockedNames, ["Open", "Private"])

        lock.lock()
        let relocked = await iterator.next()
        XCTAssertEqual(relocked?.folders.map(\.name), ["Open"])
    }

    // MARK: The lock

    func testCancellingStaysLockedAndLockingCountsGenerations() async throws {
        let authenticator = FakeAuthenticator()
        let lock = PrivateModeLock(authenticator: authenticator, observesSystemLock: false)

        authenticator.outcome = .failure(PrivateModeError.cancelled)
        try await lock.unlock()
        XCTAssertFalse(lock.isUnlocked, "Cancelling is silent and stays locked")

        authenticator.outcome = .failure(PrivateModeError.failed)
        do {
            try await lock.unlock()
            XCTFail("A failed check must not unlock")
        } catch {
            XCTAssertEqual(error as? PrivateModeError, .failed)
        }
        XCTAssertFalse(lock.isUnlocked)

        authenticator.outcome = .success(())
        try await lock.unlock()
        XCTAssertTrue(lock.isUnlocked)
        XCTAssertEqual(lock.lockGeneration, 0)
        lock.lock()
        lock.lock()
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertEqual(lock.lockGeneration, 1, "Locking twice is one lock")
    }

    func testOnlyLeavingTheAppReportsAnAutomaticLock() async throws {
        let lock = PrivateModeLock(authenticator: FakeAuthenticator(), observesSystemLock: false)
        var locks: [Bool] = []
        let subscription = lock.didLock.sink { locks.append($0) }
        lock.lock(automatically: true)
        XCTAssertEqual(locks, [], "Already locked: an ordinary folder stays open")
        try await lock.unlock()
        lock.lock()
        try await lock.unlock()
        lock.lock(automatically: true)
        XCTAssertEqual(locks, [false, true])
        subscription.cancel()
    }

    func testAStoppedEngineStillHidesPrivateFolders() async throws {
        let root = TestScratch.makeDirectory()
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        try await store.save(SyncConfiguration(folders: [("Open", false), ("Private", true)].map { name, isPrivate in
            ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: name, libraryID: nil, name: name, localURL: nil, mode: .sendOnly,
                sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date(), isPrivate: isPrivate
            )
        }))
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: StoppedPrivacyServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            )
        )
        let lock = PrivateModeLock(authenticator: FakeAuthenticator(), observesSystemLock: false)
        let engine = PrivacyFilteredSyncEngine(base: coordinator, lock: lock)
        await coordinator.refresh()
        let locked = await engine.snapshot()
        XCTAssertNotEqual(locked.serviceState, .running)
        XCTAssertEqual(locked.folders.map(\.name), ["Open"])
        try await lock.unlock()
        let unlocked = await engine.snapshot()
        XCTAssertEqual(unlocked.folders.map(\.name), ["Open", "Private"])
    }

    func testMakingPrivateIsRefusedWithoutADevicePasscode() async {
        let controller = MockSyncthingController()
        let viewModel = SyncViewModel(engine: FixedSyncEngine(snapshot: .disabled), controller: controller)
        let target = folder(name: "Private", isPrivate: false)

        await viewModel.setPrivate(true, for: target, canAuthenticate: false)
        var requests = await controller.privacyRequests
        XCTAssertTrue(requests.isEmpty, "Nothing changes when the folder could never be unlocked")
        XCTAssertEqual(viewModel.errorMessage, PrivateModeError.unavailable.errorDescription)

        await viewModel.setPrivate(true, for: target, canAuthenticate: true)
        requests = await controller.privacyRequests
        XCTAssertEqual(requests.map(\.isPrivate), [true])
        XCTAssertNil(viewModel.errorMessage)
    }

    // MARK: Storage roots

    func testPrivateRootIsOutsideTheFilesVisibleRoot() throws {
        let fileManager = try ScratchHomeFileManager(creating: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: fileManager.home) }
        let visible = ManagedFolderRoot.directory(fileManager: fileManager)
        let hidden = ManagedFolderRoot.privateDirectory(fileManager: fileManager)

        XCTAssertFalse(hidden.path.hasPrefix(fileManager.documents.path), "Files lists only Documents")
        XCTAssertTrue(hidden.path.hasPrefix(fileManager.library.path))
        XCTAssertTrue(ManagedFolderRoot.contains(hidden.appendingPathComponent("Music"), fileManager: fileManager))
        XCTAssertTrue(ManagedFolderRoot.contains(visible.appendingPathComponent("Music"), fileManager: fileManager))
        XCTAssertFalse(ManagedFolderRoot.contains(hidden, fileManager: fileManager))
        XCTAssertTrue(ManagedFolderRoot.isInPrivateDirectory(hidden.appendingPathComponent("Music"), fileManager: fileManager))
        XCTAssertFalse(ManagedFolderRoot.isInPrivateDirectory(visible.appendingPathComponent("Music"), fileManager: fileManager))
    }

    func testRelocationTargetKeepsTheNameAndNeverReusesADirectory() throws {
        let fileManager = try ScratchHomeFileManager(creating: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: fileManager.home) }
        let source = ManagedFolderRoot.directory(fileManager: fileManager).appendingPathComponent("Music", isDirectory: true)

        let first = try ManagedFolderRoot.relocationTarget(for: source, toPrivate: true, fileManager: fileManager)
        XCTAssertEqual(first.lastPathComponent, "Music")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let second = try ManagedFolderRoot.relocationTarget(for: source, toPrivate: true, fileManager: fileManager)
        XCTAssertEqual(second.lastPathComponent, "Music 2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path), "Nothing is created")
    }

    // MARK: Helpers

    private func folder(name: String, isPrivate: Bool) -> SyncFolder {
        SyncFolder(
            id: UUID(), syncthingFolderID: name, libraryID: UUID(), name: name,
            localURL: URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true), mode: .sendOnly,
            health: .healthy, progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [],
            conflictCount: 0, isPaused: false, isRemoteOnly: false, isPrivate: isPrivate
        )
    }

    private func library(for folder: SyncFolder) -> Library {
        Library(
            id: folder.libraryID!, name: folder.name, source: .localFolder, rootURL: folder.localURL,
            securityScopedBookmark: nil, mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil
        )
    }

    private func item(in folder: SyncFolder) -> MediaItem {
        var item = SampleData.mediaItems[0]
        item.libraryID = folder.libraryID
        item.source = .localFolder
        return item
    }
}

#if os(iOS)
/// The move itself runs against the Simulator's own container and a fake daemon.
final class PrivateModeFolderMoveTests: XCTestCase {
    private let localID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"

    override func tearDown() {
        PrivacyDaemonURLProtocol.reset()
        super.tearDown()
    }

    private func makeCoordinator(folder: URL, record: ManagedSyncFolderRecord) async throws
        -> (SyncthingCoordinator, SyncConfigurationStore, MockMediaLibraryIndexer) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        var configuration = SyncConfiguration()
        configuration.folders = [record]
        let store = SyncConfigurationStore(fileURL: scratch.appendingPathComponent("configuration.json"))
        try await store.save(configuration)
        PrivacyDaemonURLProtocol.configure(localID: localID, folderID: record.syncthingFolderID, path: folder.path)
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [PrivacyDaemonURLProtocol.self]
        let indexer = MockMediaLibraryIndexer()
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: scratch.appendingPathComponent("identity.json")),
            serviceManager: RunningPrivacyServiceManager(),
            indexer: indexer,
            manifestRepository: SignedManifestRepository(
                directoryURL: scratch.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: scratch.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )
        return (coordinator, store, indexer)
    }

    private func makeFolder() throws -> URL {
        let folder = try ManagedFolderRoot.makeDestination(named: "Private Test \(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        try Data("clip".utf8).write(to: folder.appendingPathComponent("clip.mov"))
        return folder
    }

    private func record(at folder: URL, libraryID: UUID, isPrivate: Bool = false, pending: URL? = nil) -> ManagedSyncFolderRecord {
        ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "privacy-folder", libraryID: libraryID, name: "Private Test",
            localURL: folder, mode: .receiveOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false,
            createdAt: Date(), isPrivate: isPrivate, pendingPrivacyMoveURL: pending
        )
    }

    func testMakingPrivateMovesTheFolderOutOfFilesWhilePausedAndKeepsItsMedia() async throws {
        let folder = try makeFolder()
        let libraryID = UUID()
        let saved = record(at: folder, libraryID: libraryID)
        let (coordinator, store, indexer) = try await makeCoordinator(folder: folder, record: saved)

        try await coordinator.setFolderPrivate(folderID: saved.id, isPrivate: true)

        let updatedConfiguration = try await store.load()
        let updated = try XCTUnwrap(updatedConfiguration.folders.first)
        let moved = try XCTUnwrap(updated.localURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: moved) }
        XCTAssertTrue(updated.isPrivate)
        XCTAssertNil(updated.pendingPrivacyMoveURL)
        XCTAssertTrue(ManagedFolderRoot.isInPrivateDirectory(moved))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "Gone from the Files-visible root")
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("clip.mov")), Data("clip".utf8), "Contents unchanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent(".stfolder").path))

        let puts = PrivacyDaemonURLProtocol.folderPuts()
        XCTAssertGreaterThanOrEqual(puts.count, 2)
        XCTAssertEqual(puts.first?.paused, true, "Paused before the move")
        XCTAssertEqual(puts.first?.path, folder.path, "The pause still names the old path")
        XCTAssertTrue(puts.dropFirst().contains { $0.path == moved.path && !$0.paused }, "Resumed at the new path")
        XCTAssertFalse(puts.contains { $0.path != folder.path && $0.path != moved.path }, "No other path was ever sent")

        let relocations = await indexer.relocations
        XCTAssertEqual(relocations.map(\.libraryID), [libraryID])
        XCTAssertEqual(relocations.first?.rootURL, moved)

        // And back: the folder returns to the Files-visible root.
        try await coordinator.setFolderPrivate(folderID: saved.id, isPrivate: false)
        let restoredConfiguration = try await store.load()
        let restored = try XCTUnwrap(restoredConfiguration.folders.first)
        let back = try XCTUnwrap(restored.localURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: back) }
        XCTAssertFalse(restored.isPrivate)
        XCTAssertFalse(ManagedFolderRoot.isInPrivateDirectory(back))
        XCTAssertTrue(back.path.hasPrefix(ManagedFolderRoot.directory().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: back.appendingPathComponent("clip.mov").path))
    }

    func testAMoveInterruptedAfterTheRenameIsFinishedAtLaunch() async throws {
        let folder = try makeFolder()
        let target = try ManagedFolderRoot.relocationTarget(for: folder, toPrivate: true)
        try FileManager.default.moveItem(at: folder, to: target)
        addTeardownBlock { try? FileManager.default.removeItem(at: target) }
        let libraryID = UUID()
        let saved = record(at: folder, libraryID: libraryID, pending: target)
        let (coordinator, store, indexer) = try await makeCoordinator(folder: folder, record: saved)

        _ = await coordinator.snapshot()

        let recoveredConfiguration = try await store.load()
        let recovered = try XCTUnwrap(recoveredConfiguration.folders.first)
        XCTAssertEqual(recovered.localURL.map(SyncPathValidator.canonical), SyncPathValidator.canonical(target))
        XCTAssertTrue(recovered.isPrivate, "Privacy follows where the folder actually is")
        XCTAssertNil(recovered.pendingPrivacyMoveURL)
        let relocations = await indexer.relocations
        XCTAssertEqual(relocations.map(\.libraryID), [libraryID])
    }

    func testAMoveInterruptedBeforeTheRenameIsAbandonedAtLaunch() async throws {
        let folder = try makeFolder()
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let target = try ManagedFolderRoot.relocationTarget(for: folder, toPrivate: true)
        let saved = record(at: folder, libraryID: UUID(), pending: target)
        let (coordinator, store, indexer) = try await makeCoordinator(folder: folder, record: saved)

        _ = await coordinator.snapshot()

        let recoveredConfiguration = try await store.load()
        let recovered = try XCTUnwrap(recoveredConfiguration.folders.first)
        XCTAssertEqual(recovered.localURL.map(SyncPathValidator.canonical), SyncPathValidator.canonical(folder))
        XCTAssertFalse(recovered.isPrivate)
        XCTAssertNil(recovered.pendingPrivacyMoveURL)
        let relocations = await indexer.relocations
        XCTAssertTrue(relocations.isEmpty)
    }

    func testDisconnectingAPrivateFolderMovesItBackIntoFiles() async throws {
        let folder = try makeFolder()
        let target = try ManagedFolderRoot.relocationTarget(for: folder, toPrivate: true)
        try FileManager.default.moveItem(at: folder, to: target)
        let saved = record(at: target, libraryID: UUID(), isPrivate: true)
        let (coordinator, store, _) = try await makeCoordinator(folder: target, record: saved)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.removeItem(at: folder)
        }

        try await coordinator.stopSyncing(folderID: saved.id)

        let remaining = try await store.load().folders
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("clip.mov").path),
                      "Files are kept and visible in Files again")
    }
}

/// What is left on screen after private mode locks, in a real window.
@MainActor
final class PrivateModeScreenTests: XCTestCase {
    private enum Opened { case folder, sheetInFolder, previewInFolder }

    func testLockingClosesAnOpenedFolderAndWhatItPresented() async throws {
        for opened in [Opened.folder, .sheetInFolder, .previewInFolder] {
            let lock = PrivateModeLock(authenticator: FakeAuthenticator(), observesSystemLock: false)
            try await lock.unlock()
            let window = UIWindow(windowScene: try windowScene())
            defer { window.isHidden = true }
            let latch = OpenOnce()
            window.rootViewController = UIHostingController(rootView: PrivateModeNavigationStack(lock: lock) {
                PrivateModeSectionHost(lock: lock) { Home(opened: opened, latch: latch) }
            })
            window.makeKeyAndVisible()
            try await wait("\(opened) opens") {
                depth(window) == 2 && (opened == .folder || window.rootViewController?.presentedViewController != nil)
            }
            lock.lock()
            try await wait("\(opened) closes") {
                depth(window) == 1 && window.rootViewController?.presentedViewController == nil
            }
        }
    }

    func testEnteringTheBackgroundLocks() async throws {
        let lock = PrivateModeLock(authenticator: FakeAuthenticator())
        try await lock.unlock()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(lock.isUnlocked, "Locked before the notification returns")
    }

    func testTheCoverStaysFromLeavingUntilTheAppIsInFrontAgain() async throws {
        let scene = try windowScene()
        let lock = PrivateModeLock(authenticator: FakeAuthenticator(), observesSystemLock: false)
        let cover = PrivacyCoverWindows(lock: lock)
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        XCTAssertFalse(cover.isCovering(scene), "Nothing private is showing")
        try await lock.unlock()
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        XCTAssertTrue(cover.isCovering(scene))
        XCTAssertTrue(scene.windows.contains { !$0.isHidden && $0.windowLevel > .alert }, "Above sheets and full-screen views")
        lock.lock(automatically: true)
        XCTAssertTrue(cover.isCovering(scene), "Still up for the app switcher's picture")
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        XCTAssertFalse(cover.isCovering(scene))
    }

    private func windowScene() throws -> UIWindowScene {
        try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func depth(_ window: UIWindow) -> Int {
        func walk(_ controller: UIViewController) -> Int {
            ([(controller as? UINavigationController)?.viewControllers.count ?? 0] + controller.children.map(walk)).max() ?? 0
        }
        return window.rootViewController.map(walk) ?? 0
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Timed out: \(what)")
    }

    /// The rebuilt home must not open the folder a second time.
    private final class OpenOnce { var isDone = false }

    private struct Home: View {
        let opened: Opened
        let latch: OpenOnce
        @State private var isOpen = false
        var body: some View {
            List { Text("Folders") }
                .navigationDestination(isPresented: $isOpen) { Folder(opened: opened) }
                .onAppear {
                    guard !latch.isDone else { return }
                    latch.isDone = true
                    isOpen = true
                }
        }
    }

    private struct Folder: View {
        let opened: Opened
        @State private var showsSheet = false
        @State private var preview: URL?
        var body: some View {
            Text("Private")
                .sheet(isPresented: $showsSheet) { Text("Private sheet") }
                .quickLookPreview($preview)
                .onAppear {
                    showsSheet = opened == .sheetInFolder
                    guard opened == .previewInFolder else { return }
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("private-preview.txt")
                    try? Data("private".utf8).write(to: file)
                    preview = file
                }
        }
    }
}

private actor RunningPrivacyServiceManager: BackgroundSyncServiceManaging {
    private let runtimeInfo = SyncthingRuntimeInfo(
        apiBaseURL: URL(string: "http://127.0.0.1:18388")!,
        apiKey: "privacy-test-api-key-value-32chars",
        processIdentifier: nil,
        version: "v2.1.2",
        startedAt: Date(),
        syncPort: nil
    )

    func state() async -> BackgroundServiceState { .running }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { runtimeInfo }
    func openApprovalSettings() async {}
}

/// A fake daemon for one folder that records every folder PUT in order.
private final class PrivacyDaemonURLProtocol: URLProtocol, @unchecked Sendable {
    struct FolderPut: Equatable { var path: String; var paused: Bool }
    private static let lock = NSLock()
    private static var localID = ""
    private static var folderID = ""
    private static var currentPath = "/x"
    private static var currentPaused = false
    private static var puts: [FolderPut] = []

    static func configure(localID: String, folderID: String, path: String) {
        lock.lock(); defer { lock.unlock() }
        self.localID = localID
        self.folderID = folderID
        puts = []
        currentPath = path
        currentPaused = false
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        puts = []
    }

    static func folderPuts() -> [FolderPut] {
        lock.lock(); defer { lock.unlock() }
        return puts
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        var status = 200
        var body = Data()
        Self.lock.lock()
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/rest/system/status"):
            body = Data(#"{"myID":"\#(Self.localID)"}"#.utf8)
        case ("GET", "/rest/config/folders"):
            body = Data(#"[{"id":"\#(Self.folderID)","label":"Private Test","path":"\#(Self.currentPath)","type":"receiveonly","devices":[],"order":"smallestFirst","paused":\#(Self.currentPaused)}]"#.utf8)
        case ("PUT", let path) where path.hasPrefix("/rest/config/folders/"):
            let data = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
            if let folder = try? JSONDecoder().decode(SyncthingFolderConfigurationDTO.self, from: data) {
                Self.puts.append(FolderPut(path: folder.path, paused: folder.paused))
                Self.currentPath = folder.path
                Self.currentPaused = folder.paused
            }
        case ("DELETE", _), ("POST", "/rest/db/scan"), ("PATCH", _), ("PUT", _):
            break
        case ("GET", "/rest/system/version"):
            body = Data(#"{"version":"v2.1.2"}"#.utf8)
        case ("GET", "/rest/config/devices"):
            body = Data("[]".utf8)
        case ("GET", "/rest/system/connections"):
            body = Data(#"{"connections":{}}"#.utf8)
        case ("GET", "/rest/cluster/pending/devices"), ("GET", "/rest/cluster/pending/folders"):
            body = Data("{}".utf8)
        default:
            status = 503
        }
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
#endif

// MARK: Shared test doubles

private actor StoppedPrivacyServiceManager: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}

private final class FakeAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    var outcome: Result<Void, Error> = .success(())
    var available = true
    func canAuthenticate() -> Bool { available }
    func authenticate(reason: String) async throws {
        _ = reason
        try outcome.get()
    }
}

private actor FixedSyncEngine: SyncEngineProtocol {
    let fixed: SyncSnapshot
    init(snapshot: SyncSnapshot) { fixed = snapshot }
    func status() async -> SyncStatus { fixed.overallStatus }
    func snapshot() async -> SyncSnapshot { fixed }
    func updates() async -> AsyncStream<SyncSnapshot> {
        let snapshot = fixed
        return AsyncStream { continuation in continuation.yield(snapshot) }
    }
    func synchronize() async throws {}
}

/// Points Documents and Library at a scratch home so root tests never touch the
/// real user folders on a Mac.
private final class ScratchHomeFileManager: FileManager, @unchecked Sendable {
    let home: URL
    var documents: URL { home.appendingPathComponent("Documents", isDirectory: true) }
    var library: URL { home.appendingPathComponent("Library", isDirectory: true) }

    override init() {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-home-\(UUID().uuidString)", isDirectory: true)
        super.init()
    }

    convenience init(creating: Bool) throws {
        self.init()
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    override func urls(for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
        switch directory {
        case .documentDirectory: [documents]
        case .libraryDirectory: [library]
        default: super.urls(for: directory, in: domainMask)
        }
    }
}
