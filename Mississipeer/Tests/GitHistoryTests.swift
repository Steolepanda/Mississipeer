#if os(macOS)
import Foundation
import XCTest
@testable import Mississipeer

/// Copies of Git history in project folders (DEC-0049), with the real Git.
final class GitHistoryTests: XCTestCase {
    private var root: URL!
    override func setUp() { root = TestScratch.makeDirectory().resolvingSymlinksInPath() }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL? = nil) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = directory ?? root
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit(_ text: String, file: String = "main.swift", in directory: URL? = nil) throws {
        let directory = directory ?? root!
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
            try git(["init", "-q", "-b", "main"], in: directory)
        }
        try Data(text.utf8).write(to: directory.appendingPathComponent(file))
        try git(["add", file], in: directory)
        try git(["commit", "-q", "-m", text], in: directory)
    }

    private func store(_ device: String = "AAAAAAA", root other: URL? = nil) -> GitHistoryStore {
        GitHistoryStore(root: other ?? root, deviceID: device)
    }

    private func bundles(_ device: String = "AAAAAAA", _ repository: String = "") throws -> [String] {
        let directory = root.appendingPathComponent(".mississipeer-git/\(device)/\(GitHistoryStore.directoryName(for: repository))")
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".bundle") }.sorted()
    }

    /// What the other Mac gets: everything except Git data.
    private func synced() throws -> URL {
        let copy = TestScratch.makeDirectory().resolvingSymlinksInPath().appendingPathComponent("copy")
        try FileManager.default.copyItem(at: root, to: copy)
        for repository in GitHistoryStore(root: copy, deviceID: "x").repositories() {
            try FileManager.default.removeItem(at: copy.appendingPathComponent(repository).appendingPathComponent(".git"))
        }
        return copy
    }

    private func references(in directory: URL) throws -> String { try git(["for-each-ref"], in: directory) }

    func testLaterCommitsAreAddedAndEverythingComesBack() throws {
        try commit("one")
        XCTAssertEqual(try store().save(""), .saved)
        XCTAssertEqual(try store().save(""), .unchanged)
        try commit("two")
        try git(["tag", "-a", "v1", "-m", "first"])
        try git(["branch", "old", "HEAD~1"])
        XCTAssertEqual(try store().save(""), .saved)
        XCTAssertEqual(try bundles(), ["000001.bundle", "000002.bundle"], "Only the new part is added")

        // Only references change: nothing new to copy, but the change is kept.
        try git(["branch", "-D", "old"])
        XCTAssertEqual(try store().save(""), .saved)
        XCTAssertEqual(try bundles().count, 2)
        // A rewritten commit.
        try git(["commit", "-q", "--amend", "-m", "two, better"])
        XCTAssertEqual(try store().save(""), .saved)
        XCTAssertEqual(try git(["status", "--porcelain"]), "", "The copy never shows up as a change")

        let other = try synced()
        try Data("edited".utf8).write(to: other.appendingPathComponent("main.swift"))
        try store("BBBBBBB", root: other).restore("")
        XCTAssertEqual(try references(in: other), try references(in: root))
        XCTAssertEqual(try git(["rev-parse", "--abbrev-ref", "HEAD"], in: other), "main")
        XCTAssertEqual(try git(["log", "--format=%s"], in: other), "two, better\none")
        XCTAssertEqual(try git(["status", "--porcelain"], in: other), "M main.swift", "Files are left as they were")
        XCTAssertEqual(try String(contentsOf: other.appendingPathComponent("main.swift"), encoding: .utf8), "edited")
    }

    func testAFirstBundleIsMadeAgainWhenOldCommitsAreGone() throws {
        try commit("one")
        try commit("secret")
        try store().save("")
        try git(["reset", "-q", "--hard", "HEAD~1"])
        try git(["reflog", "expire", "--expire=now", "--all"])
        try git(["gc", "-q", "--prune=now"])
        try commit("next")
        XCTAssertEqual(try store().save(""), .saved)
        XCTAssertEqual(try bundles(), ["000002.bundle"], "The old one is removed after the new one is listed")
        let other = try synced()
        try store("BBBBBBB", root: other).restore("")
        XCTAssertEqual(try git(["log", "--format=%s"], in: other), "next\none")
    }

    func testRepositoriesInsideAreFoundAndSkippedPlacesAreNot() throws {
        try commit("top")
        try commit("inner", in: root.appendingPathComponent("Apps/熊猫 App"))
        try commit("package", in: root.appendingPathComponent("node_modules/lib"))
        try commit("chosen", in: root.appendingPathComponent("build/out"))
        try commit("detached", in: root.appendingPathComponent("Two"))
        try git(["checkout", "-q", "--detach"], in: root.appendingPathComponent("Two"))
        try git(["init", "-q"], in: root.appendingPathComponent("Apps"))
        var store = store()
        store.skippedPaths = ["build"]
        XCTAssertEqual(Set(store.repositories()), ["", "Apps", "Apps/熊猫 App", "Two"])
        XCTAssertEqual(try store.save("Apps"), .empty, "No commits yet")
        for name in ["Apps/熊猫 App", "Two"] { try store.save(name) }
        XCTAssertEqual(store.repositories().count, 4, "Copies are not repositories")

        let other = try synced()
        let there = self.store("BBBBBBB", root: other)
        XCTAssertEqual(there.statuses().map(\.repository), ["Apps/熊猫 App", "Two"])
        XCTAssertEqual(there.statuses().map(\.isHere), [false, false])
        XCTAssertNil(there.statuses()[0].savedAt)
        XCTAssertNotNil(there.statuses()[0].newestCopyAt)
        for name in ["Apps/熊猫 App", "Two"] {
            try there.restore(name)
            let (here, back) = (root.appendingPathComponent(name), other.appendingPathComponent(name))
            XCTAssertEqual(try git(["rev-parse", "HEAD"], in: back), try git(["rev-parse", "HEAD"], in: here))
        }
    }

    func testRestoreNeverReplacesGitDataAndUsesTheNewestCopy() throws {
        try commit("one")
        try store("AAAAAAA").save("", now: Date(timeIntervalSince1970: 1_000))
        try commit("two")
        try store("CCCCCCC").save("", now: Date(timeIntervalSince1970: 2_000))
        XCTAssertThrowsError(try store().restore("")) { XCTAssertEqual($0 as? GitHistoryError, .alreadyHere) }
        XCTAssertThrowsError(try store().restore("nothing")) { XCTAssertEqual($0 as? GitHistoryError, .noCopy) }
        let other = try synced()
        try Data("gitdir: elsewhere\n".utf8).write(to: other.appendingPathComponent(".git"))
        XCTAssertThrowsError(try store(root: other).restore("")) { XCTAssertEqual($0 as? GitHistoryError, .alreadyHere) }
        try FileManager.default.removeItem(at: other.appendingPathComponent(".git"))
        try store("BBBBBBB", root: other).restore("")
        XCTAssertEqual(try git(["log", "--format=%s"], in: other), "two\none")
    }

    func testAnIncompleteOrDamagedCopyLeavesNothingBehind() throws {
        try commit("one")
        try store().save("")
        try commit("two")
        try store().save("")
        let other = try synced()
        let directory = other.appendingPathComponent(".mississipeer-git/AAAAAAA/main")
        let second = directory.appendingPathComponent("000002.bundle"), whole = try Data(contentsOf: second)
        for damaged in [nil, whole.dropLast(8), Data(repeating: 7, count: whole.count)] as [Data?] {
            try? FileManager.default.removeItem(at: second)
            try damaged?.write(to: second)
            XCTAssertThrowsError(try store(root: other).restore("")) { XCTAssertEqual($0 as? GitHistoryError, .damagedCopy) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent(".git").path))
        }
        try whole.write(to: second)
        XCTAssertNoThrow(try store(root: other).restore(""))
    }

    func testAListFromAnotherDeviceCannotPointOutsideTheFolder() throws {
        func index(repository: String = "", head: String = "refs/heads/main", ref: String = "refs/heads/main",
                   bundle: String = "000001.bundle", format: String = "sha1") -> GitHistoryStore.Index {
            GitHistoryStore.Index(
                repository: repository, objectFormat: format, head: head,
                refs: [.init(name: ref, object: String(repeating: "a", count: 40))],
                bundles: [.init(name: bundle, bytes: 1)], nextNumber: 2, savedAt: Date()
            )
        }
        XCTAssertTrue(index().isValid)
        XCTAssertTrue(index(repository: "Apps/One").isValid)
        for bad in [
            index(repository: "../up"), index(repository: "/abs"), index(repository: "a/.git"), index(repository: ".mississipeer-git/x"),
            index(head: "main"), index(head: "refs/heads/a\ndelete refs/heads/b"), index(ref: "HEAD"), index(ref: "refs/../x"),
            index(ref: "refs/heads/a b"), index(bundle: "../000001.bundle"), index(bundle: "--all"), index(format: "md5 --x")
        ] { XCTAssertFalse(bad.isValid) }

        try commit("one", in: root.appendingPathComponent("App"))
        try store().save("App")
        let other = try synced(), outside = TestScratch.makeDirectory()
        try FileManager.default.removeItem(at: other.appendingPathComponent("App"))
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("App"), withDestinationURL: outside)
        XCTAssertThrowsError(try store(root: other).restore("App"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    func testAShallowCloneIsRefused() throws {
        try commit("one")
        try commit("two")
        let clone = root.appendingPathComponent("Clone")
        try git(["clone", "-q", "--depth", "1", "file://" + root.path, clone.path])
        XCTAssertThrowsError(try store().save("Clone")) { XCTAssertEqual($0 as? GitHistoryError, .shallow) }
    }

    func testTimingConstantsAndWhichFoldersSave() {
        XCTAssertEqual(GitHistoryStore.interval, 900)
        XCTAssertEqual(GitHistoryStore.firstDelay, 60)
        var record = ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "p", libraryID: nil, name: "App", localURL: root, mode: .sendReceive,
            sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date()
        )
        XCTAssertFalse(SyncthingCoordinator.savesGitHistory(record))
        record.project = ProjectFolderSettings()
        XCTAssertFalse(SyncthingCoordinator.savesGitHistory(record), "Folders from before stay as they were")
        record.project?.savesGitHistory = true
        XCTAssertTrue(SyncthingCoordinator.savesGitHistory(record))
        record.mode = .receiveOnly
        XCTAssertFalse(SyncthingCoordinator.savesGitHistory(record))
        record.mode = .sendOnly
        record.project?.includesGit = true
        XCTAssertFalse(SyncthingCoordinator.savesGitHistory(record))
    }
}
#endif
