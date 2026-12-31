import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// Making items online only again and the per-item download states (DEC-0032).
/// The pinned-daemon behaviour is in
/// `SelectiveSyncthingIntegrationTests.testOnlineOnlyRemovalNeverDeletesOnPeersAndReselects`.
final class SelectiveOnlineOnlyTests: XCTestCase {
    // MARK: Rules

    func testOnlineOnlyInsideChosenDirectoryComesBeforeItsChoice() {
        let next = SelectiveIgnorePatterns.makingOnlineOnly(["Albums/2024/track.mp3"], selected: ["Albums"], onlineOnly: [])
        XCTAssertEqual(next.selected, ["Albums"])
        XCTAssertEqual(next.onlineOnly, ["Albums/2024/track.mp3"])
        XCTAssertEqual(SelectiveIgnorePatterns.patterns(selectedPaths: next.selected, onlineOnlyPaths: next.onlineOnly), [
            "/Albums/2024/track.mp3",
            "/Albums/2024/track.mp3/**",
            "!/Albums",
            "!/Albums/**",
            "*"
        ], "Syncthing takes the first match, so the deeper rule must come first")
    }

    func testDeepestRuleDecides() {
        let selected = ["Albums", "Albums/2024/keep.mp3"]
        let onlineOnly = ["Albums/2024"]
        XCTAssertTrue(SelectiveIgnorePatterns.isSelected("Albums/cover.jpg", selected: selected, onlineOnly: onlineOnly))
        XCTAssertFalse(SelectiveIgnorePatterns.isSelected("Albums/2024/other.mp3", selected: selected, onlineOnly: onlineOnly))
        XCTAssertTrue(SelectiveIgnorePatterns.isSelected("Albums/2024/keep.mp3", selected: selected, onlineOnly: onlineOnly))
        XCTAssertFalse(SelectiveIgnorePatterns.isSelected("Photos/a.heic", selected: selected, onlineOnly: onlineOnly))
        let patterns = SelectiveIgnorePatterns.patterns(selectedPaths: selected, onlineOnlyPaths: onlineOnly)
        XCTAssertEqual(patterns.firstIndex(of: "!/Albums/2024/keep.mp3")! < patterns.firstIndex(of: "/Albums/2024")!, true)
        XCTAssertEqual(patterns.firstIndex(of: "/Albums/2024")! < patterns.firstIndex(of: "!/Albums")!, true)
    }

    func testRemovingAWholeChoiceLeavesNoRuleAndChoosingAgainClearsNarrowerRules() {
        var state = SelectiveIgnorePatterns.makingOnlineOnly(["Photos/one.heic"], selected: ["Albums", "Photos/one.heic"], onlineOnly: [])
        XCTAssertEqual(state.selected, ["Albums"], "Online only where nothing chose it needs no rule")
        XCTAssertEqual(state.onlineOnly, [])

        state = SelectiveIgnorePatterns.makingOnlineOnly(["Albums/a", "Albums/b"], selected: state.selected, onlineOnly: state.onlineOnly)
        XCTAssertEqual(state.onlineOnly, ["Albums/a", "Albums/b"])
        state = SelectiveIgnorePatterns.choosing(["Albums"], selected: state.selected, onlineOnly: state.onlineOnly)
        XCTAssertEqual(state.selected, ["Albums"])
        XCTAssertEqual(state.onlineOnly, [], "Choosing a directory downloads everything inside it again")

        state = SelectiveIgnorePatterns.makingOnlineOnly(["Albums"], selected: ["Albums", "Albums/x/y.mp3"], onlineOnly: ["Albums/x"])
        XCTAssertEqual(state.selected, [])
        XCTAssertEqual(state.onlineOnly, [])
        XCTAssertEqual(SelectiveIgnorePatterns.patterns(selectedPaths: state.selected, onlineOnlyPaths: state.onlineOnly), ["*"])

        state = SelectiveIgnorePatterns.makingOnlineOnly(["../escape", ".stfolder", ""], selected: ["Albums"], onlineOnly: [])
        XCTAssertEqual(state.selected, ["Albums"], "Invalid paths never become rules")
        XCTAssertEqual(state.onlineOnly, [])
    }

