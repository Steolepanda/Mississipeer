import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// What the Dock icon shows (DEC-0052).
final class DockIconTests: XCTestCase {
    private func folder(
        _ name: String = "Music",
        health: SyncFolderHealth = .healthy,
        path: String = "/Users/me/Music",
        online: Int = 1,
        needBytes: Int64 = 0,
        activity: SyncFolderActivity = .idle,
        paused: Bool = false,
        conflicts: Int = 0
    ) -> SyncFolder {
        var folder = SyncFolder(
            id: UUID(), syncthingFolderID: name, libraryID: nil, name: name,
            localURL: URL(fileURLWithPath: path, isDirectory: true), mode: .sendReceive, health: health,
            progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: conflicts,
            isPaused: paused, isRemoteOnly: false, lastUpdatedAt: nil
        )
        folder.peerCounts.online = online
        folder.peerCounts.total = 2
        folder.needBytes = needBytes
        folder.activity = activity
        return folder
    }

    private func status(
        _ folders: [SyncFolder],
        state: BackgroundServiceState = .running,
        downFor: TimeInterval = 0,
        sending: Bool = false,
        volumes: Set<String> = ["/", "/Volumes/Disk"]
    ) -> DockIconStatus {
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = state
        snapshot.folders = folders
        return .make(snapshot: snapshot, engineDownFor: downFor, isSending: sending, mountedVolumes: volumes)
    }

    func testAFolderOnAnUnpluggedCardIsNotAProblem() {
        let card = folder("ARTE", health: .unavailable("Not mounted"), path: "/Volumes/SD CARD/ARTE", online: 0)
        XCTAssertEqual(status([card, folder()]), .upToDate)
        XCTAssertEqual(status([card]), .waiting("Waiting for a drive"))
    }

    func testAMissingFolderOnAConnectedDriveIsAProblem() {
        for path in ["/Volumes/Disk/Films", "/Users/me/Films"] {
            XCTAssertEqual(
                status([folder("Films", health: .unavailable("Not mounted"), path: path), folder()]),
                .problem("Films: the folder is missing"), path
            )
        }
    }

    func testAFolderErrorIsAProblemEvenWhileOthersSync() {
        let broken = folder("Work", health: .needsAttention("No space left"))
        let busy = folder(needBytes: 10, activity: .downloading(fraction: 0.5))
        XCTAssertEqual(status([busy, broken]), .problem("Work: No space left"))
    }

    func testTwoVersionsOfAFileKeepTheIconGreen() {
        XCTAssertEqual(status([folder(conflicts: 3)]), .upToDate)
    }

    func testADeviceTheOwnerPausedIsNotAProblem() {
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = [folder(health: .needsAttention("Air paused sync"), online: 0)]
        snapshot.devices = [PairedDevice(
            id: UUID(), name: "Air", role: .fullLibrary, platform: .macOS, capabilities: [], trustState: .trusted,
            connectionState: .paused, hostedBytes: 0
        )]
        XCTAssertEqual(
            DockIconStatus.make(snapshot: snapshot, engineDownFor: 0, isSending: false, mountedVolumes: ["/"]),
            .waiting("No devices online")
        )
    }

    func testNoDeviceOnlineOrPausedIsGrayNotRed() {
        XCTAssertEqual(status([folder(health: .waitingForDevice("Air"), online: 0)]), .waiting("No devices online"))
        XCTAssertEqual(status([folder(health: .paused, paused: true)]), .waiting("Paused"))
        XCTAssertEqual(status([]), .waiting("No folders yet"))
        XCTAssertEqual(
            status([folder(), folder("Films", health: .waitingForDevice("Air"), online: 0, needBytes: 5)]),
            .waiting("Films: waiting for a device")
        )
    }

    func testOneSleepingDeviceKeepsTheIconGreen() {
        XCTAssertEqual(status([folder(health: .waitingForDevice("Air"), online: 1)]), .upToDate)
    }

