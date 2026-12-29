import Foundation
import PeerSyncKit
import SwiftUI
import XCTest
@testable import Mississipeer

/// Color groups (DEC-0042): storage, removal, headings and filters.
@MainActor
final class FolderGroupTests: XCTestCase {
    private let red = SyncFolderGroup.defaults[0]
    private let blue = SyncFolderGroup.defaults[4]

    // MARK: Storage

    func testOlderConfigurationGetsDefaultGroupsAndNoAssignments() throws {
        let json = #"{"version":2,"folders":[{"id":"\#(UUID().uuidString)","syncthingFolderID":"f","name":"Music","mode":"sendOnly"}]}"#
        let configuration = try JSONDecoder().decode(SyncConfiguration.self, from: Data(json.utf8))
        XCTAssertEqual(configuration.folderGroups, SyncFolderGroup.defaults)
        XCTAssertEqual(configuration.folderGroups.prefix(7).map(\.name), ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"])
        XCTAssertEqual(Set(configuration.folderGroups.map(\.id)).count, SyncFolderGroup.defaults.count)
        XCTAssertNil(configuration.folders.first?.groupID)
    }

    func testRemovingEveryGroupIsRemembered() throws {
        let saved = try JSONEncoder().encode(SyncConfiguration(folderGroups: []))
        XCTAssertEqual(try JSONDecoder().decode(SyncConfiguration.self, from: saved).folderGroups, [])
    }

    func testAssignmentsAreSavedAndShownWhileTheEngineIsStopped() async throws {
        let item = record("Music", mode: .sendReceive)
        let (coordinator, store) = try await makeCoordinator([item])

        try await coordinator.setFolderGroup(folderID: item.id, groupID: blue.id)
        var saved = try await store.load()
        XCTAssertEqual(saved.folders.first?.groupID, blue.id)
        let shown = await coordinator.snapshot()
        XCTAssertEqual(shown.folders.first?.groupID, blue.id)
        XCTAssertEqual(shown.folderGroups, SyncFolderGroup.defaults)

        // Only the group changed on the record.
        XCTAssertNotNil(saved.folders[0].groupChangedAt)
        saved.folders[0].groupID = nil
        saved.folders[0].groupChangedAt = nil
        XCTAssertEqual(saved.folders, [item])

        try await coordinator.setFolderGroup(folderID: item.id, groupID: UUID())
        saved = try await store.load()
        XCTAssertNil(saved.folders.first?.groupID, "An unknown group is no group")
    }

    func testRemovingAGroupKeepsItsFoldersAndOtherAssignments() async throws {
        var music = record("Music"), photos = record("Photos")
        music.groupID = red.id
        photos.groupID = blue.id
        let (coordinator, store) = try await makeCoordinator([music, photos])
        var renamed = blue
        renamed.name = "Pictures"

        try await coordinator.setFolderGroups([renamed])
        let saved = try await store.load()
        renamed.changedAt = saved.folderGroups.first?.changedAt
        XCTAssertNotNil(renamed.changedAt)
        XCTAssertEqual(saved.folderGroups, [renamed])
        XCTAssertEqual(saved.folders.map(\.name), ["Music", "Photos"])
        XCTAssertEqual(saved.folders.map(\.groupID), [nil, blue.id])
        let shown = await coordinator.snapshot()
        XCTAssertEqual(shown.folderGroups, [renamed])
    }

    func testAssigningAnUnknownFolderFails() async throws {
        let (coordinator, _) = try await makeCoordinator([])
        do {
            try await coordinator.setFolderGroup(folderID: UUID(), groupID: red.id)
            XCTFail("Expected a refusal")
        } catch SyncConfigurationError.missingFolder {}
    }

    func testHelperRewriteKeepsGroups() throws {
        var item = record("Music")
        item.groupID = red.id
        let original = try JSONEncoder().encode(SyncConfiguration(folders: [item], folderGroups: [red]))
        // The helper's model has neither key.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["folderGroups"] = nil
        var folders = try XCTUnwrap(object["folders"] as? [[String: Any]])
        folders[0]["groupID"] = nil
        object["folders"] = folders
        let merged = try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: original,
            in: JSONSerialization.data(withJSONObject: object),
            modelledKeys: ["version", "folders"],
            modelledFolderKeys: ["id", "name"]
        )
        let decoded = try JSONDecoder().decode(SyncConfiguration.self, from: merged)
        XCTAssertEqual(decoded.folderGroups, [red])
        XCTAssertEqual(decoded.folders.first?.groupID, red.id)
    }

