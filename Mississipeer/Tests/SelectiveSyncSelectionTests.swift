import Foundation
import XCTest
@testable import Mississipeer

/// Selective sync selection rules, the browser's online-only merge and the time
/// estimates (DEC-0031). The pinned-daemon behaviour of these patterns is in
/// `SelectiveSyncthingIntegrationTests.testChosenPatternsDownloadOnlyChosenItemsAndDownloadEverything`.
final class SelectiveSyncSelectionTests: XCTestCase {
    func testNothingChosenIgnoresEverything() {
        XCTAssertEqual(SelectiveIgnorePatterns.patterns(selectedPaths: []), ["*"])
    }

    func testChosenPathsAreAnchoredEscapedAndCoverDirectoryContents() {
        let patterns = SelectiveIgnorePatterns.patterns(selectedPaths: ["Albums/2024", "notes [draft]*.txt"])
        XCTAssertEqual(patterns, [
            "!/Albums/2024",
            "!/Albums/2024/**",
            "!/notes \\[draft\\]\\*.txt",
            "!/notes \\[draft\\]\\*.txt/**",
            "*"
        ])
        XCTAssertEqual(patterns.last, "*", "Negations must come before the final ignore-all")
    }

    func testSelectionOnlyGrowsAndDropsCoveredAndInvalidPaths() {
        var selected: [String] = []
        selected = SelectiveIgnorePatterns.adding(["Albums/2024/track.mp3"], to: selected)
        selected = SelectiveIgnorePatterns.adding(["Albums", "Albums/2024/track.mp3"], to: selected)
        XCTAssertEqual(selected, ["Albums"], "A chosen parent covers its children")
        selected = SelectiveIgnorePatterns.adding(["../escape", "/abs", ".stfolder", "a/.hidden", "line\nbreak", ""], to: selected)
        XCTAssertEqual(selected, ["Albums"])
        selected = SelectiveIgnorePatterns.adding(["Photos/one.heic"], to: selected)
        XCTAssertEqual(selected, ["Albums", "Photos/one.heic"])
    }

    func testIsSelectedMatchesPathsAndDescendantsOnly() {
        let selected = ["Albums", "Photos/one.heic"]
        XCTAssertTrue(SelectiveIgnorePatterns.isSelected("Albums", in: selected))
        XCTAssertTrue(SelectiveIgnorePatterns.isSelected("Albums/2024/a.mp3", in: selected))
        XCTAssertFalse(SelectiveIgnorePatterns.isSelected("Albums 2", in: selected))
        XCTAssertFalse(SelectiveIgnorePatterns.isSelected("Photos", in: selected))
        XCTAssertFalse(SelectiveIgnorePatterns.isSelected("Photos/two.heic", in: selected))
    }

    func testMergeMarksRemoteItemsOnlineOnlyOrDownloading() {
        let root = URL(fileURLWithPath: "/tmp/folder", isDirectory: true)
        let local = [FolderBrowserEntry(url: root.appendingPathComponent("here.mp3"), name: "here.mp3", isDirectory: false, byteCount: 5, modifiedAt: nil)]
        let remote = [
            RemoteFolderEntry(relativePath: "here.mp3", name: "here.mp3", isDirectory: false, byteCount: 5),
            RemoteFolderEntry(relativePath: "chosen.mp3", name: "chosen.mp3", isDirectory: false, byteCount: 7),
            RemoteFolderEntry(relativePath: "later.mp3", name: "later.mp3", isDirectory: false, byteCount: 9),
            RemoteFolderEntry(relativePath: "Albums", name: "Albums", isDirectory: true, byteCount: 0),
            RemoteFolderEntry(relativePath: ".stversions", name: ".stversions", isDirectory: true, byteCount: 0)
        ]
        let merged = FolderBrowserListing.merged(local: local, remote: remote, directory: root, isSelective: true, selectedPaths: ["chosen.mp3"])
        let byName = Dictionary(uniqueKeysWithValues: merged.map { ($0.name, $0) })
        XCTAssertEqual(merged.count, 4, "Local items are not duplicated and hidden items stay hidden")
        XCTAssertEqual(byName["here.mp3"]?.availability, .local)
        XCTAssertEqual(byName["chosen.mp3"]?.availability, .queued, "Chosen, not here, no transfer information yet")
        XCTAssertEqual(byName["later.mp3"]?.availability, .onlineOnly)
        XCTAssertEqual(byName["Albums"]?.availability, .onlineOnly)
        XCTAssertEqual(byName["Albums"]?.isDirectory, true)

        let everything = FolderBrowserListing.merged(local: local, remote: remote, directory: root, isSelective: false, selectedPaths: [])
        XCTAssertTrue(everything.filter { !$0.isLocal }.allSatisfy { $0.availability.isPending },
                      "A folder that downloads everything has nothing online only")
        XCTAssertEqual(FolderBrowserListing.merged(local: local, remote: nil, directory: root, isSelective: true, selectedPaths: []), local)
    }

