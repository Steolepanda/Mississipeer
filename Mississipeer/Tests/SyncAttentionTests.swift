import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// Unplugged drives (DEC-0054), recent changes (DEC-0057) and notifications (DEC-0058).
final class SyncAttentionTests: XCTestCase {
    private func folder(_ name: String = "Music", _ change: (inout SyncFolder) -> Void = { _ in }) -> SyncFolder {
        var folder = SyncFolder(
            id: UUID(), syncthingFolderID: "id-\(name)", libraryID: nil, name: name,
            localURL: URL(fileURLWithPath: "/Users/me/\(name)", isDirectory: true), mode: .sendReceive, health: .healthy,
            progress: 1, totalBytes: 10, totalItems: 1, sharedWithDeviceIDs: [], conflictCount: 0,
            isPaused: false, isRemoteOnly: false, lastUpdatedAt: nil
        )
        change(&folder)
        return folder
    }

    private func snapshot(_ folders: [SyncFolder], offers: [PendingFolder] = []) -> SyncSnapshot {
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = folders
        snapshot.pendingFolders = offers
        return snapshot
    }

    // MARK: Drives

    func testDriveConnection() {
        XCTAssertTrue(DriveConnection.isDisconnected(URL(fileURLWithPath: "/Volumes/No Such Drive \(UUID())/Films")))
        XCTAssertFalse(DriveConnection.isDisconnected(URL(fileURLWithPath: "/Users/nobody/Films")))
        XCTAssertFalse(DriveConnection.isDisconnected(FileManager.default.temporaryDirectory))
        XCTAssertFalse(DriveConnection.isDisconnected(nil))
        XCTAssertFalse(DriveConnection.isMountPoint("/Users"), "An ordinary directory")
        XCTAssertEqual(DriveConnection.volumePath(of: URL(fileURLWithPath: "/Volumes/SD CARD/a/b")), "/Volumes/SD CARD")
    }

