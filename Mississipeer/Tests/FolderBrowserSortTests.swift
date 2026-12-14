import Foundation
import XCTest
@testable import Mississipeer

final class FolderBrowserSortTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-sort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func entry(_ name: String, directory: Bool = false, bytes: Int64 = 0, modified: TimeInterval = 0) -> FolderBrowserEntry {
        FolderBrowserEntry(
            url: root.appendingPathComponent(name, isDirectory: directory),
            name: name,
            isDirectory: directory,
            byteCount: bytes,
            modifiedAt: Date(timeIntervalSince1970: modified)
        )
    }

    private lazy var sample: [FolderBrowserEntry] = [
        entry("song.mp3", bytes: 300, modified: 10),
        entry("clip.mov", bytes: 900, modified: 30),
        entry("Photos", directory: true),
        entry("cover.jpg", bytes: 100, modified: 20),
        entry("notes.pdf", bytes: 50, modified: 40),
        entry("Albums", directory: true),
    ]

    func testFoldersStayFirstWhateverTheSort() {
        for sort in FolderBrowserSort.allCases {
            for ascending in [true, false] {
                let names = FolderBrowserListing.arranged(sample, sort: sort, ascending: ascending, filter: .all).map(\.name)
                XCTAssertEqual(Set(names.prefix(2)), ["Albums", "Photos"], "\(sort) \(ascending)")
            }
        }
    }

    func testSortsByNameDateAndSize() {
        XCTAssertEqual(
            FolderBrowserListing.arranged(sample, sort: .name, ascending: false, filter: .all).map(\.name),
            ["Photos", "Albums", "song.mp3", "notes.pdf", "cover.jpg", "clip.mov"]
        )
        XCTAssertEqual(
            FolderBrowserListing.arranged(sample, sort: .modified, ascending: false, filter: .all).map(\.name).suffix(4),
            ["notes.pdf", "clip.mov", "cover.jpg", "song.mp3"]
        )
        XCTAssertEqual(
            FolderBrowserListing.arranged(sample, sort: .size, ascending: true, filter: .all).map(\.name).suffix(4),
            ["notes.pdf", "cover.jpg", "song.mp3", "clip.mov"]
        )
    }

    func testFolderSizeSortUsesSummaries() {
        let summaries = [
            root.appendingPathComponent("Photos", isDirectory: true): FolderBrowserSummary(byteCount: 10, fileCount: 1),
            root.appendingPathComponent("Albums", isDirectory: true): FolderBrowserSummary(byteCount: 5_000, fileCount: 9),
        ]
        XCTAssertEqual(
            FolderBrowserListing.arranged(sample, sort: .size, ascending: false, filter: .all, summaries: summaries).map(\.name).prefix(2),
            ["Albums", "Photos"]
        )
    }

    func testFiltersKeepFoldersExceptFoldersOnly() {
        func names(_ filter: FolderBrowserFilter) -> [String] {
            FolderBrowserListing.arranged(sample, sort: .name, ascending: true, filter: filter).map(\.name)
        }
        XCTAssertEqual(names(.folders), ["Albums", "Photos"])
        XCTAssertEqual(names(.audio), ["Albums", "Photos", "song.mp3"])
        XCTAssertEqual(names(.video), ["Albums", "Photos", "clip.mov"])
        XCTAssertEqual(names(.images), ["Albums", "Photos", "cover.jpg"])
        XCTAssertEqual(names(.documents), ["Albums", "Photos", "notes.pdf"])
    }

    func testSummaryCountsNestedFilesAndSkipsHiddenAndLinks() throws {
        let nested = root.appendingPathComponent("A/B", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(count: 10).write(to: root.appendingPathComponent("A/one.bin"))
        try Data(count: 20).write(to: nested.appendingPathComponent("two.bin"))
        try Data(count: 99).write(to: nested.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(
            at: nested.appendingPathComponent("link.bin"),
            withDestinationURL: root.appendingPathComponent("A/one.bin")
        )
        let summary = FolderBrowserListing.summary(of: root.appendingPathComponent("A", isDirectory: true))
        XCTAssertEqual(summary, FolderBrowserSummary(byteCount: 30, fileCount: 2))
    }

    func testPackagesAreListedAndCountedAsOneFile() throws {
        let package = root.appendingPathComponent("Notes.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(count: 40).write(to: package.appendingPathComponent("TXT.rtf"))
        try Data(count: 60).write(to: package.appendingPathComponent("image.png"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Plain"), withIntermediateDirectories: true)

        let entries = try FolderBrowserListing.entries(in: root, root: root)
        let notes = try XCTUnwrap(entries.first { $0.name == "Notes.rtfd" })
        XCTAssertFalse(notes.isDirectory, "A document package opens as a file, not a folder")
        XCTAssertEqual(notes.byteCount, 100)
        XCTAssertEqual(entries.first { $0.name == "Plain" }?.isDirectory, true)
        XCTAssertEqual(FolderBrowserListing.summary(of: root), FolderBrowserSummary(byteCount: 100, fileCount: 1))
    }

    /// iOS may not set the package flag, so the declared type has to decide.
    func testPackageFallbackUsesDeclaredTypeWithoutTheSystemFlag() {
        XCTAssertTrue(FolderBrowserListing.isPackage(root.appendingPathComponent("Notes.rtfd"), flag: nil))
        XCTAssertFalse(FolderBrowserListing.isPackage(root.appendingPathComponent("Albums"), flag: nil))
        XCTAssertFalse(FolderBrowserListing.isPackage(root.appendingPathComponent("Albums.2024"), flag: nil))
    }

    func testAncestryRunsFromRootToCurrentFolder() {
        let current = root.appendingPathComponent("Music/Live 2024", isDirectory: true)
        XCTAssertEqual(
            FolderBrowserListing.ancestry(of: current, root: root).map(\.lastPathComponent),
            [root.lastPathComponent, "Music", "Live 2024"]
        )
        XCTAssertEqual(FolderBrowserListing.ancestry(of: root, root: root).count, 1)
    }

    func testFolderRowText() {
        var counts = SyncFolderPeerCounts()
        XCTAssertEqual(FolderRowText.peers(counts), "No peers")
        counts.total = 3
        XCTAssertEqual(FolderRowText.peers(counts), "Peers: 3")
        XCTAssertEqual(FolderRowText.progressArrow(.receiveOnly), "↓")
        XCTAssertEqual(FolderRowText.progressArrow(.sendOnly), "↑")
    }

    func testBrowserFindsTheIndexedMediaItemForAFile() throws {
        func item(_ url: URL?) -> MediaItem {
            MediaItem(
                id: UUID(), libraryID: UUID(), source: .localFolder, title: "Clip", artist: nil, albumTitle: nil,
                fileName: "clip.mov", relativePath: "clip.mov", mediaKind: .movie, playbackKind: .video,
                duration: 60, fileSize: 1, fileModificationDate: nil, contentHash: nil, localURL: url,
                remoteURL: nil, artworkURL: nil, isAvailableLocally: true, hostedByDeviceIDs: [],
                lastPlayedAt: nil, playbackPosition: 12
            )
        }
        let file = root.appendingPathComponent("clip.mov")
        try Data().write(to: file)
        let other = item(root.appendingPathComponent("other.mov"))
        let match = item(URL(fileURLWithPath: root.path + "/./clip.mov"))
        let remote = item(URL(string: "https://example.invalid/clip.mov"))
        XCTAssertEqual(FolderBrowserListing.mediaItem(at: file, in: [remote, other, match])?.id, match.id)
        XCTAssertNil(FolderBrowserListing.mediaItem(at: file, in: [remote, other]))
    }

    func testContainersAVFoundationCannotPlayStillShowAsVideoOrAudio() {
        XCTAssertEqual(FolderBrowserFileKind(url: URL(fileURLWithPath: "/a/film.MKV")), .video)
        XCTAssertEqual(FolderBrowserFileKind(url: URL(fileURLWithPath: "/a/film.avi")), .video)
        XCTAssertEqual(FolderBrowserFileKind(url: URL(fileURLWithPath: "/a/song.flac")), .audio)
        XCTAssertEqual(FolderBrowserFileKind(url: URL(fileURLWithPath: "/a/clip.mov")), .video)
        XCTAssertEqual(FolderBrowserFileKind(url: URL(fileURLWithPath: "/a/notes.txt")), .document)
    }

    /// On a device the container is `/private/var/…`, and Foundation drops
    /// `/private` only from paths that exist. A subfolder still only on other
    /// devices used to read as the root (showing the root's items) and its files
    /// got an empty path, so downloading them failed. `/private/tmp` reproduces
    /// the same symbolic link on a Mac.
    func testRelativePathOfMissingSubfolderUnderPrivateRoot() throws {
        let root = URL(fileURLWithPath: "/private/tmp/mississipeer-browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Season 2", isDirectory: true)
        let file = missing.appendingPathComponent("Episode 1.mkv")
        XCTAssertEqual(FolderBrowserListing.relativePath(of: missing, root: root), "Season 2")
        XCTAssertEqual(FolderBrowserListing.relativePath(of: file, root: root), "Season 2/Episode 1.mkv")
        XCTAssertEqual(FolderBrowserListing.relativePath(of: root, root: root), "")
        let shortRoot = URL(fileURLWithPath: String(root.path.dropFirst("/private".count)), isDirectory: true)
        XCTAssertEqual(FolderBrowserListing.relativePath(of: file, root: shortRoot), "Season 2/Episode 1.mkv")
        XCTAssertEqual(
            FolderBrowserListing.ancestry(of: missing, root: root).map(\.lastPathComponent),
            [root.lastPathComponent, "Season 2"]
        )
    }

    /// A sibling whose name starts with the root's name is outside the folder.
    func testRelativePathRejectsSiblingWithSharedPrefix() {
        let root = URL(fileURLWithPath: "/Users/someone/Music", isDirectory: true)
        XCTAssertEqual(FolderBrowserListing.relativePath(of: URL(fileURLWithPath: "/Users/someone/Musical/a.mp3"), root: root), "")
        XCTAssertEqual(FolderBrowserListing.relativePath(of: URL(fileURLWithPath: "/Users/someone/Music/a.mp3"), root: root), "a.mp3")
    }

    func testDownloadedOnlyHidesItemsNotOnThisDevice() {
        var items = sample
        items[1].availability = .onlineOnly      // clip.mov
        items[3].availability = .downloading     // cover.jpg
        items[5].availability = .onlineOnly      // Albums
        XCTAssertEqual(
            FolderBrowserListing.arranged(items, sort: .name, ascending: true, filter: .all, downloadedOnly: true).map(\.name),
            ["Photos", "notes.pdf", "song.mp3"]
        )
        XCTAssertEqual(
            FolderBrowserListing.arranged(items, sort: .name, ascending: true, filter: .audio, downloadedOnly: true).map(\.name),
            ["Photos", "song.mp3"]
        )
        XCTAssertEqual(
            FolderBrowserListing.arranged(items, sort: .name, ascending: true, filter: .all).count,
            items.count
        )
    }

    func testArrangementMergesFiltersAndSearchesInOnePass() {
        let local = [entry("song.mp3", bytes: 300), entry("Photos", directory: true)]
        let remote = [
            RemoteFolderEntry(relativePath: "movie.mkv", name: "movie.mkv", isDirectory: false, byteCount: 9_000, modifiedAt: nil),
            RemoteFolderEntry(relativePath: "song.mp3", name: "song.mp3", isDirectory: false, byteCount: 300, modifiedAt: nil),
        ]
        func arrange(downloadedOnly: Bool, query: String = "") -> FolderBrowserArrangement {
            FolderBrowserListing.arrangement(
                local: local, remote: remote, directory: root,
                isSelective: true, selectedPaths: [], onlineOnlyPaths: [],
                sort: .name, ascending: true, filter: .all, downloadedOnly: downloadedOnly,
                summaries: [:], query: query
            )
        }
        let everything = arrange(downloadedOnly: false)
        XCTAssertEqual(everything.all.map(\.name), ["song.mp3", "Photos", "movie.mkv"])
        XCTAssertEqual(everything.shown.map(\.name), ["Photos", "movie.mkv", "song.mp3"])
        XCTAssertEqual(everything.shown.first { $0.name == "movie.mkv" }?.availability, .onlineOnly)
        XCTAssertEqual(arrange(downloadedOnly: true).shown.map(\.name), ["Photos", "song.mp3"])
        XCTAssertEqual(arrange(downloadedOnly: false, query: " MOVIE ").shown.map(\.name), ["movie.mkv"])
    }
}
