import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// The folder-row progress phases (DEC-0038).
final class SyncFolderActivityTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ type: String, _ data: [String: SyncthingJSONValue], id: Int = 1) -> SyncthingEventDTO {
        SyncthingEventDTO(id: id, globalID: nil, type: type, time: date, data: .object(data))
    }

    func testScanProgressFillsIndexingAndClearsWhenTheScanEnds() {
        var tracker = SyncFolderActivityTracker()
        XCTAssertEqual(tracker.activity(folder: "f", state: "scanning", isPaused: false, globalItems: 10, needBytes: 0), .indexing(fraction: nil))
        let scanned = tracker.note([event("FolderScanProgress", ["folder": .string("f"), "current": .number(25), "total": .number(100)])])
        XCTAssertEqual(scanned, ["f"])
        XCTAssertEqual(tracker.scanFraction(for: "f"), 0.25)
        XCTAssertEqual(tracker.activity(folder: "f", state: "scanning", isPaused: false, globalItems: 10, needBytes: 0), .indexing(fraction: 0.25))
        tracker.finishRefresh()
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 10, needBytes: 0), .idle)
        XCTAssertNil(tracker.scanFraction(for: "f"))
    }

    func testFileListArrivingWhileItGrowsAndNotForASingleEdit() {
        var tracker = SyncFolderActivityTracker()
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 100, needBytes: 0), .idle)
        tracker.finishRefresh()
        // A peer edits one file: one batch, no growth. The row stays quiet.
        tracker.note([event("RemoteIndexUpdated", ["folder": .string("f"), "items": .number(1)])])
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 100, needBytes: 0), .idle)
        tracker.finishRefresh()
        // A large join: the list grows, then batches keep coming.
        tracker.note([event("RemoteIndexUpdated", ["folder": .string("f"), "items": .number(1000)])])
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 1100, needBytes: 0), .receivingFileList(items: 1100))
        tracker.finishRefresh()
        tracker.note([event("RemoteIndexUpdated", ["folder": .string("f"), "items": .number(1000)])])
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 1100, needBytes: 0), .receivingFileList(items: 1100))
        tracker.finishRefresh()
        // No batch and no growth since: the list is complete.
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 1100, needBytes: 0), .idle)
    }

    func testDownloadProgressCountsFromTheStartOfEachRun() {
        var tracker = SyncFolderActivityTracker()
        _ = tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 5, needBytes: 0)
        XCTAssertEqual(tracker.activity(folder: "f", state: "syncing", isPaused: false, globalItems: 5, needBytes: 400), .downloading(fraction: 0))
        XCTAssertEqual(tracker.activity(folder: "f", state: "syncing", isPaused: false, globalItems: 5, needBytes: 100), .downloading(fraction: 0.75))
        // More chosen mid-run: the base grows, it never goes backwards past 0.
        XCTAssertEqual(tracker.activity(folder: "f", state: "syncing", isPaused: false, globalItems: 5, needBytes: 800), .downloading(fraction: 0))
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 5, needBytes: 0), .idle)
        // A new run starts from 0% again.
        XCTAssertEqual(tracker.activity(folder: "f", state: "syncing", isPaused: false, globalItems: 5, needBytes: 50), .downloading(fraction: 0))
    }

    func testWaitingForADeviceOrPausedShowsNoFill() {
        var tracker = SyncFolderActivityTracker()
        // Bytes are needed but nothing is being pulled: the engine stays idle.
        XCTAssertEqual(tracker.activity(folder: "f", state: "idle", isPaused: false, globalItems: 5, needBytes: 400), .idle)
        XCTAssertEqual(tracker.activity(folder: "f", state: "syncing", isPaused: true, globalItems: 5, needBytes: 400), .idle)
    }

    func testOnlyActivityEventsSkipAFullRefresh() {
        XCTAssertEqual(SyncFolderActivityTracker.activityEventTypes, ["FolderScanProgress", "RemoteIndexUpdated"])
    }

    func testLabelsNeverInventAPercentageForTheFileList() {
        XCTAssertEqual(SyncFolderActivity.indexing(fraction: 0.426).label, "Indexing 42%")
        XCTAssertEqual(SyncFolderActivity.indexing(fraction: nil).label, "Indexing")
        XCTAssertEqual(SyncFolderActivity.downloading(fraction: 0.07).label, "Downloading 7%")
        XCTAssertTrue(SyncFolderActivity.receivingFileList(items: 12_340).label.hasPrefix("Receiving file list · "))
        XCTAssertNil(SyncFolderActivity.receivingFileList(items: 12_340).fraction)
        XCTAssertEqual(SyncFolderActivity.downloading(fraction: 1.4).fraction, 1)
        XCTAssertFalse(SyncFolderActivity.idle.isActive)
    }
}
