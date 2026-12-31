import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// Selective sync on a folder that downloaded everything (DEC-0060): the rules
/// and who may be counted on. The engine side is in `SelectiveSyncthingIntegrationTests`.
final class SelectiveTurnOnTests: XCTestCase {
    private let whole = SelectiveIgnorePatterns.wholeFolder
    private let localID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"
    private let sourceID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    private let otherID = "BAEAQCA-IBAEAQC-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-AEAQCAI-BAEAQCA"

    func testTheWholeFolderIgnoresNothingUntilSomethingIsRemoved() {
        XCTAssertEqual(SelectiveIgnorePatterns.patterns(selectedPaths: [whole]), [])
        XCTAssertTrue(SelectiveIgnorePatterns.isSelected("new/file.txt", selected: [whole], onlineOnly: []))

        let removed = SelectiveIgnorePatterns.makingOnlineOnly(["Albums"], selected: [whole], onlineOnly: [])
        XCTAssertEqual(removed.selected, [whole])
        XCTAssertEqual(removed.onlineOnly, ["Albums"])
        XCTAssertEqual(SelectiveIgnorePatterns.patterns(selectedPaths: removed.selected, onlineOnlyPaths: removed.onlineOnly),
                       ["/Albums", "/Albums/**"], "No final *: files added later keep syncing")
        XCTAssertFalse(SelectiveIgnorePatterns.isSelected("Albums/a.mp3", selected: removed.selected, onlineOnly: removed.onlineOnly))
        XCTAssertTrue(SelectiveIgnorePatterns.isSelected("Albums 2/a.mp3", selected: removed.selected, onlineOnly: removed.onlineOnly))

        let kept = SelectiveIgnorePatterns.choosing(["Albums/a.mp3"], selected: removed.selected, onlineOnly: removed.onlineOnly)
        XCTAssertEqual(SelectiveIgnorePatterns.patterns(selectedPaths: kept.selected, onlineOnlyPaths: kept.onlineOnly),
                       ["!/Albums/a.mp3", "!/Albums/a.mp3/**", "/Albums", "/Albums/**"])
        let again = SelectiveIgnorePatterns.choosing(["Albums"], selected: kept.selected, onlineOnly: kept.onlineOnly)
        XCTAssertEqual(again.selected, [whole])
        XCTAssertEqual(again.onlineOnly, [])
    }

    func testOnlyFullCopiesAndAFullSourceAreTrusted() {
        let record = record(sharedWith: [sourceID, otherID])
        func offers(_ items: [(FolderCopyAnnouncement, String, String)]) -> [SyncthingPendingFolderDTO] {
            items.map { kind, sender, label in
                SyncthingPendingFolderDTO(
                    folderID: kind.folderID(for: record.syncthingFolderID, deviceID: sender),
                    offeredBy: [sender: SyncthingPendingFolderOfferDTO(time: Date(), label: label)]
                )
            }
        }
        func trusted(_ sources: Set<String>, _ items: [(FolderCopyAnnouncement, String, String)]) -> Set<String> {
            FolderCopyAnnouncement.trustedHolders(of: record, sources: sources, pending: offers(items))
        }
        let label = FolderCopyAnnouncement.label
        XCTAssertEqual(trusted([sourceID], []), [sourceID], "As before: the source keeps everything")
        XCTAssertEqual(trusted([], []), [], "A device that says nothing, such as an older version, never counts")
        XCTAssertEqual(trusted([sourceID], [(.partial, sourceID, label)]), [], "A selective source no longer counts")
        XCTAssertEqual(trusted([], [(.full, otherID, label)]), [otherID])
        XCTAssertEqual(trusted([], [(.full, otherID, label), (.partial, otherID, label)]), [], "In doubt, no")
        XCTAssertEqual(trusted([], [(.full, otherID, "something else")]), [])
        XCTAssertEqual(trusted([], [(.full, localID, label)]), [], "Not a device of this folder")
    }

    func testAnnouncementsAreNeverListedAsColorsOrOffers() {
        for kind in FolderCopyAnnouncement.allCases {
            let id = kind.folderID(for: "ms-1", deviceID: localID)
            XCTAssertTrue(id.hasPrefix(FolderColorAnnouncement.folderIDPrefix), "Earlier versions ignore this prefix")
            XCTAssertTrue(FolderCopyAnnouncement.isAnnouncement(id))
            XCTAssertFalse(id.hasPrefix(ShareMemberList.folderIDPrefix))
        }
        XCTAssertFalse(FolderCopyAnnouncement.isAnnouncement(FolderColorAnnouncement.folderID(for: "ms-1", localDeviceID: localID)))
    }

    func testTheNewFieldsAreSavedAndOldRecordsStillOpen() throws {
        var saved = record(sharedWith: [])
        saved.selectiveReadyAt = .max
        saved.isRestoringFullCopy = true
        let data = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: data), saved)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["selectiveReadyAt"] = nil
        object["isRestoringFullCopy"] = nil
        let old = try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.selectiveReadyAt)
        XCTAssertFalse(old.isRestoringFullCopy)
    }

    private func record(sharedWith devices: [String]) -> ManagedSyncFolderRecord {
        ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "ms-1", libraryID: nil, name: "Media", localURL: URL(fileURLWithPath: "/tmp/media"),
            mode: .sendReceive, sharedWithSyncthingDeviceIDs: devices, isControlFolder: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }
}
