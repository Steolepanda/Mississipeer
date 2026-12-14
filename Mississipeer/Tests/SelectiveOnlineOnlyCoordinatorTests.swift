import CryptoKit
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// The coordinator's Remove Download flow against a fake daemon (DEC-0032):
/// what it writes, in which order, and that a refusal changes nothing.
final class SelectiveOnlineOnlyCoordinatorTests: XCTestCase {
    private let localID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"
    private let sourceID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    private let otherID = "BAEAQCA-IBAEAQC-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-AEAQCAI-BAEAQCA"

    private struct Fixture {
        var coordinator: SyncthingCoordinator
        var store: SyncConfigurationStore
        var indexer: MockMediaLibraryIndexer
        var folder: URL
        var recordID: UUID
        var libraryID: UUID
    }

    override func tearDown() {
        OnlineOnlyDaemonURLProtocol.reset()
        super.tearDown()
    }

    private func makeFixture(holders: [String], pending: [String] = []) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("online-only-coordinator-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Albums"), withIntermediateDirectories: true)
        try Data("track a".utf8).write(to: folder.appendingPathComponent("Albums/a.mp3"))
        try Data("track b".utf8).write(to: folder.appendingPathComponent("Albums/b.mp3"))

        let recordID = UUID(), libraryID = UUID()
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "online-only-share",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceID, sourcePrivateKey: Curve25519.Signing.PrivateKey()
        )
        var configuration = SyncConfiguration()
        configuration.folders = [ManagedSyncFolderRecord(
            id: recordID, syncthingFolderID: "online-only-share", libraryID: libraryID, name: "Media",
            localURL: folder, mode: .receiveOnly, sharedWithSyncthingDeviceIDs: [sourceID],
            isControlFolder: false, createdAt: Date(), shareID: invite.shareID,
            isSelective: true, selectedPaths: ["Albums"],
            onlineOnlyPaths: pending, pendingOnlineOnlyPaths: pending
        )]
        configuration.shares = [ManagedShareRecord(
            id: invite.shareID, folderRecordID: recordID, syncthingFolderID: "online-only-share",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: invite.sourceInstallationID,
            sourceSyncthingDeviceID: sourceID, readOnlyInvite: nil, readWriteInvite: nil, acceptedInvite: invite,
            activePermission: .readOnly, acceptsNewRecipients: false, generation: 1,
            revokedSyncthingDeviceIDs: [], enrollments: []
        )]
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        try await store.save(configuration)
        OnlineOnlyDaemonURLProtocol.configure(localID: localID, folderID: "online-only-share", folder: folder, holders: holders)

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [OnlineOnlyDaemonURLProtocol.self]
        let indexer = MockMediaLibraryIndexer()
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: RunningOnlineOnlyServiceManager(),
            indexer: indexer,
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            ),
            session: URLSession(configuration: sessionConfiguration)
        )
        return Fixture(coordinator: coordinator, store: store, indexer: indexer, folder: folder, recordID: recordID, libraryID: libraryID)
    }

    func testRemoveDownloadIgnoresFirstThenRemovesTheCopyAndKeepsTheMediaRow() async throws {
        let fixture = try await makeFixture(holders: [sourceID])
        try await fixture.coordinator.makeOnlineOnly(folderID: fixture.recordID, relativePaths: ["Albums/a.mp3"])

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/a.mp3").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/b.mp3").path))
        let saved = try await fixture.store.load()
        let record = try XCTUnwrap(saved.folders.first)
        XCTAssertEqual(record.selectedPaths, ["Albums"])
        XCTAssertEqual(record.onlineOnlyPaths, ["Albums/a.mp3"])
        XCTAssertEqual(record.pendingOnlineOnlyPaths, [], "The pending removal is cleared once it finishes")
        XCTAssertEqual(OnlineOnlyDaemonURLProtocol.postedIgnores().last, ["/Albums/a.mp3", "/Albums/a.mp3/**", "!/Albums", "!/Albums/**", "*"])
        XCTAssertTrue(OnlineOnlyDaemonURLProtocol.removedWhileIgnored(), "The file was removed only after the engine recorded it as ignored")
        let marks = await fixture.indexer.onlineOnlyMarks
        XCTAssertEqual(marks.first?.libraryID, fixture.libraryID)
        XCTAssertEqual(marks.first?.paths, ["Albums/a.mp3"])
    }

    /// Remove All Downloads: every chosen path at once. The whole folder goes
    /// back to online only, both files are removed after being recorded as ignored.
    @MainActor
    func testRemoveAllDownloadsClearsEveryChosenPath() async throws {
        let fixture = try await makeFixture(holders: [sourceID])
        var folder = SyncFolder(
            id: fixture.recordID, syncthingFolderID: "online-only-share", libraryID: fixture.libraryID, name: "Media",
            localURL: fixture.folder, mode: .receiveOnly, health: .healthy, progress: 1, totalBytes: 0, totalItems: 0,
            sharedWithDeviceIDs: [], conflictCount: 0, isPaused: false, isRemoteOnly: false
        )
        folder.isSelective = true
        folder.selectedPaths = ["Albums"]
        XCTAssertEqual(SyncViewModel.downloadedPaths(in: folder), ["Albums"])
        XCTAssertEqual(SyncViewModel.downloadedPaths(in: folder, under: "Albums"), ["Albums"])
        XCTAssertEqual(SyncViewModel.downloadedPaths(in: folder, under: "Other"), [])
        let viewModel = SyncViewModel(engine: fixture.coordinator, controller: fixture.coordinator)

        await viewModel.removeAllDownloads(in: folder)

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/a.mp3").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/b.mp3").path))
        let saved = try await fixture.store.load()
        let record = try XCTUnwrap(saved.folders.first)
        XCTAssertEqual(record.selectedPaths, [])
        XCTAssertEqual(record.pendingOnlineOnlyPaths, [])
        XCTAssertEqual(OnlineOnlyDaemonURLProtocol.postedIgnores().last, ["*"])
        XCTAssertTrue(OnlineOnlyDaemonURLProtocol.removedWhileIgnored())
    }

    /// One open file does not block the rest: it is kept and stays chosen with a
    /// deeper rule, the other is removed, and the error names what was kept.
    func testRemovingAFolderKeepsAnOpenFileAndRemovesTheRest() async throws {
        let fixture = try await makeFixture(holders: [sourceID])
        let lease = await SelectiveFileUseLeaseRegistry.shared.acquire(
            libraryID: fixture.libraryID, relativePath: "Albums/b.mp3", kind: .playback
        )
        defer { lease.release() }
        do {
            try await fixture.coordinator.makeOnlineOnly(folderID: fixture.recordID, relativePaths: ["Albums"])
            XCTFail("Expected a note about the kept file")
        } catch let error as SelectiveEvictionError {
            guard case .keptSome(1, _) = error else { return XCTFail("Unexpected \(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/a.mp3").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/b.mp3").path))
        let saved = try await fixture.store.load()
        let record = try XCTUnwrap(saved.folders.first)
        XCTAssertEqual(record.selectedPaths, ["Albums/b.mp3"], "The kept file keeps syncing")
        XCTAssertEqual(record.onlineOnlyPaths, [], "Online only is the default, so no rule is needed")
        XCTAssertEqual(record.pendingOnlineOnlyPaths, [])
        XCTAssertEqual(OnlineOnlyDaemonURLProtocol.postedIgnores().last, ["!/Albums/b.mp3", "!/Albums/b.mp3/**", "*"])
        XCTAssertTrue(OnlineOnlyDaemonURLProtocol.removedWhileIgnored())
    }

    /// The app quit mid-removal: the next refresh chooses the paths again, so a
    /// file still here does not stay ignored and stop syncing.
    func testRefreshChoosesAgainWhatAnInterruptedRemovalLeftPending() async throws {
        let fixture = try await makeFixture(holders: [sourceID], pending: ["Albums/a.mp3"])
        try await fixture.coordinator.synchronize()

        let saved = try await fixture.store.load()
        let record = try XCTUnwrap(saved.folders.first)
        XCTAssertEqual(record.selectedPaths, ["Albums"])
        XCTAssertEqual(record.onlineOnlyPaths, [])
        XCTAssertEqual(record.pendingOnlineOnlyPaths, [])
        XCTAssertEqual(OnlineOnlyDaemonURLProtocol.postedIgnores().first, ["!/Albums", "!/Albums/**", "*"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/a.mp3").path))
    }

    func testRemoveDownloadRefusesWhenOnlyANonSourceDeviceHoldsTheFile() async throws {
        let fixture = try await makeFixture(holders: [otherID])
        do {
            try await fixture.coordinator.makeOnlineOnly(folderID: fixture.recordID, relativePaths: ["Albums"])
            XCTFail("Expected a refusal")
        } catch let error as SelectiveEvictionError {
            guard case .notOnAnotherDevice = error else { return XCTFail("Unexpected \(error)") }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/a.mp3").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("Albums/b.mp3").path))
        let saved = try await fixture.store.load()
        let record = try XCTUnwrap(saved.folders.first)
        XCTAssertEqual(record.selectedPaths, ["Albums"])
        XCTAssertEqual(record.onlineOnlyPaths, [])
        XCTAssertEqual(record.pendingOnlineOnlyPaths, [])
        XCTAssertEqual(OnlineOnlyDaemonURLProtocol.postedIgnores(), [], "Nothing was changed in the engine")
        let marks = await fixture.indexer.onlineOnlyMarks
        XCTAssertTrue(marks.isEmpty)
    }
}

private actor RunningOnlineOnlyServiceManager: BackgroundSyncServiceManaging {
    private let runtimeInfo = SyncthingRuntimeInfo(
        apiBaseURL: URL(string: "http://127.0.0.1:18387")!,
        apiKey: "online-only-test-api-key-value-32ch",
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

/// A fake daemon for one folder: answers file records from the files on disk,
/// marks a file ignored once a `/path` pattern names it (or a parent), and
/// records whether every removal happened after that.
private final class OnlineOnlyDaemonURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var localID = ""
    private static var folderID = ""
    private static var folder: URL?
    private static var holders: [String] = []
    private static var ignoredPrefixes: [String] = []
    private static var ignores: [[String]] = []
    private static var reportedIgnored = Set<String>()

    static func configure(localID: String, folderID: String, folder: URL, holders: [String]) {
        lock.lock(); defer { lock.unlock() }
        self.localID = localID
        self.folderID = folderID
        self.folder = folder
        self.holders = holders
        ignoredPrefixes = []
        ignores = []
        reportedIgnored = []
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        folder = nil
        ignores = []
        ignoredPrefixes = []
        reportedIgnored = []
    }

    static func postedIgnores() -> [[String]] {
        lock.lock(); defer { lock.unlock() }
        return ignores
    }

    /// True when every file now missing from disk had been reported ignored first.
    static func removedWhileIgnored() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let folder else { return false }
        for path in ["Albums/a.mp3", "Albums/b.mp3"]
        where !FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path) {
            if !reportedIgnored.contains(path) { return false }
        }
        return true
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let path = url.path
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var status = 200
        var body = Data()
        Self.lock.lock()
        switch (request.httpMethod ?? "GET", path) {
        case ("GET", "/rest/system/status"):
            body = Data(#"{"myID":"\#(Self.localID)"}"#.utf8)
        case ("GET", "/rest/config/folders"):
            body = Data(#"[{"id":"\#(Self.folderID)","label":"Media","path":"/x","type":"receiveonly","devices":[],"order":"smallestFirst","paused":false}]"#.utf8)
        case ("GET", "/rest/db/file"):
            let file = query.first { $0.name == "file" }?.value ?? ""
            body = fileRecord(file)
        case ("POST", "/rest/db/ignores"):
            let data = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
            let patterns = (try? JSONDecoder().decode(SyncthingIgnorePatternsDTO.self, from: data).ignore) ?? []
            Self.ignores.append(patterns)
            Self.ignoredPrefixes = patterns
            body = data
        case ("POST", "/rest/db/scan"):
            break
        // Enough of a refresh to reach the selective reconciliation.
        case ("GET", "/rest/system/version"):
            body = Data(#"{"version":"v2.1.2"}"#.utf8)
        case ("GET", "/rest/config/devices"):
            body = Data("[]".utf8)
        case ("GET", "/rest/system/connections"):
            body = Data(#"{"connections":{}}"#.utf8)
        case ("GET", "/rest/cluster/pending/devices"), ("GET", "/rest/cluster/pending/folders"):
            body = Data("{}".utf8)
        case ("GET", "/rest/db/ignores"):
            body = Data(#"{"ignore":["*"]}"#.utf8)
        case ("PUT", _), ("PATCH", _):
            break
        default:
            status = 503
        }
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Called with the lock held.
    private func fileRecord(_ file: String) -> Data {
        guard let folder = Self.folder,
              let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file).path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date else {
            return Data(#"{"global":{"name":"\#(file)","type":"FILE_INFO_TYPE_FILE","version":["SOURCEX:1"]},"availability":[]}"#.utf8)
        }
        let ignored = Self.isIgnored(file, patterns: Self.ignoredPrefixes)
        if ignored { Self.reportedIgnored.insert(file) }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let time = formatter.string(from: modified)
        let holders = Self.holders.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        let record = #""name":"\#(file)","type":"FILE_INFO_TYPE_FILE","size":\#(size),"modified":"\#(time)","version":["SOURCEX:1"]"#
        return Data(#"{"global":{\#(record)},"local":{\#(record),"ignored":\#(ignored),"invalid":\#(ignored)},"availability":[\#(holders)]}"#.utf8)
    }

    /// Syncthing's rule: the first matching pattern decides; `!` un-ignores.
    private static func isIgnored(_ file: String, patterns: [String]) -> Bool {
        for raw in patterns {
            let negated = raw.hasPrefix("!")
            let pattern = negated ? String(raw.dropFirst()) : raw
            let matches: Bool
            if pattern == "*" {
                matches = true
            } else if pattern.hasSuffix("/**") {
                matches = file.hasPrefix(String(pattern.dropFirst().dropLast(3)) + "/")
            } else {
                let base = String(pattern.dropFirst())
                matches = file == base || file.hasPrefix(base + "/")
            }
            if matches { return !negated }
        }
        return false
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
