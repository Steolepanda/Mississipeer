import Foundation
import XCTest
@testable import Mississipeer

/// Choosing between two versions of a file (DEC-0055) and getting an old one back (DEC-0056).
final class FolderConflictTests: XCTestCase {
    private var root: URL!
    private var trashDirectory: URL!

    override func setUpWithError() throws {
        root = TestScratch.makeDirectory()
        trashDirectory = TestScratch.makeDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: trashDirectory)
    }

    private func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Tests must not fill the real Trash.
    private var trash: FolderConflicts.Trash {
        let directory = trashDirectory!
        return { url in
            let target = directory.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    private var trashed: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: trashDirectory.path)) ?? []).sorted()
    }

    private let copyName = "Notes.sync-conflict-20261226-125549-N6PQE46.txt"

    func testCopyNames() {
        XCTAssertEqual(ConflictCopyName(copyName)?.originalName, "Notes.txt")
        XCTAssertEqual(ConflictCopyName(copyName)?.deviceID, "N6PQE46")
        XCTAssertEqual(ConflictCopyName("a.b.sync-conflict-20261226-125549-N6PQE46.tar.gz")?.originalName, "a.b.tar.gz")
        XCTAssertEqual(ConflictCopyName("Makefile.sync-conflict-20261226-125549-N6PQE46")?.originalName, "Makefile")
        XCTAssertNil(ConflictCopyName("Notes.txt"))
        XCTAssertNil(ConflictCopyName("Notes.sync-conflict-soon.txt"))
        XCTAssertNil(ConflictCopyName(".sync-conflict-20261226-125549-N6PQE46"))
    }

    func testFindsPairsDeepInTheFolderAndOnesWhoseFileIsGone() throws {
        try write("a/b/Notes.txt", "one")
        try write("a/b/\(copyName)", "two")
        try write("Gone.sync-conflict-20261226-125549-N6PQE46.txt", "left")
        try write(".hidden/\(copyName)", "ignored")
        let found = FolderConflicts.find(in: root)
        XCTAssertEqual(found.map(\.path), ["a/b/Notes.txt", "Gone.txt"])
        XCTAssertNotNil(found[0].current)
        XCTAssertNil(found[1].current)
        XCTAssertEqual(found.count, SyncFolderConflictCounts.count(at: root))
    }

    func testKeepCurrentMovesOnlyTheCopyToTheTrash() throws {
        try write("Notes.txt", "current")
        try write(copyName, "other")
        try FolderConflicts.keepCurrent(FolderConflicts.find(in: root)[0], trash: trash)
        XCTAssertEqual(read("Notes.txt"), "current")
        XCTAssertNil(read(copyName))
        XCTAssertEqual(trashed, [copyName])
    }

    func testKeepCopyTakesTheNameAndTheOldVersionGoesToTheTrash() throws {
        try write("Notes.txt", "current")
        try write(copyName, "other")
        try FolderConflicts.keepCopy(FolderConflicts.find(in: root)[0], trash: trash)
        XCTAssertEqual(read("Notes.txt"), "other")
        XCTAssertNil(read(copyName))
        XCTAssertEqual(trashed, ["Notes.txt"])
    }

    func testKeepCopyBringsBackADeletedFile() throws {
        try write(copyName, "other")
        try FolderConflicts.keepCopy(FolderConflicts.find(in: root)[0], trash: trash)
        XCTAssertEqual(read("Notes.txt"), "other")
        XCTAssertEqual(trashed, [])
    }

    func testKeepBothNeverOverwrites() throws {
        try write("Notes.txt", "current")
        try write("Notes (other version).txt", "mine")
        try write(copyName, "other")
        try FolderConflicts.keepBoth(FolderConflicts.find(in: root)[0])
        XCTAssertEqual(read("Notes.txt"), "current")
        XCTAssertEqual(read("Notes (other version).txt"), "mine")
        XCTAssertEqual(read("Notes (other version 2).txt"), "other")
        XCTAssertEqual(FolderConflicts.find(in: root), [])
    }

    func testNothingMovesWhenAFileChangedSinceItWasShown() throws {
        try write("Notes.txt", "current")
        try write(copyName, "other")
        let shown = FolderConflicts.find(in: root)[0]
        try write("Notes.txt", "changed by sync")
        for action in [{ try FolderConflicts.keepCurrent(shown, trash: self.trash) }, { try FolderConflicts.keepCopy(shown, trash: self.trash) }] {
            XCTAssertThrowsError(try action()) { XCTAssertEqual($0 as? FolderConflictError, .changed) }
        }
        XCTAssertThrowsError(try FolderConflicts.keepBoth(shown))
        XCTAssertEqual(read("Notes.txt"), "changed by sync")
        XCTAssertEqual(read(copyName), "other")
    }

    func testNothingIsLostWithoutATrash() throws {
        try write("Notes.txt", "current")
        try write(copyName, "other")
        let conflict = FolderConflicts.find(in: root)[0]
        let noTrash: FolderConflicts.Trash = { _ in throw CocoaError(.featureUnsupported) }
        XCTAssertThrowsError(try FolderConflicts.keepCurrent(conflict, trash: noTrash))
        XCTAssertThrowsError(try FolderConflicts.keepCopy(conflict, trash: noTrash))
        XCTAssertEqual(read("Notes.txt"), "current")
        XCTAssertEqual(read(copyName), "other")
    }

    func testIdenticalAndDifferentLines() throws {
        try write("Notes.txt", "a\nb\nc")
        try write(copyName, "a\nb\nc")
        XCTAssertTrue(FolderConflicts.areIdentical(FolderConflicts.find(in: root)[0]))
        try write(copyName, "a\nX\nc\nd")
        let conflict = FolderConflicts.find(in: root)[0]
        XCTAssertFalse(FolderConflicts.areIdentical(conflict))
        let text = try XCTUnwrap(TextComparison.make(conflict))
        XCTAssertEqual(text.current.filter(\.isDifferent).map(\.text), ["b"])
        XCTAssertEqual(text.copy.filter(\.isDifferent).map(\.text), ["X", "d"])
        try Data([0, 1, 2]).write(to: root.appendingPathComponent(copyName))
        XCTAssertNil(TextComparison.make(FolderConflicts.find(in: root)[0]), "Not text")
    }

    func testOnlyThePartsThatDifferAreShownSideBySide() {
        let lines = (1...100).map(String.init)
        var other = lines
        other[49] = "changed"
        other.insert("added", at: 80)
        let text = TextComparison(current: lines.joined(separator: "\n"), copy: other.joined(separator: "\n"))
        XCTAssertEqual(text.differentLines, 3)
        XCTAssertEqual(text.current.map(\.text), ["⋯", "47", "48", "49", "50", "51", "52", "53", "⋯", "78", "79", "80", "", "81", "82", "83", "⋯"])
        XCTAssertEqual(text.copy.map(\.text), ["⋯", "47", "48", "49", "changed", "51", "52", "53", "⋯", "78", "79", "80", "added", "81", "82", "83", "⋯"])
        XCTAssertEqual(text.copy[13].number, 82)
    }

    func testOldVersionsAreListedAndRestoredWithoutOverwriting() throws {
        try write(".stversions/gone/Song.mp3", "deleted")
        try write(".stversions/Notes.txt", "old")
        try write("Notes.txt", "new")
        let versions = OldVersions.list(in: root)
        XCTAssertEqual(Set(versions.map(\.path)), ["gone/Song.mp3", "Notes.txt"])
        XCTAssertEqual(versions.first { $0.path == "Notes.txt" }?.isReplaced, true)
        XCTAssertEqual(versions.first { $0.path == "gone/Song.mp3" }?.isReplaced, false)
        for version in versions { try OldVersions.restore(version, in: root) }
        XCTAssertEqual(read("gone/Song.mp3"), "deleted")
        XCTAssertEqual(read("Notes.txt"), "new")
        XCTAssertEqual(read("Notes (old version).txt"), "old")
        XCTAssertEqual(OldVersions.list(in: root), [])
    }

    func testTheEngineSettingIsSentOnlyWhereItDiffers() {
        func sent(_ current: [String: Any]?, _ days: Int) -> NSDictionary? {
            EngineOldVersions.change(from: current, days: days).map { $0 as NSDictionary }
        }
        let thirty: [String: Any] = ["type": "trashcan", "params": ["cleanoutDays": "30"]]
        XCTAssertEqual(sent(["type": "", "params": [String: String]()], 30), thirty as NSDictionary)
        XCTAssertNil(sent(thirty, 30))
        XCTAssertEqual(sent(thirty, 90), ["type": "trashcan", "params": ["cleanoutDays": "90"]])
        XCTAssertEqual(sent(thirty, 0), ["type": "", "params": [String: String]()])
        XCTAssertNil(sent(["type": ""], 0))
        XCTAssertNil(sent(["type": "staggered"], 0), "Another kind is not this app's")
    }

    func testOldVersionsDefaultToThirtyDays() throws {
        let name = "OldVersionsSettingTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(OldVersionsSetting.days(defaults), 30)
        defaults.set(0, forKey: OldVersionsSetting.defaultsKey)
        XCTAssertEqual(OldVersionsSetting.days(defaults), 0)
        defaults.set(-5, forKey: OldVersionsSetting.defaultsKey)
        XCTAssertEqual(OldVersionsSetting.days(defaults), 30)
    }
}