    func testChooseAndRemoveAvailability() {
        let selected = ["Albums"], onlineOnly = ["Albums/2024"]
        XCTAssertTrue(FolderBrowserListing.canChoose("Albums", isSelective: true, selectedPaths: selected, onlineOnlyPaths: onlineOnly),
                      "A chosen directory with something online only inside can be chosen again")
        XCTAssertTrue(FolderBrowserListing.canChoose("Albums/2024/a.mp3", isSelective: true, selectedPaths: selected, onlineOnlyPaths: onlineOnly))
        XCTAssertFalse(FolderBrowserListing.canChoose("Albums/cover.jpg", isSelective: true, selectedPaths: selected, onlineOnlyPaths: onlineOnly))

        func canRemove(_ path: String, mode: SyncFolderMode = .receiveOnly, selective: Bool = true) -> Bool {
            FolderBrowserListing.canRemoveDownload(path, mode: mode, isSelective: selective, selectedPaths: selected + ["Docs/x/y.pdf"], onlineOnlyPaths: onlineOnly)
        }
        XCTAssertTrue(canRemove("Albums/cover.jpg"))
        XCTAssertTrue(canRemove("Albums/cover.jpg", mode: .sendReceive))
        XCTAssertTrue(canRemove("Docs"), "A directory with something chosen inside")
        XCTAssertFalse(canRemove("Albums/2024/a.mp3"), "Already online only")
        XCTAssertFalse(canRemove("Photos/a.heic"))
        XCTAssertFalse(canRemove("Albums/cover.jpg", mode: .sendOnly), "A folder this device sends")
        XCTAssertFalse(canRemove("Albums/cover.jpg", selective: false), "A folder that downloads everything")
        XCTAssertFalse(canRemove(""))
    }