    func testRelativePathAndCanChoose() {
        let root = URL(fileURLWithPath: "/tmp/folder", isDirectory: true)
        XCTAssertEqual(FolderBrowserListing.relativePath(of: root, root: root), "")
        XCTAssertEqual(FolderBrowserListing.relativePath(of: root.appendingPathComponent("a/b c.mp3"), root: root), "a/b c.mp3")
        XCTAssertTrue(FolderBrowserListing.canChoose("a/b.mp3", isSelective: true, selectedPaths: []))
        XCTAssertFalse(FolderBrowserListing.canChoose("a/b.mp3", isSelective: true, selectedPaths: ["a"]))
        XCTAssertFalse(FolderBrowserListing.canChoose("a/b.mp3", isSelective: false, selectedPaths: []))
        XCTAssertFalse(FolderBrowserListing.canChoose("", isSelective: true, selectedPaths: []))
    }

    func testTimeEstimates() {
        XCTAssertNil(TransferEstimate.text(remainingBytes: 1_000_000, bytesPerSecond: nil))
        XCTAssertNil(TransferEstimate.text(remainingBytes: 1_000_000, bytesPerSecond: 10), "A trickle gives no estimate")
        XCTAssertNil(TransferEstimate.text(remainingBytes: 0, bytesPerSecond: 1_000_000))
        XCTAssertEqual(TransferEstimate.text(remainingBytes: 10_000_000, bytesPerSecond: 1_000_000), "less than a minute")
        XCTAssertEqual(TransferEstimate.seconds(remainingBytes: 300_000_000, bytesPerSecond: 1_000_000), 300)
        XCTAssertEqual(TransferEstimate.text(remainingBytes: 300_000_000, bytesPerSecond: 1_000_000), "about 5 min")
        XCTAssertEqual(TransferEstimate.text(remainingBytes: 7_800_000_000, bytesPerSecond: 1_000_000), "about 2 hrs, 10 min")
    }

    func testSnapshotEstimatesFromRecentSpeedWhileIdle() {
        var snapshot = SyncSnapshot.disabled
        snapshot.downloadBytesPerSecond = 2_000_000
        snapshot.recentDownloadBytesPerSecond = 500_000
        XCTAssertEqual(snapshot.estimateBytesPerSecond, 2_000_000)
        snapshot.downloadBytesPerSecond = 0
        XCTAssertEqual(snapshot.estimateBytesPerSecond, 500_000, "An idle link still estimates from the last transfer")
    }

    func testOlderFolderRecordsDecodeAsNotSelective() throws {
        let json = #"{"id":"6E1C2D1A-2B3C-4D5E-8F90-112233445566","syncthingFolderID":"abc","name":"Music","mode":"receiveOnly"}"#
        let record = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: Data(json.utf8))
        XCTAssertFalse(record.isSelective)
        XCTAssertEqual(record.selectedPaths, [])

        var selective = record
        selective.isSelective = true
        selective.selectedPaths = ["Albums"]
        let round = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: JSONEncoder().encode(selective))
        XCTAssertTrue(round.isSelective)
        XCTAssertEqual(round.selectedPaths, ["Albums"])
    }
}
