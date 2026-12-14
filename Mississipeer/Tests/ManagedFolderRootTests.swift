import XCTest
@testable import Mississipeer

/// DEC-0025: iOS joins only into new directories strictly inside the managed root.
final class ManagedFolderRootTests: XCTestCase {
    func testDirectoryNameCannotEscapeOrHide() {
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: "Holiday Videos"), "Holiday Videos")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: "../../etc"), "etc")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: ".hidden"), "hidden")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: "a/b\\c:d"), "a b c d")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: "line\nbreak\u{0}"), "line break")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: "  ..  "), "Shared Folder")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: ""), "Shared Folder")
        XCTAssertEqual(ManagedFolderRoot.directoryName(for: String(repeating: "x", count: 200)).count, 80)
    }

    func testContainsOnlyStrictDescendantsOfTheRoot() {
        let root = ManagedFolderRoot.directory()
        XCTAssertFalse(ManagedFolderRoot.contains(root))
        XCTAssertTrue(ManagedFolderRoot.contains(root.appendingPathComponent("Music", isDirectory: true)))
        XCTAssertFalse(ManagedFolderRoot.contains(root.deletingLastPathComponent().appendingPathComponent("Other")))
        XCTAssertFalse(ManagedFolderRoot.contains(URL(fileURLWithPath: root.path + "Sibling")))
        XCTAssertFalse(ManagedFolderRoot.contains(root.appendingPathComponent("../Escape")))
        XCTAssertFalse(ManagedFolderRoot.contains(URL(fileURLWithPath: "/tmp/Mississipeer/Music")))
    }
}