    func testRecordsDecodeWithoutAndRoundTripOnlineOnlyFields() throws {
        let json = #"{"id":"6E1C2D1A-2B3C-4D5E-8F90-112233445566","syncthingFolderID":"abc","name":"Music","mode":"receiveOnly","isSelective":true,"selectedPaths":["Albums"]}"#
        var record = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.onlineOnlyPaths, [])
        XCTAssertEqual(record.pendingOnlineOnlyPaths, [])
        record.onlineOnlyPaths = ["Albums/2024"]
        record.pendingOnlineOnlyPaths = ["Albums/2024"]
        let round = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(round.onlineOnlyPaths, ["Albums/2024"])
        XCTAssertEqual(round.pendingOnlineOnlyPaths, ["Albums/2024"])
    }

    // MARK: Per-item states

    func testMergeShowsEachWantedItemsDownloadState() {
        let root = URL(fileURLWithPath: "/tmp/folder", isDirectory: true)
        var arriving = RemoteFolderEntry(relativePath: "Albums/a.mp3", name: "a.mp3", isDirectory: false, byteCount: 1)
        arriving.transfer = .downloading
        var waiting = RemoteFolderEntry(relativePath: "Albums/b.mp3", name: "b.mp3", isDirectory: false, byteCount: 1)
        waiting.transfer = .waitingForDevice
        var queued = RemoteFolderEntry(relativePath: "Albums/c.mp3", name: "c.mp3", isDirectory: false, byteCount: 1)
        queued.transfer = .queued
        let unknown = RemoteFolderEntry(relativePath: "Albums/d.mp3", name: "d.mp3", isDirectory: false, byteCount: 1)
        var removed = RemoteFolderEntry(relativePath: "Albums/e.mp3", name: "e.mp3", isDirectory: false, byteCount: 1)
        removed.transfer = .downloading
        let merged = FolderBrowserListing.merged(
            local: [], remote: [arriving, waiting, queued, unknown, removed],
            directory: root.appendingPathComponent("Albums"), isSelective: true,
            selectedPaths: ["Albums"], onlineOnlyPaths: ["Albums/e.mp3"]
        )
        let byName = Dictionary(uniqueKeysWithValues: merged.map { ($0.name, $0.availability) })
        XCTAssertEqual(byName["a.mp3"], .downloading)
        XCTAssertEqual(byName["b.mp3"], .waitingForDevice)
        XCTAssertEqual(byName["c.mp3"], .queued)
        XCTAssertEqual(byName["d.mp3"], .queued, "A wanted item with no transfer information waits its turn")
        XCTAssertEqual(byName["e.mp3"], .onlineOnly, "An online-only rule wins over transfer information")

        let parent = FolderBrowserListing.merged(
            local: [], remote: [RemoteFolderEntry(relativePath: "Docs", name: "Docs", isDirectory: true, byteCount: 0)],
            directory: root, isSelective: true, selectedPaths: ["Docs/x.pdf"]
        )
        XCTAssertEqual(parent.first?.availability, .queued, "A directory with something chosen inside is wanted")
        XCTAssertEqual(FolderItemAvailability.allRanked, FolderItemAvailability.allRanked.sorted { $0.rank < $1.rank })
    }

    // MARK: Removal safety

    private let me = "MYDEVICE-AAAAAAA"
    private let peer = "PEERDEV-BBBBBBB"

    private func file(size: Int64 = 5, modified: Date = Date(timeIntervalSince1970: 1_000)) -> SelectiveEviction.LocalFile {
        SelectiveEviction.LocalFile(
            relativePath: "Albums/a.mp3",
            url: URL(fileURLWithPath: "/tmp/folder/Albums/a.mp3"),
            fingerprint: .init(byteCount: size, modifiedAt: modified, fileNumber: 1)
        )
    }

    private func record(version: [String] = ["PEERDEV:3"], size: Int64 = 5, modified: Date = Date(timeIntervalSince1970: 1_000),
                        deleted: Bool? = nil, ignored: Bool? = nil, invalid: Bool? = nil) -> SyncthingFileRecordDTO {
        SyncthingFileRecordDTO(name: "Albums/a.mp3", type: "FILE_INFO_TYPE_FILE", size: size, modified: modified,
                               deleted: deleted, ignored: ignored, invalid: invalid, version: version)
    }

    private func info(local: SyncthingFileRecordDTO?, global: SyncthingFileRecordDTO?, holders: [String]) -> SyncthingFileDTO {
        SyncthingFileDTO(availability: holders.map { SyncthingFileAvailabilityDTO(id: $0) }, global: global, local: local)
    }

    func testOnlyTheSourceCountsAsAHolder() {
        let both = info(local: record(), global: record(), holders: [peer, "OTHERRE-CCCCCCC"])
        XCTAssertEqual(SelectiveEviction.problem(with: file(), info: both, localDeviceID: me, trustedHolders: ["SOURCEX-DDDDDDD"]),
                       .notOnAnotherDevice("a.mp3"), "Other holders may only keep it online only themselves")
        XCTAssertNil(SelectiveEviction.problem(with: file(), info: both, localDeviceID: me, trustedHolders: ["OTHERRE-CCCCCCC"]))
    }

    func testRemovalNeedsTheAgreedVersionHereAndOnAnotherDevice() {
        XCTAssertNil(SelectiveEviction.problem(with: file(), info: info(local: record(), global: record(), holders: [me, peer]), localDeviceID: me, trustedHolders: [peer]))
        XCTAssertNil(SelectiveEviction.problem(
            with: file(), info: info(local: record(version: ["B:1", "A:2"]), global: record(version: ["A:2", "B:1"]), holders: [peer]),
            localDeviceID: me, trustedHolders: [peer]), "Version counters compare as a set")

        XCTAssertEqual(SelectiveEviction.problem(with: file(), info: info(local: record(), global: record(), holders: [me]), localDeviceID: me, trustedHolders: [peer]),
                       .notOnAnotherDevice("a.mp3"), "Only this device has it")
        XCTAssertEqual(SelectiveEviction.problem(with: file(), info: info(local: record(), global: nil, holders: [peer]), localDeviceID: me, trustedHolders: [peer]),
                       .notOnAnotherDevice("a.mp3"))
        XCTAssertEqual(SelectiveEviction.problem(with: file(), info: info(local: record(), global: record(deleted: true), holders: [peer]), localDeviceID: me, trustedHolders: [peer]),
                       .notOnAnotherDevice("a.mp3"), "Deleted everywhere else")
        var temporary = info(local: record(), global: record(), holders: [])
        temporary.availability = [SyncthingFileAvailabilityDTO(id: peer, fromTemporary: true)]
        XCTAssertEqual(SelectiveEviction.problem(with: file(), info: temporary, localDeviceID: me, trustedHolders: [peer]), .notOnAnotherDevice("a.mp3"),
                       "A peer that only has a partial copy does not count")
    }

    func testRemovalRefusesUnsyncedOrUnscannedChanges() {
        func problem(_ local: SyncthingFileRecordDTO?, _ file: SelectiveEviction.LocalFile? = nil) -> SelectiveEvictionError? {
            SelectiveEviction.problem(with: file ?? self.file(), info: info(local: local, global: record(), holders: [peer]), localDeviceID: me, trustedHolders: [peer])
        }
        XCTAssertEqual(problem(record(version: ["MYDEVIC:1", "PEERDEV:3"])), .unsyncedChanges("a.mp3"), "A local edit not yet synced")
        XCTAssertEqual(problem(record(version: ["PEERDEV:2"])), .unsyncedChanges("a.mp3"), "An older copy still updating")
        XCTAssertEqual(problem(nil), .unsyncedChanges("a.mp3"), "Not scanned yet")
        XCTAssertEqual(problem(record(ignored: true)), .unsyncedChanges("a.mp3"), "A local file that never synced")
        XCTAssertEqual(problem(record(invalid: true)), .unsyncedChanges("a.mp3"), "A receive-only local change")
        XCTAssertEqual(problem(record(), file(size: 6)), .unsyncedChanges("a.mp3"), "Edited on disk since the last scan")
        XCTAssertEqual(problem(record(), file(modified: Date(timeIntervalSince1970: 1_005))), .unsyncedChanges("a.mp3"))
    }

    func testOnlyAnIgnoredLiveRecordConfirmsTheRemoval() {
        XCTAssertTrue(SelectiveEviction.isRecordedAsIgnored(info(local: record(ignored: true, invalid: true), global: record(), holders: [peer])))
        XCTAssertFalse(SelectiveEviction.isRecordedAsIgnored(info(local: record(), global: record(), holders: [peer])))
        XCTAssertFalse(SelectiveEviction.isRecordedAsIgnored(info(local: record(deleted: true, ignored: true), global: record(), holders: [peer])),
                       "A deletion record must never be taken as confirmation")
        XCTAssertFalse(SelectiveEviction.isRecordedAsIgnored(info(local: nil, global: record(), holders: [peer])))
    }

    func testLocalFilesSkipHiddenAndLinksAndRemovalKeepsChangedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("online-only-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let albums = root.appendingPathComponent("Albums/2024", isDirectory: true)
        try FileManager.default.createDirectory(at: albums, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: albums.appendingPathComponent("a.mp3"))
        try Data("b".utf8).write(to: albums.appendingPathComponent("b.mp3"))
        try Data("tmp".utf8).write(to: albums.appendingPathComponent(".syncthing.c.mp3.tmp"))
        try Data("outside".utf8).write(to: root.appendingPathComponent("outside.txt"))
        try FileManager.default.createSymbolicLink(at: albums.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("outside.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Albums/empty"), withIntermediateDirectories: true)

        let files = try SelectiveEviction.localFiles(under: ["Albums", "Albums/2024/a.mp3", "missing"], root: root)
        XCTAssertEqual(Set(files.map(\.relativePath)), ["Albums/2024/a.mp3", "Albums/2024/b.mp3"],
                       "Hidden temporary files and links are never touched, and a path is listed once")

        // b.mp3 changes after the check: it must be kept.
        try Data("b, edited".utf8).write(to: albums.appendingPathComponent("b.mp3"))
        let changed = SelectiveEviction.removeUnchanged(files)
        XCTAssertEqual(changed, ["Albums/2024/b.mp3"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: albums.appendingPathComponent("a.mp3").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: albums.appendingPathComponent("b.mp3").path))

        SelectiveEviction.removeEmptyDirectories(under: ["Albums"], root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Albums/empty").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: albums.path), "A directory that still holds files stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside.txt").path))
        SelectiveEviction.removeEmptyDirectories(under: [""], root: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path), "The folder root is never removed")
    }

    func testFailuresReadAsPlainSentences() {
        XCTAssertEqual(SelectiveEvictionError.notOnAnotherDevice("a.mp3").errorDescription,
                       "“a.mp3” can be removed only while a device that keeps this whole folder is connected and has it, so its download was kept.")
        XCTAssertEqual(SelectiveEvictionError.changedDuringRemoval(2).errorDescription,
                       "2 files changed while they were being removed, so they were kept.")
    }
}

private extension FolderItemAvailability {
    static let allRanked: [FolderItemAvailability] = [.local, .downloading, .queued, .waitingForDevice, .onlineOnly]
}