    // MARK: List

    func testSectionsFollowGroupOrderWithNoGroupLastAndSkipEmptyGroups() {
        let rows = [row("A", nil), row("B", red.id), row("C", blue.id), row("D", red.id), row("E", UUID())]
        let sections = SyncFolderSection.sections(rows, groups: [blue, red, SyncFolderGroup.defaults[2]])
        XCTAssertEqual(sections.map(\.title), ["Blue", "Red", "No Group"])
        XCTAssertEqual(sections.map { $0.rows.map(\.folder.name) }, [["C"], ["B", "D"], ["A", "E"]])
    }

    func testFilters() {
        let rows = [row("A", nil), row("B", red.id), row("C", blue.id)]
        func names(_ filter: SyncFolderGroupFilter, _ groups: [SyncFolderGroup]) -> [String] {
            SyncFolderSection.sections(rows, groups: groups, filter: filter).flatMap(\.rows).map(\.folder.name)
        }
        XCTAssertEqual(names(.group(red.id), [red, blue]), ["B"])
        XCTAssertEqual(names(.ungrouped, [red, blue]), ["A"])
        XCTAssertEqual(names(.group(red.id), [blue]), ["C", "A", "B"], "A filter on a removed group shows everything")
    }

    func testCollapsedHeadingsRoundTrip() {
        var collapsed = CollapsedFolderGroups()
        collapsed.toggle("none")
        collapsed.toggle(red.id.uuidString)
        var restored = CollapsedFolderGroups(rawValue: collapsed.rawValue)
        XCTAssertTrue(restored.contains("none") && restored.contains(red.id.uuidString))
        restored.toggle("none")
        XCTAssertFalse(restored.contains("none"))
    }

    func testColorsRoundTripThroughHex() {
        for group in SyncFolderGroup.defaults {
            XCTAssertEqual(SyncFolderGroup.hex(from: group.color), group.colorHex)
        }
    }

    func testViewModelSendsOnlyRealChanges() async {
        let controller = MockSyncthingController()
        let viewModel = SyncViewModel(engine: MockSyncEngine(), controller: controller)
        var folder = row("A", red.id).folder
        await viewModel.setGroup(red.id, for: folder)
        await viewModel.setGroup(nil, for: folder)
        folder.isRemoteOnly = true
        await viewModel.setGroup(blue.id, for: folder)
        let requests = await controller.groupRequests
        XCTAssertEqual(requests.map(\.groupID), [nil])
    }

    // MARK: Between devices (DEC-0043)

    func testAnnouncementRoundTripAndMerge() throws {
        var sent = record("Music")
        XCTAssertNil(FolderColorAnnouncement(record: sent, groups: [red]), "Nothing chosen, nothing said")
        sent.groupID = red.id
        sent.groupChangedAt = 1_000
        var named = red
        named.name = "Films été"
        named.changedAt = 900
        let label = try XCTUnwrap(FolderColorAnnouncement(record: sent, groups: [named])).label()
        XCTAssertFalse(ShareJoinProof.isPendingLabel(label))
        let received = try XCTUnwrap(FolderColorAnnouncement(label: label))
        XCTAssertEqual(received.group, named)

        var local = record("Music")
        local.sharedWithSyncthingDeviceIDs = ["PEER"]
        var configuration = SyncConfiguration(folders: [local])
        XCTAssertFalse(configuration.merge(received, from: "STRANGER"), "Only a device that has the folder")
        XCTAssertTrue(configuration.merge(received, from: "PEER"))
        XCTAssertEqual(configuration.folders[0].groupID, red.id)
        XCTAssertEqual(configuration.folderGroups[0].name, "Films été")
        XCTAssertEqual(configuration.folderGroups.count, SyncFolderGroup.defaults.count)
        XCTAssertFalse(configuration.merge(received, from: "PEER"), "The same news twice changes nothing")
    }

