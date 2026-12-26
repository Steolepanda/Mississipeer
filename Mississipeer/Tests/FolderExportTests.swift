import CryptoKit
import Foundation
import PeerSyncKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Mississipeer

/// Several folders' keys in one file, and joining from it (DEC-0051).
@MainActor
final class FolderExportTests: XCTestCase {
    private nonisolated static let sourceID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    private nonisolated static let localID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"

    override func tearDown() {
        ExportDaemonURLProtocol.reset()
        super.tearDown()
    }

    private func invite(_ name: String, permission: SharePermission = .readWrite, issuedAt: Date = Date()) throws -> ShareInvite {
        try ShareInvite(
            shareID: UUID(), permission: permission, syncthingFolderID: "ms-\(name.lowercased())", folderName: name,
            sourceName: "Mac mini", sourceInstallationID: UUID(), sourceSyncthingDeviceID: Self.sourceID,
            sourcePrivateKey: Curve25519.Signing.PrivateKey(), issuedAt: issuedAt
        )
    }

    private func file(_ names: [String]) throws -> FolderExportFile {
        FolderExportFile(name: "Parking", folders: try names.map { .init(key: try invite($0).encodedURL().absoluteString) })
    }

    // MARK: The file

    func testAFileComesBackAsItWasAndRefusesWhatIsNotOne() throws {
        let file = try file(["B", "A"])
        XCTAssertEqual(try FolderExportFile.open(file.encoded()), .ready(file))
        XCTAssertEqual(file.readableFolders().items.map(\.name), ["A", "B"])
        func fails(_ text: String, _ expected: FolderExportError, line: UInt = #line) {
            XCTAssertThrowsError(try FolderExportFile.open(Data(text.utf8)), line: line) { XCTAssertEqual($0 as? FolderExportError, expected, line: line) }
        }
        fails("hello", .notAnExport)
        fails(#"{"format":"other","version":1}"#, .notAnExport)
        fails(#"{"format":"mississipeer-folders","version":1}"#, .notAnExport)
        fails(#"{"format":"mississipeer-folders","version":1,"content":{"name":"x","folders":[]}}"#, .notAnExport)
        fails(#"{"format":"mississipeer-folders","version":2,"content":"anything"}"#, .newerVersion)
        XCTAssertThrowsError(try FolderExportFile.open(Data(count: FolderExportFile.maximumFileBytes + 1))) {
            XCTAssertEqual($0 as? FolderExportError, .tooLarge)
        }
        XCTAssertEqual(FolderExportFile.fileName(for: "../a/b"), "a b.mississipeer")
    }

    func testAPasswordHidesTheKeysAndOnlyTheRightOneOpensThem() throws {
        let file = try file(["App"])
        let data = try file.encoded(password: "pandá")
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("mississipeer:") || text.contains("Parking"), "No key and no name in the open")
        guard case var .locked(locked) = try FolderExportFile.open(data) else { return XCTFail("Expected a locked file") }
        XCTAssertEqual(try locked.unlock(password: "panda\u{301}"), file, "The same text typed another way")
        XCTAssertThrowsError(try locked.unlock(password: "panda")) { XCTAssertEqual($0 as? FolderExportError, .wrongPassword) }
        var changed = locked
        changed.box[changed.box.count - 1] ^= 1
        XCTAssertThrowsError(try changed.unlock(password: "pandá"))
        for rounds in [0, -1, 1, Int.max] {
            locked.rounds = rounds
            XCTAssertThrowsError(try locked.unlock(password: "pandá"), "A crafted cost is refused before any work")
        }
    }

    func testExpiredChangedAndRepeatedKeysAreLeftOut() throws {
        let good = try invite("Good"), other = try invite("Other")
        var forged = try invite("Forged")
        forged.folderName = "Renamed"
        let expiredKey = try expiredKey()
        let record = ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: other.syncthingFolderID, libraryID: nil, name: "Other", localURL: nil, mode: .sendOnly,
            sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date(), groupID: SyncFolderGroup.defaults[7].id,
            groupChangedAt: 5
        )
        let othersColor = try XCTUnwrap(FolderColorAnnouncement(record: record, groups: SyncFolderGroup.defaults)).label()
        let file = FolderExportFile(name: "x", folders: [
            .init(key: try good.encodedURL().absoluteString, color: othersColor, isProject: true),
            .init(key: try good.encodedURL().absoluteString),
            .init(key: try other.encodedURL().absoluteString, color: othersColor),
            .init(key: try forged.encodedURL().absoluteString),
            .init(key: expiredKey),
            .init(key: "https://example.com")
        ])
        let readable = file.readableFolders()
        XCTAssertEqual(readable.items.map(\.name), ["Good", "Other"])
        XCTAssertEqual(readable.unusable, 3)
        XCTAssertNil(readable.items[0].color, "A color for another folder is ignored")
        XCTAssertTrue(readable.items[0].isProject)
        XCTAssertEqual(readable.items[1].color?.group?.name, "Pink")
    }

    /// `encodedURL` refuses an expired key, so the text is made by hand.
    private func expiredKey() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(invite("Old", issuedAt: Date().addingTimeInterval(-40 * 24 * 60 * 60)))
        return "mississipeer://share?data=" + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func testTheFileTypeIsDeclaredSoTheSystemOpensIt() throws {
        let info = try XCTUnwrap(Bundle(for: SyncthingCoordinator.self).infoDictionary)
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertTrue(documents.contains { ($0["LSItemContentTypes"] as? [String])?.contains(UTType.mississipeerFolders.identifier) == true })
        let types = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let tags = types.first { $0["UTTypeIdentifier"] as? String == UTType.mississipeerFolders.identifier }?["UTTypeTagSpecification"] as? [String: Any]
        XCTAssertEqual(tags?["public.filename-extension"] as? [String], [FolderExportFile.fileExtension])
    }

    // MARK: Which folders

    private func folder(_ name: String, group: UUID?, mode: SyncFolderMode = .sendOnly, remote: Bool = false) -> SyncFolder {
        var folder = SyncFolder(
            id: UUID(), syncthingFolderID: "ms-\(name.lowercased())", libraryID: nil, name: name, localURL: URL(fileURLWithPath: "/x/\(name)"),
            mode: mode, health: .healthy, progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: 0,
            isPaused: false, isRemoteOnly: remote
        )
        folder.groupID = group
        return folder
    }

    func testAGroupExportsAllOfItsFoldersAndNothingElse() {
        let pink = SyncFolderGroup.defaults[7], red = SyncFolderGroup.defaults[0]
        var snapshot = SyncSnapshot.disabled
        snapshot.folderGroups = [pink, red]
        snapshot.folders = [
            folder("B", group: pink.id), folder("A", group: pink.id), folder("Far", group: pink.id, remote: true),
            folder("R", group: red.id), folder("None", group: nil), folder("Gone", group: UUID())
        ]
        XCTAssertEqual(FolderExportRequest(group: pink, snapshot: snapshot)?.folders.map(\.name), ["A", "B"])
        XCTAssertEqual(FolderExportRequest(group: nil, snapshot: snapshot)?.folders.map(\.name), ["Gone", "None"])
        XCTAssertEqual(FolderExportRequest(filter: .group(red.id), snapshot: snapshot)?.name, "Red")
        XCTAssertEqual(FolderExportRequest(filter: .all, snapshot: snapshot)?.folders.count, 5)
        XCTAssertNil(FolderExportRequest(group: SyncFolderGroup.defaults[1], snapshot: snapshot))
    }

    // MARK: On a device

    private struct Device {
        var coordinator: SyncthingCoordinator
        var store: SyncConfigurationStore
        var root: URL
    }

    private func device(_ configuration: SyncConfiguration = SyncConfiguration()) async throws -> Device {
        let root = SyncPathValidator.canonical(TestScratch.makeDirectory())
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("state/configuration.json"))
        try await store.save(configuration)
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [ExportDaemonURLProtocol.self]
        return Device(coordinator: SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("state/identity.json")),
            serviceManager: RunningExportService(), indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("state/manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("state/manifest-state.json")
            ),
            session: URLSession(configuration: session)
        ), store: store, root: root)
    }

    private func record(_ name: String, mode: SyncFolderMode, root: URL) throws -> ManagedSyncFolderRecord {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "ms-\(name.lowercased())", libraryID: nil, name: name, localURL: url, mode: mode,
            sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date(),
            groupID: SyncFolderGroup.defaults[7].id, groupChangedAt: 1_000
        )
    }

    private func share(_ folder: ManagedSyncFolderRecord, key: ShareInvite?, joined: ShareInvite? = nil, accepts: Bool = true) -> ManagedShareRecord {
        ManagedShareRecord(
            id: UUID(), folderRecordID: folder.id, syncthingFolderID: folder.syncthingFolderID, folderName: folder.name,
            sourceName: "Mac", sourceInstallationID: UUID(), sourceSyncthingDeviceID: Self.localID, readOnlyInvite: key,
            readWriteInvite: key, acceptedInvite: joined, activePermission: .readOnly, acceptsNewRecipients: accepts, generation: 4,
            revokedSyncthingDeviceIDs: [], enrollments: []
        )
    }

    #if os(iOS)
    /// On iPhone and iPad everything goes into Mississipeer's own storage.
    func testAPhoneExportsAndImportsInItsOwnStorage() async throws {
        let suffix = UUID().uuidString.prefix(6)
        let own = try ManagedFolderRoot.makeDestination(named: "Own \(suffix)", backedUp: true)
        var mine = try record("Own", mode: .sendOnly, root: own.deletingLastPathComponent())
        try FileManager.default.removeItem(at: XCTUnwrap(mine.localURL))
        mine.localURL = own
        var configuration = SyncConfiguration()
        configuration.folders = [mine]
        let device = try await device(configuration)
        let exported = try await device.coordinator.exportFolders([mine.id], named: "Phone", permission: .readWrite)
        XCTAssertEqual(exported.file.readableFolders().items.map(\.name), ["Own"])
        XCTAssertEqual(exported.skipped, [])

        let file = try self.file(["All \(suffix)", "Some \(suffix)", "Refused \(suffix)"])
        let items = file.readableFolders().items
        ExportDaemonURLProtocol.refuse(try XCTUnwrap(items.first { $0.name.hasPrefix("Refused") }).id)
        let failures = await device.coordinator.importFolders(items.map {
            FolderImportJoin(item: $0, destination: nil, usesExistingFiles: false, downloadsEverything: $0.name.hasPrefix("All"))
        }) { _ in }
        XCTAssertEqual(failures.map(\.name), ["Refused \(suffix)"])
        let joined = try await device.store.load().folders.filter { !$0.isControlFolder && $0.id != mine.id }
        defer { for url in joined.compactMap(\.localURL) + [own] { try? FileManager.default.removeItem(at: url) } }
        XCTAssertEqual(joined.map(\.name), ["All \(suffix)", "Some \(suffix)"])
        XCTAssertEqual(joined.map(\.isSelective), [false, true])
        let root = own.deletingLastPathComponent().standardizedFileURL.path
        for folder in joined {
            XCTAssertEqual(folder.localURL?.deletingLastPathComponent().standardizedFileURL.path, root)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/Refused \(suffix)"))
    }
    #endif

    #if os(macOS)
    func testExportMakesMissingKeysAndLeavesOtherFoldersAlone() async throws {
        let place = SyncPathValidator.canonical(TestScratch.makeDirectory())
        var plain = try record("Plain", mode: .sendOnly, root: place)
        plain.project = ProjectFolderSettings()
        let twoWay = try record("TwoWay", mode: .sendReceive, root: place)
        let received = try record("Received", mode: .receiveOnly, root: place)
        let joined = try record("Joined", mode: .sendReceive, root: place)
        let closed = try record("Closed", mode: .sendOnly, root: place)
        let untouched = try record("Untouched", mode: .sendOnly, root: place)
        var configuration = SyncConfiguration()
        configuration.folders = [plain, twoWay, received, joined, closed, untouched]
        configuration.shares = [share(joined, key: nil, joined: try invite("Joined")), share(closed, key: try invite("Closed"), accepts: false)]
        let device = try await device(configuration)
        let ids = [plain, twoWay, received, joined, closed].map(\.id)

        // Read Only first: no direction changes.
        let readOnly = try await device.coordinator.exportFolders(ids, named: "Parking", permission: .readOnly)
        XCTAssertEqual(readOnly.file.folders.count, 2)
        XCTAssertEqual(readOnly.skipped.map(\.name), ["Received", "Joined", "Closed"])
        var saved = try await device.store.load()
        XCTAssertEqual(saved.folders.map(\.mode), configuration.folders.map(\.mode))
        XCTAssertEqual(saved.shares.count, 4, "The folder that was not chosen gets no share")
        XCTAssertEqual(saved.shares.first { $0.folderRecordID == closed.id }, configuration.shares[1], "Allow New Devices stays off")

        let result = try await device.coordinator.exportFolders(ids, named: "Parking", permission: .readWrite)
        let items = result.file.readableFolders().items
        XCTAssertEqual(items.map(\.name), ["Plain", "TwoWay"])
        XCTAssertEqual(items.map(\.isProject), [true, false])
        XCTAssertTrue(items.allSatisfy { $0.invite.permission == .readWrite && $0.invite.sourceSyncthingDeviceID == Self.localID })
        XCTAssertEqual(items.map { $0.color?.group?.name }, ["Pink", "Pink"])
        XCTAssertGreaterThan(result.expiresAt.timeIntervalSinceNow, 29 * 24 * 60 * 60)
        saved = try await device.store.load()
        XCTAssertEqual(saved.folders.map(\.mode), [.sendReceive, .sendReceive, .receiveOnly, .sendReceive, .sendOnly, .sendOnly])
        for item in items {
            let share = try XCTUnwrap(saved.shares.first { $0.id == item.invite.shareID })
            XCTAssertTrue(share.canAccept(.readWrite), "The source admits a device that joins with this key")
            XCTAssertEqual(share.permission(forVariantID: item.invite.variantID), .readWrite)
        }
        XCTAssertEqual(ExportDaemonURLProtocol.folder("ms-plain")?["type"] as? String, "sendreceive")

        // Again: the same keys, so an earlier file still works.
        let again = try await device.coordinator.exportFolders(ids, named: "Parking", permission: .readWrite)
        XCTAssertEqual(again.file, result.file)
        do {
            _ = try await device.coordinator.exportFolders([received.id], named: "x", permission: .readOnly)
            XCTFail("Nothing to export")
        } catch FolderExportError.nothingToExport {}
    }

    func testKeysAboutToExpireAreReplacedAndMembersStay() async throws {
        let place = SyncPathValidator.canonical(TestScratch.makeDirectory())
        let day: TimeInterval = 24 * 60 * 60
        let old = try record("Old", mode: .sendOnly, root: place), fresh = try record("Fresh", mode: .sendOnly, root: place)
        var configuration = SyncConfiguration()
        configuration.folders = [old, fresh]
        var oldShare = share(old, key: try invite("Old", permission: .readOnly, issuedAt: Date().addingTimeInterval(-24 * day)))
        oldShare.enrollments = [ShareEnrollment(
            id: UUID(), recipientInstallationID: UUID(), recipientName: "iPad", recipientPublicKey: Data(),
            recipientSyncthingDeviceID: Self.sourceID, intendedPermission: .readOnly, state: .active, joinedAt: Date(),
            revokedAt: nil, lastProofNonce: nil, lastUpdatedAt: Date()
        )]
        let freshKey = try invite("Fresh", permission: .readOnly, issuedAt: Date().addingTimeInterval(-20 * day))
        configuration.shares = [oldShare, share(fresh, key: freshKey)]
        let device = try await device(configuration)
        let result = try await device.coordinator.exportFolders([old.id, fresh.id], named: "x", permission: .readOnly)
        let saved = try await device.store.load()
        XCTAssertEqual(saved.shares[0].generation, 5)
        XCTAssertGreaterThan(try XCTUnwrap(saved.shares[0].readOnlyInvite).expiresAt.timeIntervalSinceNow, 29 * day)
        XCTAssertEqual(saved.shares[0].enrollments.map(\.recipientName), ["iPad"])
        XCTAssertEqual(saved.shares[1].readOnlyInvite, freshKey, "A key with more than a week left is kept")
        XCTAssertEqual(result.expiresAt, freshKey.expiresAt)
    }

    func testImportPutsEveryFolderInPlaceAndOneFailureDoesNotStopTheRest() async throws {
        let device = try await device()
        let parent = device.root.appendingPathComponent("Parking", isDirectory: true)
        let copy = parent.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: copy.appendingPathComponent("a.txt"))
        let group = SyncFolderGroup(id: UUID(), name: "Parking", colorHex: "FF6FB5", changedAt: 900)
        func item(_ name: String, project: Bool = false) throws -> FolderImportItem {
            let invite = try invite(name)
            var folder = ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: invite.syncthingFolderID, libraryID: nil, name: name, localURL: nil, mode: .sendOnly,
                sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date()
            )
            folder.groupID = group.id
            folder.groupChangedAt = 1_000
            return FolderImportItem(invite: invite, color: FolderColorAnnouncement(record: folder, groups: [group]), isProject: project)
        }
        func join(_ item: FolderImportItem, uses: Bool = false, everything: Bool = true) -> FolderImportJoin {
            FolderImportJoin(item: item, destination: parent.appendingPathComponent(item.name), usesExistingFiles: uses, downloadsEverything: everything)
        }
        let joins = [
            join(try item("Copy"), uses: true), join(try item("App", project: true)),
            join(try item("Refused")), join(try item("Later"), everything: false)
        ]
        ExportDaemonURLProtocol.refuse("ms-refused")
        let counter = ExportCounter()
        let failures = await device.coordinator.importFolders(joins) { counter.add($0) }

        XCTAssertEqual(failures.map(\.name), ["Refused"])
        XCTAssertEqual(counter.values, [1, 2, 3, 4])
        let saved = try await device.store.load()
        let folders = saved.folders.filter { !$0.isControlFolder }
        XCTAssertEqual(folders.map(\.name), ["Copy", "App", "Later"])
        XCTAssertEqual(folders.map(\.isSelective), [false, false, true])
        XCTAssertEqual(folders.map(\.mode), [.sendReceive, .sendReceive, .sendReceive])
        XCTAssertTrue(folders.allSatisfy { $0.groupID == group.id }, "They arrive in the exported group")
        XCTAssertTrue(saved.folderGroups.contains(group))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("Refused").path), "Nothing is left of a refused one")
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("a.txt"), encoding: .utf8), "mine")
        let rules = try String(contentsOf: parent.appendingPathComponent("App/.stignore"), encoding: .utf8)
        XCTAssertTrue(rules.contains("\n.git\n"), "A project skips this Mac's own Git data from the start")
        XCTAssertNotNil(folders[1].project)
        XCTAssertEqual(try String(contentsOf: parent.appendingPathComponent("Later/.stignore"), encoding: .utf8), "*\n")
        for name in ["copy", "app", "later"] {
            let label = ExportDaemonURLProtocol.folder("ms-\(name)")?["label"] as? String ?? ""
            XCTAssertTrue(ShareJoinProof.isPendingLabel(label), "The source gets the signed proof")
        }

        // The same file again adds nothing twice.
        let again = await device.coordinator.importFolders([joins[1]]) { _ in }
        XCTAssertEqual(again, [], "It is already in the same place")
        var elsewhere = joins[1]
        elsewhere.destination = parent.appendingPathComponent("App 2")
        let second = await device.coordinator.importFolders([elsewhere]) { _ in }
        XCTAssertEqual(second.map(\.message), ["It is already synced on this device."])
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("App 2").path))
        // Files that appeared since the sheet looked are never merged unasked.
        let late = join(try item("Late"))
        try FileManager.default.createDirectory(at: late.destination!, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: late.destination!.appendingPathComponent("b.txt"))
        let refused = await device.coordinator.importFolders([late]) { _ in }
        XCTAssertEqual(refused.count, 1)
        let final = try await device.store.load()
        XCTAssertEqual(final.folders.filter { !$0.isControlFolder }.count, 3)
        XCTAssertEqual(final.pendingShareOperations.count, 0)
    }

    // MARK: Layout

    /// Pictures stay in the test scratch directory.
    func testSheetsRender() throws {
        let parent = TestScratch.makeDirectory()
        try FileManager.default.createDirectory(at: parent.appendingPathComponent("Notes"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: parent.appendingPathComponent("Notes/a.txt"))
        let folders = [folder("PandaVJ", group: nil), folder("Notes", group: nil, mode: .sendReceive), folder("Films", group: nil, mode: .receiveOnly)]
        let request = try XCTUnwrap(FolderExportRequest(name: "Parking", folders: folders))
        let controller = MockSyncthingController()
        let failure: (FolderExportRequest, SharePermission, String) async throws -> SyncViewModel.ExportedFolders = { _, _, _ in throw FolderExportError.failed }
        let export = FolderExportView(request: request, controller: controller, shares: [], onExport: failure, onClose: {})
        let done = FolderExportView(
            request: request, controller: controller, shares: [],
            exported: .init(data: Data(), count: 2, expiresAt: Date().addingTimeInterval(2_592_000),
                            skipped: [FolderBatchFailure(name: "Films", message: "Receive Only here. Export it from the device that sends it.")],
                            temporaryURL: parent.appendingPathComponent("Parking.mississipeer")),
            onExport: failure, onClose: {}
        )
        let importing = FolderFileImportView(
            request: FolderFileRequest(url: parent), synced: [folder("PandaVJ", group: nil)], file: try file(["PandaVJ", "Notes", "Films"]),
            parent: parent, onImport: { _, _ in }, onClose: {}
        )
        let output = TestScratch.root.appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, view) in [("export", AnyView(export)), ("exported", AnyView(done)), ("import", AnyView(importing))] {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            XCTAssertGreaterThan(host.frame.height, 500, name)
            let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            try picture.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("folder-file-\(name).png"))
        }
    }
    #endif
}

