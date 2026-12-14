import Darwin
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// DEC-0045: which folders carry Finder tags, and how an iPhone or iPad copies
/// them onto its own files.
final class FinderTagSyncTests: XCTestCase {
    static func tagList(_ tags: [String]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0)
    }

    func testOnlyFoldersThatCanSendScanAndApplyTagsOnAMac() {
        #if os(macOS)
        XCTAssertEqual(FinderTagSync.options(folderType: "sendreceive"), .init(sendXattrs: true, syncXattrs: true))
        XCTAssertEqual(FinderTagSync.options(folderType: "sendonly"), .init(sendXattrs: true, syncXattrs: true))
        #else
        XCTAssertEqual(FinderTagSync.options(folderType: "sendreceive"), .init(sendXattrs: false, syncXattrs: false))
        XCTAssertEqual(FinderTagSync.options(folderType: "sendonly"), .init(sendXattrs: false, syncXattrs: false))
        #endif
        XCTAssertEqual(FinderTagSync.options(folderType: "receiveonly"), .init(sendXattrs: false, syncXattrs: false))
        XCTAssertEqual(FinderTagSync.options(folderType: "receiveencrypted"), .init(sendXattrs: false, syncXattrs: false))
    }

    func testFilterPermitsOnlyTheTagListAndTheEnrollmentFieldsMatchTheRecord() throws {
        var folder = SyncthingFolderConfigurationDTO(id: "f", label: "F", path: "/tmp/f", type: "sendreceive", devices: [])
        SyncthingCoordinator.applyFinderTagSync(to: &folder)
        let filter = try XCTUnwrap(folder.xattrFilter)
        XCTAssertEqual(filter.entries, [
            SyncthingXattrFilterEntryDTO(match: "com.apple.metadata:_kMDItemUserTags", permit: true),
            SyncthingXattrFilterEntryDTO(match: "*", permit: false)
        ])
        XCTAssertEqual(filter.maxSingleEntrySize, 4096)
        XCTAssertEqual(filter.maxTotalSize, 4096)

        // The helper's raw record writes the same values as the app's typed one.
        let fields = FinderTagSync.engineFields(folderType: "sendreceive")
        let data = try JSONSerialization.data(withJSONObject: ["xattrFilter": fields["xattrFilter"]!])
        struct Wrapper: Decodable { var xattrFilter: SyncthingXattrFilterDTO }
        XCTAssertEqual(try JSONDecoder().decode(Wrapper.self, from: data).xattrFilter, filter)
        XCTAssertEqual(fields["sendXattrs"] as? Bool, folder.sendXattrs)
        XCTAssertEqual(fields["syncXattrs"] as? Bool, folder.syncXattrs)
    }

    func testReconcileRewritesAFolderOnlyWhenItsTagOptionsDiffer() {
        let base = SyncthingFolderConfigurationDTO(id: "f", label: "F", path: "/tmp/f", type: "sendreceive", devices: [])
        var desired = base
        SyncthingCoordinator.applyFinderTagSync(to: &desired)

        // A folder written before DEC-0045, as the engine reports it.
        var engine = base
        engine.sendXattrs = false
        engine.syncXattrs = false
        engine.xattrFilter = SyncthingXattrFilterDTO(entries: [], maxSingleEntrySize: 1024, maxTotalSize: 4096)
        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: engine, desired: desired))

        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: desired, desired: desired),
                       "An unchanged folder is not re-PUT on every refresh")

        // The control folder sets no filter; the engine's defaults are not a change.
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: engine, desired: base))
    }

    func testFinishedItemsAreFilesAndFoldersWrittenWithoutAnError() {
        func event(_ id: Int, _ type: String, _ data: [String: SyncthingJSONValue]) -> SyncthingEventDTO {
            SyncthingEventDTO(id: id, type: type, time: Date(), data: .object(data))
        }
        let events = [
            event(1, "ItemFinished", ["folder": .string("f"), "item": .string("a.txt"), "type": .string("file"),
                                       "action": .string("metadata"), "error": .null]),
            event(2, "ItemFinished", ["folder": .string("f"), "item": .string("Album"), "type": .string("dir"),
                                       "action": .string("update"), "error": .null]),
            event(3, "ItemFinished", ["folder": .string("f"), "item": .string("b.txt"), "type": .string("file"),
                                       "action": .string("update"), "error": .string("no space")]),
            event(4, "ItemFinished", ["folder": .string("f"), "item": .string("c.txt"), "type": .string("file"),
                                       "action": .string("delete"), "error": .null]),
            event(5, "ItemStarted", ["folder": .string("f"), "item": .string("d.txt"), "type": .string("file"),
                                      "action": .string("update")]),
            event(6, "ItemFinished", ["folder": .string("f"), "item": .string("link"), "type": .string("symlink"),
                                       "action": .string("update"), "error": .null])
        ]
        let finished = FinderTagMirror.finishedItems(in: events)
        XCTAssertEqual(finished.map(\.path), ["a.txt", "Album"])
        XCTAssertEqual(finished.map(\.folderID), ["f", "f"])
    }

    func testOnlyARecordFromADeviceThatScansTagsChangesTheLocalCopy() throws {
        let tags = try Self.tagList(["Red\n6", "Work"])
        func record(_ darwin: [SyncthingXattrDTO]?, deleted: Bool = false) -> SyncthingFileRecordDTO {
            SyncthingFileRecordDTO(
                name: "a.txt", type: "FILE_INFO_TYPE_FILE", deleted: deleted,
                platform: SyncthingPlatformDataDTO(darwin: darwin.map(SyncthingXattrDataDTO.init(xattrs:)))
            )
        }
        let name = FinderTagSync.attributeName
        XCTAssertEqual(FinderTagMirror.change(for: record([SyncthingXattrDTO(name: name, value: tags)])), .set(tags))
        XCTAssertEqual(FinderTagMirror.change(for: record([])), .remove, "A Mac scanned and found no tags")
        XCTAssertNil(FinderTagMirror.change(for: record(nil)), "An iPhone's version says nothing about tags")
        XCTAssertNil(FinderTagMirror.change(for: SyncthingFileRecordDTO(name: "a.txt", type: "FILE_INFO_TYPE_FILE")))
        XCTAssertNil(FinderTagMirror.change(for: record([SyncthingXattrDTO(name: name, value: tags)], deleted: true)))
        XCTAssertNil(FinderTagMirror.change(for: nil))
        XCTAssertNil(FinderTagMirror.change(for: record([SyncthingXattrDTO(name: name, value: Data("not a plist".utf8))])))
        XCTAssertNil(FinderTagMirror.change(for: record([SyncthingXattrDTO(
            name: name, value: try Self.tagList((0..<60).map { "Tag \($0) " + String(repeating: "x", count: 90) })
        )])), "Larger than the filter allows")
        XCTAssertNil(FinderTagMirror.change(for: record([SyncthingXattrDTO(
            name: name, value: try PropertyListSerialization.data(fromPropertyList: ["k": 1], format: .binary, options: 0)
        )])), "Not a list of strings")
        // Other names a peer sends are never written; without the tag list it means "no tags".
        XCTAssertEqual(FinderTagMirror.change(for: record([SyncthingXattrDTO(name: "com.apple.quarantine", value: Data("q".utf8))])), .remove)
    }

    func testApplyWritesAndRemovesOnlyTheTagAttribute() throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.txt")
        try Data("content".utf8).write(to: file)
        let other = "com.example.keep"
        XCTAssertEqual(setxattr(file.path, other, "v", 1, 0, XATTR_NOFOLLOW), 0)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)

        let tags = try Self.tagList(["Blue\n4"])
        try FinderTagMirror.apply(.set(tags), to: file)
        XCTAssertEqual(FinderTagMirror.currentValue(at: file), tags)
        try FinderTagMirror.apply(.set(tags), to: file)
        try FinderTagMirror.apply(.remove, to: file)
        XCTAssertNil(FinderTagMirror.currentValue(at: file))
        try FinderTagMirror.apply(.remove, to: file)
        XCTAssertGreaterThan(getxattr(file.path, other, nil, 0, 0, XATTR_NOFOLLOW), 0, "Other attributes are kept")

        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(after[.modificationDate] as? Date, before[.modificationDate] as? Date)
        XCTAssertEqual(after[.size] as? Int, before[.size] as? Int)
        XCTAssertEqual(try Data(contentsOf: file), Data("content".utf8))
    }

    func testOnlyItemsInsideTheFolderWithoutSymbolicLinksAreResolved() throws {
        let scratch = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let root = scratch.appendingPathComponent("folder")
        let outside = scratch.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Album"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: root.appendingPathComponent("Album/a.txt"))
        try Data("o".utf8).write(to: outside.appendingPathComponent("o.txt"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("file-link"), withDestinationURL: outside.appendingPathComponent("o.txt")
        )

        XCTAssertEqual(FinderTagMirror.existingItemURL("Album/a.txt", under: root)?.lastPathComponent, "a.txt")
        XCTAssertEqual(FinderTagMirror.existingItemURL("Album", under: root)?.lastPathComponent, "Album")
        XCTAssertNil(FinderTagMirror.existingItemURL("link/o.txt", under: root))
        XCTAssertNil(FinderTagMirror.existingItemURL("file-link", under: root))
        XCTAssertNil(FinderTagMirror.existingItemURL("../outside/o.txt", under: root))
        XCTAssertNil(FinderTagMirror.existingItemURL("/etc/hosts", under: root))
        XCTAssertNil(FinderTagMirror.existingItemURL("Album/missing.txt", under: root))
        XCTAssertNil(FinderTagMirror.existingItemURL("Album/a.txt", under: root.appendingPathComponent("link")))
    }
}