    func testTheNewestChoiceWinsAndARemovedGroupStaysRemoved() throws {
        let custom = SyncFolderGroup(id: UUID(), name: "Work", colorHex: "112233", changedAt: 10)
        var sent = record("Music")
        sent.groupID = custom.id
        sent.groupChangedAt = 100
        let old = try XCTUnwrap(FolderColorAnnouncement(record: sent, groups: [custom]))

        var local = record("Music")
        local.sharedWithSyncthingDeviceIDs = ["PEER"]
        local.groupChangedAt = 200
        var configuration = SyncConfiguration(folders: [local], folderGroups: [red])
        XCTAssertFalse(configuration.merge(old, from: "PEER"))
        XCTAssertEqual(configuration.folderGroups, [red])

        sent.groupChangedAt = 300
        XCTAssertTrue(configuration.merge(try XCTUnwrap(FolderColorAnnouncement(record: sent, groups: [custom])), from: "PEER"))
        XCTAssertEqual(configuration.folderGroups, [red, custom])
        XCTAssertEqual(configuration.folders[0].groupID, custom.id)

        sent.groupID = nil
        sent.groupChangedAt = 400
        XCTAssertTrue(configuration.merge(try XCTUnwrap(FolderColorAnnouncement(record: sent, groups: [custom])), from: "PEER"))
        XCTAssertNil(configuration.folders[0].groupID, "No Group travels too")
        XCTAssertEqual(FolderColorAnnouncement.stamp(after: 5_000, now: Date(timeIntervalSince1970: 1)), 5_001, "A slow clock still wins")
    }

    func testMalformedAnnouncementsAreRefused() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func accepts(name: String = "Work", color: String = "112233", at changedAt: Int64 = 1_000) throws -> Bool {
            var sent = record("Music")
            let group = SyncFolderGroup(id: UUID(), name: name, colorHex: color, changedAt: 1)
            sent.groupID = group.id
            sent.groupChangedAt = changedAt
            let label = try XCTUnwrap(FolderColorAnnouncement(record: sent, groups: [group])).label()
            return FolderColorAnnouncement(label: label, now: now) != nil
        }
        XCTAssertTrue(try accepts())
        XCTAssertFalse(try accepts(name: "  "))
        XCTAssertFalse(try accepts(name: "a\nb"))
        XCTAssertFalse(try accepts(color: "red"))
        XCTAssertFalse(try accepts(at: 0))
        let day = FolderColorAnnouncement.maximumClockLead
        XCTAssertTrue(try accepts(at: FolderColorAnnouncement.milliseconds(now) + day))
        XCTAssertFalse(try accepts(at: FolderColorAnnouncement.milliseconds(now) + day + 1))
        XCTAssertNil(FolderColorAnnouncement(label: "Holiday photos"))
        XCTAssertNil(FolderColorAnnouncement(label: "mississipeer-color:" + String(repeating: "A", count: 4_000)))
    }

    // MARK: Helpers

    private func record(_ name: String, mode: SyncFolderMode = .sendOnly) -> ManagedSyncFolderRecord {
        ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: name.lowercased(), libraryID: nil, name: name, localURL: nil,
            mode: mode, sharedWithSyncthingDeviceIDs: [], isControlFolder: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    func testRowShowsTheDirectionOnlyWhereTheFolderIsSyncedHere() {
        var here = row("Here", nil)
        for mode in SyncFolderMode.allCases {
            here.folder.mode = mode
            XCTAssertEqual(here.direction, mode)
        }
        var elsewhere = here, notSynced = here
        elsewhere.source = .remote
        notSynced.source = .localOnly
        XCTAssertNil(elsewhere.direction)
        XCTAssertNil(notSynced.direction)
        XCTAssertEqual(Set(SyncFolderMode.allCases.map(\.symbol)).count, 3)
    }

    private func row(_ name: String, _ groupID: UUID?) -> UnifiedSyncFolderRow {
        UnifiedSyncFolderRow(folder: SyncFolder(
            id: UUID(), syncthingFolderID: name, libraryID: nil, name: name, localURL: nil, mode: .sendOnly,
            health: .healthy, progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [],
            conflictCount: 0, isPaused: false, isRemoteOnly: false, groupID: groupID
        ), source: .synced, library: nil)
    }

    private func makeCoordinator(_ records: [ManagedSyncFolderRecord]) async throws -> (SyncthingCoordinator, SyncConfigurationStore) {
        let root = TestScratch.makeDirectory()
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
        try await store.save(SyncConfiguration(folders: records))
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("identity.json")),
            serviceManager: StoppedGroupService(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("manifest-state.json")
            )
        )
        return (coordinator, store)
    }
}

