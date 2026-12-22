import XCTest
@testable import Mississipeer

/// The folder peer list: which state each device shows, and the order.
final class FolderPeerListTests: XCTestCase {
    func testStatesOrderAndLocalDeviceLeftOut() {
        let list = FolderPeerStatus.list(
            sharedWith: ["ME", "MINI", "PRO", "AIR", "GRID", "IPAD", "NEW"],
            localDeviceID: "ME",
            names: ["MINI": "Mac mini", "PRO": "MacBook Pro", "AIR": "MacBook Air", "GRID": "THEGRID", "IPAD": "iPad"],
            connections: [
                "MINI": (true, false, .localNetwork),
                "PRO": (true, false, .internet),
                "AIR": (false, false, nil),
                "IPAD": (false, true, nil),
                "NEW": (true, false, .cable),
            ],
            completions: [
                "MINI": (100, 0, 0, "valid"),
                "PRO": (91, 189, 4_000, "valid"),
                "NEW": (0, 0, 0, "notSharing"),
            ]
        )
        XCTAssertEqual(list.map(\.name), ["MacBook Pro", "Mac mini", "Unnamed device", "iPad", "MacBook Air", "THEGRID"])
        XCTAssertEqual(list.map(\.activity), [
            .sending(files: 189, bytes: 4_000), .synced, .notSharing, .paused, .offline, .offline,
        ])
        XCTAssertEqual(list[0].activity.label, "189 files to")
        XCTAssertEqual(list[0].transport, .internet)
        XCTAssertNil(list[4].transport, "An offline peer shows no connection")
        XCTAssertFalse(list.contains { $0.id == "ME" })
    }

    func testSingleFileLabel() {
        XCTAssertEqual(FolderPeerStatus.Activity.sending(files: 1, bytes: 10).label, "1 file to")
    }
}