    func testAStoppedEngineIsAProblemOnlyAfterAMinute() {
        XCTAssertEqual(status([folder()], state: .starting, downFor: 60), .waiting("Starting sync"))
        XCTAssertEqual(status([folder()], state: .starting, downFor: 61), .problem("The sync engine is not running"))
    }

    func testProgressIsWeightedBySizeAndSendingHasNone() {
        // 100 of 400 left, and 900 of 1,000 left: 400 of 1,400 are done.
        let folders = [
            folder("a", needBytes: 100, activity: .downloading(fraction: 0.75)),
            folder("b", needBytes: 900, activity: .downloading(fraction: 0.1))
        ]
        guard case let .syncing(progress?) = status(folders) else { return XCTFail("Not syncing") }
        XCTAssertEqual(progress, 400.0 / 1_400, accuracy: 0.001)
        XCTAssertEqual(status([folder()], sending: true), .syncing(progress: nil))
        XCTAssertEqual(status([folder(activity: .indexing(fraction: nil))]), .upToDate, "A regular rescan stays quiet")
    }

    private func totals(_ devices: [String: (Int64, Int64)], _ seconds: TimeInterval) -> TransferTotals {
        TransferTotals(
            devices: devices.mapValues { .init(received: $0.0, sent: $0.1) },
            at: Date(timeIntervalSince1970: seconds)
        )
    }

    func testSpeedsComeFromTheDifferenceForEachDevice() {
        var history = TransferRateHistory()
        history.add(totals(["a": (1_000, 0), "b": (5_000, 0)], 0))
        XCTAssertTrue(history.rates.isEmpty, "Totals since connecting are not a speed")
        history.add(totals(["a": (3_000, 400), "b": (5_000, 0)], 2))
        XCTAssertEqual(history.current, TransferRate(download: 1_000, upload: 200))
        // b left, c is new, a started again: none of them is a jump.
        history.add(totals(["a": (10, 0), "c": (9_000_000, 0)], 4))
        XCTAssertEqual(history.current, TransferRate())
        history.add(nil)
        history.add(totals(["a": (9_000_000, 0)], 8))
        XCTAssertEqual(history.current, TransferRate(), "A restarted engine is not a jump either")
    }

    func testHistoryKeepsOneMinuteAndSendingNeedsMoreThanABurst() {
        var history = TransferRateHistory()
        for index in 0 ... 100 { history.add(totals(["a": (0, 0)], Double(index) * 2)) }
        XCTAssertEqual(history.rates.count, TransferRateHistory.capacity)
        history.add(totals(["a": (0, 200_000)], 202))
        XCTAssertFalse(history.isSending)
        for index in 1 ... 3 { history.add(totals(["a": (0, 200_000 + Int64(index) * 1_000_000)], 202 + Double(index) * 2)) }
        XCTAssertTrue(history.isSending)
        XCTAssertEqual(history.peak, 500_000)
    }

    #if os(macOS)
    @MainActor
    func testTheNormalIconIsTheDefaultAndTheChoiceIsKept() throws {
        let suite = "dock-icon-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DockIconController(defaults: defaults)
        XCTAssertEqual(controller.mode, .normal)
        XCTAssertNil(controller.menu())
        controller.mode = .activity
        XCTAssertEqual(DockIconController(defaults: defaults).mode, .activity)
    }

    @MainActor
    func testEachStateHasItsOwnPicture() throws {
        let pictures = try [DockIconStatus.upToDate, .syncing(progress: 0.5), .syncing(progress: nil), .waiting(""), .problem("")].map { status in
            let image = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
                DockIconArtwork.draw(DockIconFrame(status: status, history: nil), in: rect)
                return true
            }
            return try XCTUnwrap(image.tiffRepresentation)
        }
        XCTAssertEqual(Set(pictures).count, pictures.count)
    }
    #endif
}