    @MainActor func testAnUnpluggedDriveNeedsNoAttention() {
        let card = folder("Card") { $0.health = .unavailable("Not mounted"); $0.isDriveDisconnected = true; $0.progress = 0 }
        let missing = folder("Films") { $0.health = .unavailable("Not mounted") }
        XCTAssertFalse(card.needsAttention)
        XCTAssertTrue(missing.needsAttention)
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot([card, folder()])), "Up to date · 1 on drives that are not connected")
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot([card, missing])), "1 folder needs attention · 1 on drives that are not connected")
        XCTAssertEqual(SyncStatusReducer.reduce(folders: [card, folder()], devices: []), .ready)
    }

    // MARK: Recent changes

    private func event(_ type: String, _ path: String, action: String = "modified", by: String = "AAAAAAA",
                       kind: String = "file", folder: String = "id-Music", at: TimeInterval = 100) throws -> SyncthingEventDTO {
        let json: [String: Any] = [
            "id": 1, "type": type, "time": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at)),
            "data": ["action": action, "folder": folder, "folderID": folder, "label": "x", "modifiedBy": by, "path": path, "type": kind]
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SyncthingEventDTO.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testChangesNameTheDeviceAndLeaveOutTheRest() throws {
        let changes = try SyncChange.changes(
            in: [
                event("RemoteChangeDetected", "a/Song.mp3"),
                event("RemoteChangeDetected", "Old.mp3", action: "deleted"),
                event("RemoteChangeDetected", "x", by: "ZZZZZZZ"),
                event("LocalChangeDetected", "Mine.txt", by: "LLLLLLL"),
                event("RemoteChangeDetected", "a", kind: "dir"),
                event("RemoteChangeDetected", "secret", folder: "mississipeer-control-1"),
                event("ItemFinished", "b")
            ],
            folderIDs: ["id-Music"], localDeviceID: "LLLLLLL-1234567", deviceNames: ["AAAAAAA": "Air"]
        )
        XCTAssertEqual(changes.map(\.summary), ["Received from Air", "Deleted by Air", "Received from another device", "Changed on this Mac"])
        XCTAssertEqual(changes[0].name, "Song.mp3")
    }

    func testChangesOfAHiddenFolderDoNotShow() {
        let secret = folder("Secret") { $0.isPrivate = true }
        let changes = ["id-Secret", "id-Music", "id-Removed"].map {
            SyncChange(syncthingFolderID: $0, path: "f", kind: .updated, deviceName: nil, at: Date())
        }
        let locked = snapshot([folder(), secret]).hidingPrivateFolders()
        XCTAssertEqual(SyncChange.visible(changes, in: locked).map(\.syncthingFolderID), ["id-Music"])
    }

    func testTheLogDropsRepeatsStaysShortAndComesBackAfterARestart() throws {
        let directory = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("recent-changes.json")
        var log = SyncChangeLog(fileURL: file)
        let changes = (0..<600).map {
            SyncChange(syncthingFolderID: "f", path: "\($0)", kind: .updated, deviceName: "Air", at: Date(timeIntervalSince1970: Double($0)))
        }
        XCTAssertTrue(log.add(changes))
        XCTAssertFalse(log.add(Array(changes.suffix(10))))
        XCTAssertEqual(log.changes.count, SyncChangeLog.capacity)
        XCTAssertEqual(log.changes.first?.path, "599")
        log.save()
        XCTAssertEqual(SyncChangeLog(fileURL: file).changes, log.changes)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testManyAlikeChangesBecomeOneRow() {
        func change(_ path: String, _ device: String?) -> SyncChange {
            SyncChange(syncthingFolderID: "f", path: path, kind: .updated, deviceName: device, at: Date())
        }
        let changes = (0..<5).map { change("\($0)", "Air") } + [change("x", nil), change("y", nil)]
        XCTAssertEqual(SyncChangeGroup.groups(changes).map(\.changes.count), [5, 1, 1])
    }

    // MARK: Notifications

    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testANewConflictIsToldOnceAndNotAgainAfterARestart() {
        var folder = folder()
        var rules = SyncNotificationRules(knownConflicts: [:], now: start)
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start), [])
        folder.conflictCount = 2
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start).map(\.kind), [.conflict])
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start), [])
        // Counting starts at zero again in the next launch.
        var next = SyncNotificationRules(knownConflicts: rules.knownConflicts, now: start)
        folder.conflictCount = 0
        XCTAssertEqual(next.evaluate(snapshot([folder]), now: start), [])
        folder.conflictCount = 2
        XCTAssertEqual(next.evaluate(snapshot([folder]), now: start), [])
        folder.conflictCount = 0
        _ = next.evaluate(snapshot([folder]), now: start)
        folder.conflictCount = 1
        XCTAssertEqual(next.evaluate(snapshot([folder]), now: start).map(\.kind), [.conflict], "Solved, then a new one")
    }

    func testTheFirstRunOnlyNotesConflictsThatAreAlreadyThere() {
        var rules = SyncNotificationRules(knownConflicts: nil, now: start)
        let old = folder { $0.conflictCount = 21 }
        XCTAssertEqual(rules.evaluate(snapshot([old]), now: start), [])
        XCTAssertEqual(rules.knownConflicts[old.id.uuidString], 21)
    }

    func testAProblemIsToldAfterAMinuteAndOnlyOnce() {
        var folder = folder()
        var rules = SyncNotificationRules(knownConflicts: [:], now: start)
        _ = rules.evaluate(snapshot([folder]), now: start)
        folder.health = .needsAttention("No space left")
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start), [])
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start + 61).map(\.kind), [.problem])
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start + 200), [])
    }

    func testNoProblemForAnUnpluggedDriveAPausedDeviceOrWhatWasWrongAtLaunch() {
        var rules = SyncNotificationRules(knownConflicts: [:], now: start)
        let broken = folder("Broken") { $0.health = .needsAttention("Broken") }
        var card = folder("Card"), other = folder("Other")
        _ = rules.evaluate(snapshot([broken, card, other]), now: start)
        card.health = .unavailable("Not mounted")
        card.isDriveDisconnected = true
        other.health = .needsAttention("Air paused sync")
        var later = snapshot([broken, card, other])
        later.devices = [PairedDevice(id: UUID(), name: "Air", role: .player, platform: .macOS, capabilities: [],
                                      trustState: .trusted, connectionState: .paused, hostedBytes: 0)]
        for time in [start + 1, start + 100] { XCTAssertEqual(rules.evaluate(later, now: time), []) }
    }

    func testOffersAndLargeDownloads() {
        var folder = folder()
        var rules = SyncNotificationRules(knownConflicts: [:], now: start)
        _ = rules.evaluate(snapshot([folder]), now: start)
        let offer = PendingFolder(syncthingFolderID: "new", name: "Films", offeredBySyncthingDeviceID: "X", offeredAt: nil)
        XCTAssertEqual(rules.evaluate(snapshot([folder], offers: [offer]), now: start).map(\.title), ["Another device offers a folder"], "The name may be private on the other device")
        XCTAssertEqual(rules.evaluate(snapshot([folder], offers: [offer]), now: start), [])

        folder.needBytes = 2_000_000_000
        folder.activity = .downloading(fraction: 0.1)
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start), [])
        folder.needBytes = 0
        folder.activity = .idle
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start).map(\.kind), [.download])
        folder.needBytes = 1_000
        folder.activity = .downloading(fraction: 0.1)
        _ = rules.evaluate(snapshot([folder]), now: start)
        folder.needBytes = 0
        XCTAssertEqual(rules.evaluate(snapshot([folder]), now: start), [], "A small one is not worth it")
    }

    func testAPrivateFolderIsNeverNamed() {
        var rules = SyncNotificationRules(knownConflicts: [:], now: start)
        var secret = folder("Secret") { $0.isPrivate = true }
        _ = rules.evaluate(snapshot([secret]), now: start)
        secret.conflictCount = 1
        secret.health = .needsAttention("Broken")
        for time in [start, start + 100] { XCTAssertEqual(rules.evaluate(snapshot([secret]), now: time), []) }
    }

    #if os(macOS)
    /// What the menu bar, the Dock icon and notifications are given, while the
    /// window's private mode is unlocked.
    @MainActor func testNothingPrivateLeavesTheWindowWhileUnlocked() async throws {
        let lock = PrivateModeLock(authenticator: AlwaysYes(), observesSystemLock: false)
        try await lock.unlock()
        let secret = folder("Secret") {
            $0.isPrivate = true; $0.conflictCount = 3; $0.health = .needsAttention("Broken"); $0.needBytes = 5
        }
        let container = AppContainer(syncEngine: OneSnapshot(value: snapshot([folder(), secret])), privateMode: lock)
        let inWindow = await container.syncEngine.snapshot()
        XCTAssertTrue(inWindow.hasPrivateFolders, "The window itself is unlocked")

        let outside = await container.alwaysLockedSyncEngine.snapshot()
        var updates = await container.alwaysLockedSyncEngine.updates().makeAsyncIterator()
        let streamed = await updates.next()
        for seen in [outside, try XCTUnwrap(streamed)] {
            XCTAssertEqual(seen.folders.map(\.name), ["Music"])
            XCTAssertEqual(SyncNotificationRules.nameableFolders(seen), Set(seen.folders.map(\.id)))
            XCTAssertEqual(SyncViewModel.statusSummary(for: seen), "Up to date")
            let label = DockIconStatus.make(snapshot: seen, engineDownFor: 0, isSending: false, mountedVolumes: []).label
            XCTAssertFalse(label.contains("Secret"))
            let change = SyncChange(syncthingFolderID: "id-Secret", path: "diary.txt", kind: .updated, deviceName: nil, at: Date())
            XCTAssertEqual(SyncChange.visible([change], in: seen), [])
        }
        XCTAssertFalse(SyncNotificationRules.nameableFolders(inWindow).contains(secret.id))
    }

    /// The last reference went away while an event was being delivered.
    func testAFileMonitorCanGoAwayWhileFilesChange() throws {
        let directory = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for round in 0..<30 {
            let monitor = FSEventsLibraryFileMonitor()
            monitor.setChangeHandler { _ in }
            monitor.update(roots: [UUID(): directory])
            for file in 0..<20 { try Data([1]).write(to: directory.appendingPathComponent("\(round)-\(file)")) }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    func testWindowLinks() throws {
        let id = UUID()
        for link in [MainWindowLink.folders, .recentChanges, .settings, .folder(id, conflicts: true), .folder(id, conflicts: false)] {
            XCTAssertEqual(MainWindowLink(link.url), link)
        }
        XCTAssertNil(MainWindowLink(try XCTUnwrap(URL(string: "mississipeer://share?x=1"))), "Share links stay what they were")
        XCTAssertNil(MainWindowLink(try XCTUnwrap(URL(string: "mississipeer://folder/nope"))))
    }
    #endif
}

#if os(macOS)
private struct AlwaysYes: DeviceOwnerAuthenticating {
    func canAuthenticate() -> Bool { true }
    func authenticate(reason: String) async throws {}
}

private actor OneSnapshot: SyncEngineProtocol {
    let value: SyncSnapshot
    init(value: SyncSnapshot) { self.value = value }
    func status() async -> SyncStatus { .ready }
    func snapshot() async -> SyncSnapshot { value }
    func synchronize() async throws {}
    func updates() async -> AsyncStream<SyncSnapshot> {
        AsyncStream { $0.yield(value) }
    }
}
#endif
