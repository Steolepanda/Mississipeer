import XCTest
@testable import Mississipeer

@MainActor
final class FolderListRulesTests: XCTestCase {
    private func row(_ name: String, health: SyncFolderHealth = .healthy, bytes: Int64 = 0, _ change: (inout SyncFolder) -> Void = { _ in }) -> UnifiedSyncFolderRow {
        var folder = SyncFolder(
            id: UUID(), syncthingFolderID: name, libraryID: nil, name: name, localURL: nil, mode: .sendReceive, health: health,
            progress: 1, totalBytes: bytes, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: 0, isPaused: false, isRemoteOnly: false
        )
        change(&folder)
        return UnifiedSyncFolderRow(folder: folder, source: folder.isRemoteOnly ? .remote : .synced, library: nil)
    }

    private func names(_ sort: FolderListSort, _ rows: [UnifiedSyncFolderRow]) -> [String] { sort.sorted(rows).map(\.folder.name) }

    func testUpToDateSaysWhenNoDeviceIsOnline() {
        func folder(online: Int, total: Int, _ change: (inout SyncFolder) -> Void = { _ in }) -> SyncFolder {
            row("a") { $0.peerCounts.online = online; $0.peerCounts.total = total; change(&$0) }.folder
        }
        XCTAssertTrue(folder(online: 0, total: 1).isUpToDateWithoutDevices)
        XCTAssertFalse(folder(online: 1, total: 2).isUpToDateWithoutDevices)
        XCTAssertFalse(folder(online: 0, total: 0).isUpToDateWithoutDevices, "Shared with nobody: there is no one to wait for")
        XCTAssertFalse(folder(online: 0, total: 1) { $0.isPaused = true }.isUpToDateWithoutDevices)
        XCTAssertFalse(folder(online: 0, total: 1) { $0.conflictCount = 1 }.isUpToDateWithoutDevices)
        XCTAssertFalse(folder(online: 0, total: 1) { $0.health = .syncing }.isUpToDateWithoutDevices)

        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = [folder(online: 0, total: 1), folder(online: 0, total: 2)]
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "Up to date · no device online")
        snapshot.folders.append(folder(online: 1, total: 1))
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "Up to date")
    }

    func testTabAndGroupNumbersMatchWhatTheTabsShow() {
        let rows = [
            row("ok"), row("busy", health: .syncing), row("busy 2", health: .syncing),
            row("versions") { $0.conflictCount = 2 }, row("paused", health: .paused) { $0.isPaused = true },
            row("away", health: .remoteOnly) { $0.isRemoteOnly = true }
        ]
        XCTAssertEqual(SyncFolderFilter.allCases.map { $0.count(in: rows) }, [nil, 2, 1, 1, 1, nil])
        XCTAssertNil(SyncFolderFilter.syncing.count(in: [rows[0]]), "No zero on a tab")
        let section = SyncFolderSection(group: nil, rows: rows)
        XCTAssertEqual(section.syncingCount, 2)
        XCTAssertEqual(section.attentionCount, 1)
    }

    func testSizeText() {
        func text(_ total: Int64, _ local: Int64?, selective: Bool = true) -> String? {
            row("a", bytes: total) { $0.isSelective = selective; $0.localBytes = local }.folder.sizeText?
                .replacingOccurrences(of: "\u{a0}", with: " ")
        }
        XCTAssertNil(text(0, nil))
        XCTAssertEqual(text(80_000_000_000, nil), "80 GB")
        XCTAssertEqual(text(80_000_000_000, 12_000_000_000), "12 of 80 GB")
        XCTAssertEqual(text(80_000_000_000, 500_000_000), "500 MB of 80 GB")
        XCTAssertEqual(text(80_000_000_000, 384), "0 of 80 GB", "Only empty directories are here")
        XCTAssertEqual(text(80_000_000_000, 80_000_000_000), "80 GB")
        XCTAssertEqual(text(80_000_000_000, 12_000_000_000, selective: false), "80 GB")
    }

    func testSorting() {
        let rows = [
            row("Beta", bytes: 5), row("alpha 10", bytes: 900), row("alpha 9", health: .syncing, bytes: 20),
            row("Gamma", bytes: 5) { $0.conflictCount = 1 }, row("Unknown")
        ]
        XCTAssertEqual(names(FolderListSort(), rows), ["alpha 9", "alpha 10", "Beta", "Gamma", "Unknown"])
        XCTAssertEqual(names(FolderListSort(column: .name, isReversed: true), rows), ["Unknown", "Gamma", "Beta", "alpha 10", "alpha 9"])
        XCTAssertEqual(names(FolderListSort(column: .status), rows), ["Gamma", "alpha 9", "alpha 10", "Beta", "Unknown"])
        XCTAssertEqual(names(FolderListSort(column: .size), rows), ["alpha 10", "alpha 9", "Beta", "Gamma", "Unknown"])
        XCTAssertEqual(names(FolderListSort(column: .size, isReversed: true), rows), ["Beta", "Gamma", "alpha 9", "alpha 10", "Unknown"])
    }

    func testPressingAHeading() {
        var sort = FolderListSort()
        sort.press(.size)
        XCTAssertEqual(sort, FolderListSort(column: .size))
        sort.press(.size)
        XCTAssertEqual(sort, FolderListSort(column: .size, isReversed: true))
        XCTAssertEqual(FolderListSort(rawValue: sort.rawValue), sort)
        sort.press(.name)
        XCTAssertEqual(sort, FolderListSort())
        XCTAssertNil(FolderListSort(rawValue: "color"))
    }
}