private actor StoppedGroupService: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}

#if os(macOS)
extension RealSyncthingIntegrationTests {
    /// Two coordinators on two real engines that only share one folder: no
    /// pairing and no control folder, as after joining with a share key.
    func testFolderColorsTravelBothWaysBetweenRealEngines() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: project.appendingPathComponent(".build/run-real-syncthing-integration").path) else {
            throw XCTSkip("Run Scripts/test-real-syncthing.sh to enable the real-daemon suite.")
        }
        let binary = project.appendingPathComponent("Vendor/Syncthing/syncthing")
        let root = TestScratch.makeDirectory()
        let base = Int.random(in: 30000...45000)
        var processes: [Process] = []
        defer {
            processes.forEach { $0.terminate() }
            processes.forEach { $0.waitUntilExit() }
        }

        func launch(_ name: String, port: Int) async throws -> (runtime: SyncthingRuntimeInfo, client: SyncthingRESTClient, id: String) {
            let process = Process()
            process.executableURL = binary
            process.arguments = [
                "serve", "--home=\(root.appendingPathComponent(name + "-home").path)", "--gui-address=127.0.0.1:\(port)",
                "--gui-apikey=key", "--no-browser", "--no-port-probing", "--no-restart", "--no-upgrade"
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            processes.append(process)
            let runtime = SyncthingRuntimeInfo(
                apiBaseURL: URL(string: "http://127.0.0.1:\(port)")!, apiKey: "key", processIdentifier: nil,
                version: nil, startedAt: Date(), syncPort: port + 1
            )
            let client = SyncthingRESTClient { runtime }
            for _ in 0..<120 {
                if (try? await client.health()) != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            try await client.patchOptions(SyncthingOptionsDTO(
                listenAddresses: ["tcp://127.0.0.1:\(port + 1)"], relaysEnabled: false, localAnnounceEnabled: false,
                globalAnnounceEnabled: false, natEnabled: false
            ))
            return (runtime, client, try await client.systemStatus().myID)
        }

        let mac = try await launch("mac", port: base)
        let phone = try await launch("phone", port: base + 10)
        try await mac.client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: phone.id, name: "Phone", addresses: ["tcp://127.0.0.1:\(base + 11)"]
        ))
        try await phone.client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: mac.id, name: "Mac", addresses: ["tcp://127.0.0.1:\(base + 1)"]
        ))

        func coordinator(
            _ name: String, _ runtime: SyncthingRuntimeInfo, peer: String, mode: SyncFolderMode
        ) async throws -> (SyncthingCoordinator, SyncConfigurationStore, UUID) {
            let home = root.appendingPathComponent(name, isDirectory: true)
            let folder = home.appendingPathComponent("Music", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let record = ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: "music", libraryID: nil, name: "Music", localURL: folder, mode: mode,
                sharedWithSyncthingDeviceIDs: [peer], isControlFolder: false, createdAt: Date()
            )
            let store = SyncConfigurationStore(fileURL: home.appendingPathComponent("configuration.json"))
            try await store.save(SyncConfiguration(folders: [record]))
            let coordinator = SyncthingCoordinator(
                configurationStore: store,
                identityStore: DeviceIdentityStore(localTestIdentityFileURL: home.appendingPathComponent("identity.json")),
                serviceManager: RunningGroupService(info: runtime),
                indexer: MockMediaLibraryIndexer(),
                manifestRepository: SignedManifestRepository(
                    directoryURL: home.appendingPathComponent("manifests", isDirectory: true),
                    sequenceStateURL: home.appendingPathComponent("manifest-state.json")
                )
            )
            _ = await coordinator.snapshot()
            return (coordinator, store, record.id)
        }
        let (macApp, macStore, macFolder) = try await coordinator("mac", mac.runtime, peer: phone.id, mode: .sendOnly)
        let (phoneApp, phoneStore, phoneFolder) = try await coordinator("phone", phone.runtime, peer: mac.id, mode: .receiveOnly)

        // Only the event loops may notice the change: nothing here refreshes.
        func waitForGroup(_ id: UUID?, name: String? = nil, in store: SyncConfigurationStore, _ message: String) async throws {
            for _ in 0..<120 {
                let saved = try await store.load()
                if saved.folders.first?.groupID == id, saved.folders.first?.groupChangedAt != nil,
                   name == nil || saved.folderGroups.contains(where: { $0.id == id && $0.name == name }) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail(message)
        }

        let blue = SyncFolderGroup.defaults[4], red = SyncFolderGroup.defaults[0]
        try await macApp.setFolderGroup(folderID: macFolder, groupID: blue.id)
        try await waitForGroup(blue.id, in: phoneStore, "The phone never learned the color")
        let shown = await phoneApp.snapshot()
        XCTAssertEqual(shown.pendingFolders, [], "An announcement is never offered as a folder")
        XCTAssertEqual(shown.folders.map(\.name), ["Music"])

        try await phoneApp.setFolderGroup(folderID: phoneFolder, groupID: red.id)
        try await waitForGroup(red.id, in: macStore, "A receive-only device's choice never came back")

        var groups = SyncFolderGroup.defaults
        groups[0].name = "Films"
        try await macApp.setFolderGroups(groups)
        try await waitForGroup(red.id, name: "Films", in: phoneStore, "The new name never arrived")

        try await macApp.setFolderGroup(folderID: macFolder, groupID: nil)
        try await waitForGroup(nil, in: phoneStore, "No Group never arrived")

        // Settled: an unchanged color is not announced again.
        try await Task.sleep(for: .seconds(2))
        let before = try await mac.client.folders().filter { $0.id.hasPrefix(FolderColorAnnouncement.folderIDPrefix) }
        XCTAssertEqual(before.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: before.first?.path ?? "/"), "No directory is created")
        let mark = try await phone.client.events(since: 0, timeout: 1).last?.id ?? 0
        await macApp.refresh()
        await macApp.refresh()
        try await Task.sleep(for: .seconds(1))
        let later = try await phone.client.events(since: mark, timeout: 1).filter { $0.type == "PendingFoldersChanged" }
        XCTAssertEqual(later.count, 0, "Refreshing must not announce again")

        // A folder that is no longer shared is no longer announced.
        _ = try await macStore.update { $0.folders[0].sharedWithSyncthingDeviceIDs = [] }
        await macApp.refresh()
        let after = try await mac.client.folders().filter { $0.id.hasPrefix(FolderColorAnnouncement.folderIDPrefix) }
        XCTAssertEqual(after.count, 0)
    }
}

private actor RunningGroupService: BackgroundSyncServiceManaging {
    let info: SyncthingRuntimeInfo
    init(info: SyncthingRuntimeInfo) { self.info = info }
    func state() async -> BackgroundServiceState { .running }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo { info }
    func openApprovalSettings() async {}
}
#endif