private final class ExportCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []
    var values: [Int] { lock.withLock { stored } }
    func add(_ value: Int) { lock.withLock { stored.append(value) } }
}

private actor RunningExportService: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .running }
    func setEnabled(_ enabled: Bool) async throws {}
    func runtime() async throws -> SyncthingRuntimeInfo {
        SyncthingRuntimeInfo(apiBaseURL: URL(string: "http://127.0.0.1:18391")!, apiKey: "export-test", processIdentifier: nil,
                             version: "v2.1.2", startedAt: Date(), syncPort: nil)
    }
    func openApprovalSettings() async {}
}

/// Remembers folders, devices and ignore patterns like an engine.
private final class ExportDaemonURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var folders: [String: [String: Any]] = [:]
    private static var devices: [String: [String: Any]] = [:]
    private static var ignores: [String: [String]] = [:]
    private static var refused = Set<String>()

    static func reset() { lock.withLock { folders = [:]; devices = [:]; ignores = [:]; refused = [] } }
    static func refuse(_ id: String) { lock.withLock { _ = refused.insert(id) } }
    static func folder(_ id: String) -> [String: Any]? { lock.withLock { folders[id] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        var sent = request.httpBody ?? Data()
        if sent.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { sent.append(buffer, count: count) }
        }
        let object = (try? JSONSerialization.jsonObject(with: sent)) as? [String: Any] ?? [:]
        let folderID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "folder" }?.value ?? ""
        var status = 200
        var body: Any = [String: Any]()
        Self.lock.withLock {
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/rest/system/status"): body = ["myID": "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"]
            case ("GET", "/rest/system/version"): body = ["version": "v2.1.2"]
            case ("GET", "/rest/system/connections"): body = ["connections": [String: Any]()]
            case ("GET", "/rest/cluster/pending/devices"), ("GET", "/rest/cluster/pending/folders"): break
            case ("GET", "/rest/config/devices"): body = Array(Self.devices.values)
            case ("GET", "/rest/config/folders"): body = Array(Self.folders.values)
            case ("PUT", let path) where path.hasPrefix("/rest/config/folders/"):
                let id = object["id"] as? String ?? ""
                if Self.refused.contains(id) { status = 500 } else { Self.folders[id] = object }
            case ("PUT", let path) where path.hasPrefix("/rest/config/devices/"): Self.devices[object["deviceID"] as? String ?? ""] = object
            case ("DELETE", let path) where path.hasPrefix("/rest/config/folders/"): Self.folders[url.lastPathComponent] = nil
            case ("GET", "/rest/db/ignores"): body = ["ignore": Self.ignores[folderID] ?? []]
            case ("POST", "/rest/db/ignores"):
                Self.ignores[folderID] = object["ignore"] as? [String]
                body = object
            case ("POST", "/rest/db/scan"), ("PATCH", _): break
            default: status = 503
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
}
