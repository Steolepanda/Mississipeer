import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// DEC-0044: conflict counts off the refresh path, per-file download progress,
/// the downloads summary, sorting by creation date and Finder tags.
final class DownloadProgressAndTagsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dec0044-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Conflict counts

    func testConflictCountIsDueOnceThenWaitsForTheInterval() {
        var counts = SyncFolderConflictCounts()
        let id = UUID()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(counts.count(for: id), 0)
        XCTAssertTrue(counts.beginIfDue(id, now: start))
        XCTAssertFalse(counts.beginIfDue(id, now: start), "A count already running is not started twice")
        XCTAssertTrue(counts.finish(id, count: 3, at: start))
        XCTAssertEqual(counts.count(for: id), 3)
        XCTAssertFalse(counts.beginIfDue(id, now: start.addingTimeInterval(SyncFolderConflictCounts.recountInterval - 1)))
        XCTAssertTrue(counts.beginIfDue(id, now: start.addingTimeInterval(SyncFolderConflictCounts.recountInterval)))
        XCTAssertFalse(counts.finish(id, count: 3, at: start), "An unchanged count does not republish")
        counts.invalidate(id)
        XCTAssertTrue(counts.beginIfDue(id, now: start))
    }

    func testConflictWalkCountsConflictsAndStopsAtTheEntryLimit() throws {
        let nested = root.appendingPathComponent("a/b", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        for name in ["one.sync-conflict-20260101-000000-ABCDEFG.txt", "plain.txt"] {
            FileManager.default.createFile(atPath: nested.appendingPathComponent(name).path, contents: Data())
        }
        FileManager.default.createFile(atPath: root.appendingPathComponent("two.sync-conflict-x.jpg").path, contents: Data())
        XCTAssertEqual(SyncFolderConflictCounts.count(at: root), 2)
        XCTAssertLessThan(SyncFolderConflictCounts.count(at: root, entryLimit: 1), 2)
    }

    // MARK: Download progress events

    func testDownloadProgressEventParsesEachFileAndTheNewestEventWins() {
        let older = SyncthingEventDTO(id: 1, type: "DownloadProgress", time: Date(), data: .object([
            "folder-a": .object(["old.mov": .object(["bytesDone": .number(1), "bytesTotal": .number(10)])])
        ]))
        let newer = SyncthingEventDTO(id: 2, type: "DownloadProgress", time: Date(), data: .object([
            "folder-a": .object([
                "Movies/clip.mov": .object(["bytesDone": .number(250), "bytesTotal": .number(1_000), "pulled": .number(2)]),
                "broken": .string("no numbers")
            ]),
            "folder-b": .object([:])
        ]))
        let latest = DownloadProgressEvents.latest(in: [older, newer])
        XCTAssertEqual(latest?.keys.sorted(), ["folder-a"])
        XCTAssertEqual(latest?["folder-a"]?["Movies/clip.mov"], FileTransferProgress(bytesDone: 250, bytesTotal: 1_000))
        XCTAssertNil(latest?["folder-a"]?["old.mov"])
        XCTAssertEqual(latest?["folder-a"]?["Movies/clip.mov"]?.fraction ?? 0, 0.25, accuracy: 0.0001)

        let finished = SyncthingEventDTO(id: 3, type: "DownloadProgress", time: Date(), data: .object([:]))
        XCTAssertEqual(DownloadProgressEvents.latest(in: [newer, finished])?.isEmpty, true, "An empty event clears every file")
        XCTAssertNil(DownloadProgressEvents.latest(in: []))
    }

    @MainActor
    func testProgressModelSmoothsPerFileRatesAndKeepsTheRunBaseline() {
        let model = TransferProgressModel()
        let folder = UUID()
        let start = Date(timeIntervalSince1970: 0)
        model.apply([folder: ["a.mov": FileTransferProgress(bytesDone: 0, bytesTotal: 1_000)]], remainingBytes: 5_000, at: start)
        XCTAssertNil(model.bytesPerSecond(folderID: folder, path: "a.mov"))
        model.apply([folder: ["a.mov": FileTransferProgress(bytesDone: 500, bytesTotal: 1_000)]], remainingBytes: 4_500, at: start.addingTimeInterval(5))
        XCTAssertEqual(model.bytesPerSecond(folderID: folder, path: "a.mov") ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(model.state.baselineBytes, 5_000, "The baseline is the most that was left in this run")
        XCTAssertEqual(model.progress(folderID: folder, under: ""), nil, "Only paths inside a directory add up")
        model.apply([folder: ["Sub/b.mov": FileTransferProgress(bytesDone: 1, bytesTotal: 4)]], remainingBytes: 3, at: start.addingTimeInterval(6))
        XCTAssertNil(model.bytesPerSecond(folderID: folder, path: "a.mov"), "A finished file's rate is dropped")
        XCTAssertEqual(model.progress(folderID: folder, under: "Sub"), FileTransferProgress(bytesDone: 1, bytesTotal: 4))
        model.apply([:], remainingBytes: 0, at: start.addingTimeInterval(7))
        XCTAssertEqual(model.state.baselineBytes, 0)
    }

    func testSummaryCountsOnlyReceivingFoldersThatAreRunning() {
        func folder(_ name: String, needBytes: Int64, files: Int, paused: Bool = false, mode: SyncFolderMode = .receiveOnly) -> SyncFolder {
            var folder = SyncFolder(
                id: UUID(), syncthingFolderID: name, libraryID: nil, name: name,
                localURL: URL(fileURLWithPath: "/tmp/\(name)"), mode: mode, health: .syncing, progress: 0.5,
                totalBytes: 10, totalItems: 1, sharedWithDeviceIDs: [], conflictCount: 0,
                isPaused: paused, isRemoteOnly: false
            )
            folder.needBytes = needBytes
            folder.needFiles = files
            return folder
        }
        var snapshot = SyncSnapshot.disabled
        let movies = folder("Movies", needBytes: 3_000, files: 3)
        snapshot.folders = [movies, folder("Music", needBytes: 1_000, files: 1), folder("Paused", needBytes: 9, files: 9, paused: true),
                            folder("Sent", needBytes: 9, files: 9, mode: .sendOnly), folder("Done", needBytes: 0, files: 0)]
        XCTAssertNil(DownloadsSummary(snapshot: snapshot), "Nothing downloads while sync is not running")
        snapshot.serviceState = .running
        let summary = DownloadsSummary(snapshot: snapshot)
        XCTAssertEqual(summary?.fileCount, 4)
        XCTAssertEqual(summary?.remainingBytes, 4_000)
        XCTAssertEqual(summary?.title, "Downloading 4 files")
        XCTAssertEqual(DownloadsSummary(snapshot: snapshot, only: movies.id)?.fileCount, 3)
    }

    func testFileTransferLineShowsPercentSizesAndTime() {
        let line = FileTransferText.line(FileTransferProgress(bytesDone: 50_000_000, bytesTotal: 200_000_000), bytesPerSecond: 1_000_000)
        XCTAssertTrue(line.hasPrefix("25% · "), line)
        XCTAssertTrue(line.contains(" of "), line)
        XCTAssertTrue(line.contains("about"), line)
    }

    // MARK: Sort by creation date

    func testSortByCreationFallsBackToModificationForItemsNotHere() {
        func entry(_ name: String, created: TimeInterval?, modified: TimeInterval) -> FolderBrowserEntry {
            var entry = FolderBrowserEntry(
                url: root.appendingPathComponent(name), name: name, isDirectory: false, byteCount: 1,
                modifiedAt: Date(timeIntervalSince1970: modified)
            )
            entry.createdAt = created.map { Date(timeIntervalSince1970: $0) }
            return entry
        }
        let entries = [entry("old.txt", created: 10, modified: 90), entry("new.txt", created: 50, modified: 60), entry("remote.txt", created: nil, modified: 30)]
        XCTAssertEqual(FolderBrowserListing.arranged(entries, sort: .created, ascending: true, filter: .all).map(\.name),
                       ["old.txt", "remote.txt", "new.txt"])
        XCTAssertEqual(FolderBrowserListing.arranged(entries, sort: .created, ascending: false, filter: .all).map(\.name),
                       ["new.txt", "remote.txt", "old.txt"])
        XCTAssertEqual(FolderBrowserSort.created.label, "Date Created")
    }

    // MARK: Filter by Finder tag

    func testTagFilterShowsTaggedFilesAndFoldersAndCombinesWithOtherFilters() {
        func entry(_ name: String, folder: Bool = false, tags: [FinderTagColor] = [], local: Bool = true) -> FolderBrowserEntry {
            var entry = FolderBrowserEntry(url: root.appendingPathComponent(name), name: name, isDirectory: folder, byteCount: 1, modifiedAt: nil)
            entry.tagColors = tags
            entry.availability = local ? .local : .onlineOnly
            return entry
        }
        let entries = [
            entry("Red Folder", folder: true, tags: [.red]),
            entry("Plain Folder", folder: true),
            entry("song.mp3", tags: [.blue, .red]),
            entry("movie.mov", tags: [.blue]),
            entry("notes.txt"),
        ]
        func names(_ tags: Set<FinderTagColor>, filter: FolderBrowserFilter = .all) -> [String] {
            FolderBrowserListing.arranged(entries, sort: .name, ascending: true, filter: filter, tags: tags).map(\.name)
        }
        XCTAssertEqual(names([]).count, 5)
        XCTAssertEqual(names([.red]), ["Red Folder", "song.mp3"])
        XCTAssertEqual(names([.red, .blue]), ["Red Folder", "movie.mov", "song.mp3"])
        XCTAssertEqual(names([.blue], filter: .audio), ["song.mp3"])
        XCTAssertEqual(names([.red], filter: .folders), ["Red Folder"])
        XCTAssertEqual(names([.green]), [])
        XCTAssertEqual(FolderBrowserListing.tagColors(in: entries), [.red, .blue])
        XCTAssertEqual(FolderRowText.tagNames([.blue]), "a blue tag")
        XCTAssertEqual(FolderRowText.tagNames([.gray, .blue, .red]), "a red, blue or gray tag")
    }

    func testListingReadsCreationDate() throws {
        FileManager.default.createFile(atPath: root.appendingPathComponent("file.txt").path, contents: Data("x".utf8))
        let entry = try XCTUnwrap(FolderBrowserListing.entries(in: root, root: root).first)
        XCTAssertNotNil(entry.createdAt)
    }

    // MARK: Finder tags

    func testFinderTagAttributeGivesColorsInOrderAndSkipsUncoloredTags() throws {
        let tags = ["Red\n6", "Work", "Blue\n4", "Important\n6", "Odd\n99"]
        let data = try PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0)
        XCTAssertEqual(FinderTags.colors(fromAttribute: data), [.red, .blue])
        XCTAssertEqual(FinderTags.colors(fromAttribute: Data("not a plist".utf8)), [])
    }

    func testListingReadsFinderTagsFromTheFile() throws {
        let file = root.appendingPathComponent("tagged.txt")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        let data = try PropertyListSerialization.data(fromPropertyList: ["Green\n2", "Orange\n7"], format: .binary, options: 0)
        let result = data.withUnsafeBytes { buffer in
            setxattr(file.path, FinderTags.attributeName, buffer.baseAddress, data.count, 0, 0)
        }
        XCTAssertEqual(result, 0)
        let entry = try XCTUnwrap(FolderBrowserListing.entries(in: root, root: root).first { $0.name == "tagged.txt" })
        XCTAssertEqual(entry.tagColors, [.green, .orange])
    }
}
