#if os(macOS)
import AppKit
import Foundation
import PeerSyncKit
import SwiftUI
import XCTest
@testable import Mississipeer

/// Adding and accepting several folders at once (DEC-0048).
@MainActor
final class FolderBatchTests: XCTestCase {
    private func make(_ paths: [String]) throws -> URL {
        let root = SyncPathValidator.canonical(TestScratch.makeDirectory())
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        return root
    }

    func testAPlaceThatHoldsProjectsIsOpenedAndASingleProjectIsNot() throws {
        let root = try make(["XCODE/A/Package.swift", "XCODE/B/.git/HEAD", "XCODE/Notes/a.txt", "XCODE/loose.pdf",
                             "XCODE/Tool.app/Contents/Info.plist", "Mono/package.json", "Mono/a/.git/HEAD", "Mono/b/.git/HEAD", "Music/a.mp3"])
        let place = root.appendingPathComponent("XCODE")
        let candidate = FolderImportScan.candidate(place, synced: [])
        XCTAssertEqual(candidate.inner.map(\.lastPathComponent), ["A", "B", "Notes"])
        XCTAssertEqual(candidate.looseFiles, 2)
        XCTAssertTrue(FolderImportScan.candidate(root.appendingPathComponent("Mono"), synced: []).inner.isEmpty)

        let rows = FolderImportScan.rows(for: [place, root.appendingPathComponent("Music"), place], synced: [place.appendingPathComponent("B")])
        XCTAssertEqual(rows.map(\.name), ["A", "B", "Notes", "Music"])
        XCTAssertEqual(rows.map(\.isProject), [true, true, false, false])
        XCTAssertEqual(rows.map(\.problem), [nil, "Already synced", nil, nil])
        XCTAssertEqual(FolderImportScan.rows(for: [place], synced: [place.appendingPathComponent("B")], opensContainers: false).map(\.problem),
                       ["Overlaps a synced folder"])
        XCTAssertFalse(FolderImportScan.isFolder(place.appendingPathComponent("Tool.app")))
        XCTAssertFalse(FolderImportScan.isFolder(place.appendingPathComponent("loose.pdf")))
    }

    /// The URL of a folder made before the folder exists has no slash at its end,
    /// and it is still the same folder.
    func testOneFolderHasOneCanonicalForm() throws {
        let root = TestScratch.makeDirectory()
        let before = root.appendingPathComponent("New")
        try FileManager.default.createDirectory(at: before, withIntermediateDirectories: true)
        let after = URL(fileURLWithPath: before.path)
        XCTAssertEqual(SyncPathValidator.canonical(before), SyncPathValidator.canonical(after))
        XCTAssertThrowsError(try SyncPathValidator.validate(before, against: [after])) {
            guard case SyncConfigurationError.duplicateFolder = $0 else { return XCTFail("\($0)") }
        }
    }

    func testOverlapsAreFoundAcrossNamesThatSortBetween() {
        func urls(_ paths: String...) -> [URL] { paths.map { URL(fileURLWithPath: $0) } }
        XCTAssertTrue(FolderImportScan.overlaps(urls("/p/a", "/p/a b", "/p/a/c")))
        XCTAssertFalse(FolderImportScan.overlaps(urls("/p/a", "/p/ab", "/p/b")))
    }

    func testOfferedFoldersFindTheCopiesAlreadyHere() throws {
        // A leading space is part of the name of one of the owner's projects.
        let parent = try make([" PANDALINGO/.git/HEAD", "Old/a.txt", "File"])
        try FileManager.default.createDirectory(at: parent.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: parent.appendingPathComponent("Link"), withDestinationURL: try make(["x"]))
        func offer(_ name: String) -> PendingFolder { PendingFolder(syncthingFolderID: UUID().uuidString, name: name, offeredBySyncthingDeviceID: "D") }
        let names = [" PANDALINGO", "Old", "Empty", "New 熊猫", "../../etc", "File", "Link", "old", ".hidden"]
        let plans = FolderAcceptPlan.plans(for: names.map(offer), in: parent, synced: [])
        XCTAssertEqual(plans.prefix(4).map(\.hasExistingFiles), [true, true, false, false])
        XCTAssertEqual(plans.prefix(4).map(\.isProject), [true, false, false, false])
        XCTAssertEqual(plans.prefix(4).map(\.problem), [nil, nil, nil, nil])
        XCTAssertEqual(plans[0].destination.lastPathComponent, " PANDALINGO")
        for plan in plans where plan.problem == nil {
            XCTAssertEqual(plan.destination.deletingLastPathComponent().path, parent.path, "Always directly inside the chosen place")
        }
        XCTAssertNotNil(plans[5].problem)
        XCTAssertNotNil(plans[6].problem)
        XCTAssertNotNil(plans[7].problem, "Two offers must not share one folder")
        XCTAssertEqual(plans[8].destination.lastPathComponent, "hidden")
        XCTAssertNotNil(FolderAcceptPlan.plans(for: [offer("Old")], in: parent, synced: [parent.appendingPathComponent("Old")])[0].problem)
    }

    /// Every load reads the whole media index, which takes seconds in a large
    /// library, so its number must not grow with the folders.
    func testTheMediaIndexIsReadAFewTimesHoweverManyFoldersAreAdded() async throws {
        let names = (0..<12).map { "Folder \($0)" }
        let root = try make(names.map { "\($0)/Track.mp3" })
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("state/configuration.json"))
        let database = CountingDatabase()
        let indexer = LocalMediaLibraryIndexer(
            database: database, scanner: AVFoundationMediaScanner(extractor: BatchMetadataExtractor()),
            access: SecurityScopedLibraryAccess(), configurationStore: store
        )
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("state/identity.json")),
            serviceManager: StoppedBatchService(), indexer: indexer,
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("state/manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("state/manifest-state.json")
            )
        )
        let failures = await coordinator.addFolders(names.map { FolderAddition(url: root.appendingPathComponent($0)) })
        XCTAssertEqual(failures, [])
        let folders = try await store.load().folders
        XCTAssertEqual(Set(folders.compactMap(\.libraryID)).count, 12, "Each folder has its own library")

        for _ in 0..<100 {
            if await indexer.currentState().mediaItems.count == 12 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let items = await indexer.currentState().mediaItems
        XCTAssertEqual(items.count, 12, "Media is still found, after the folders were added")

        await database.reset()
        await coordinator.refresh()
        let refreshLoads = await database.loads
        XCTAssertEqual(refreshLoads, 0, "A refresh does not read the index when no folder changed")
        await database.reset()
        let more = try make((0..<12).map { "More \($0)/Track.mp3" })
        _ = await coordinator.addFolders((0..<12).map { FolderAddition(url: more.appendingPathComponent("More \($0)")) })
        let batchLoads = await database.loads
        XCTAssertEqual(batchLoads, 0, "The libraries are read once, at the start")
    }

    func testFailuresAreSummedUpInPlainWords() {
        XCTAssertNil(FolderBatchFailure.summary([], of: 3))
        let failures = (1...7).map { FolderBatchFailure(name: "F\($0)", message: "No.") }
        let text = FolderBatchFailure.summary(failures, of: 9) ?? ""
        XCTAssertTrue(text.hasPrefix("7 of 9 folders could not be added.\nF1: No."))
        XCTAssertTrue(text.hasSuffix("And 2 more."))
    }

    // MARK: Colors

    func testSavedGroupsGetTheNewColorsOnceAndRemovedOnesStayAway() throws {
        XCTAssertEqual(SyncFolderGroup.defaults.count, 16)
        XCTAssertEqual(Set(SyncFolderGroup.defaults.map(\.id)).count, 16)
        XCTAssertEqual(Set(SyncFolderGroup.defaults.map(\.colorHex)).count, 16)
        let red = SyncFolderGroup.defaults[0], pink = SyncFolderGroup.defaults[7]

        // As saved by the version before, with six groups removed and one renamed.
        var renamed = red
        renamed.name = "Films"
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncConfiguration(folderGroups: [renamed]))) as? [String: Any])
        object["folderGroupPalette"] = nil
        var upgraded = try JSONDecoder().decode(SyncConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(upgraded.folderGroups.map(\.name).prefix(2), ["Films", "Pink"])
        XCTAssertEqual(upgraded.folderGroups.count, 10, "The removed first colors do not come back")

        upgraded.folderGroups.removeAll { $0.id == pink.id }
        let again = try JSONDecoder().decode(SyncConfiguration.self, from: JSONEncoder().encode(upgraded))
        XCTAssertEqual(again.folderGroups, upgraded.folderGroups)

        object["folderGroups"] = [Any]()
        let none = try JSONDecoder().decode(SyncConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(none.folderGroups, [])
        XCTAssertEqual(SyncFolderGroup.unusedColorHex(among: [red]), "FF9500")
        // The default colors are groups from the start, so new groups must
        // differ from them and from each other.
        var groups = SyncFolderGroup.defaults
        for _ in 0..<10 {
            groups.append(SyncFolderGroup(id: UUID(), name: "New", colorHex: SyncFolderGroup.unusedColorHex(among: groups)))
        }
        XCTAssertEqual(Set(groups.map(\.colorHex)).count, groups.count)
        XCTAssertTrue(groups.allSatisfy { $0.colorHex.count == 6 && Int($0.colorHex, radix: 16) != nil })
    }

    // MARK: Layout

    /// Draws the sheets, so a layout that cannot be built fails here. The
    /// pictures stay in the test scratch directory.
    func testSheetsRender() throws {
        let root = try make(["XCODE/PandaVJ/Package.swift", "XCODE/Pandja/.git/HEAD", "XCODE/Notes/a.txt"])
        let place = root.appendingPathComponent("XCODE")
        let synced = [place.appendingPathComponent("Pandja")]
        let device = PairedDevice(
            id: UUID(), name: "Mac mini", role: .fullLibrary, platform: .macOS, capabilities: [], trustState: .trusted,
            connectionState: .online, lastSeen: nil, hostedBytes: 0
        )
        let add = FolderImportView(
            request: FolderImportRequestItem(urls: [place]), synced: synced, groups: SyncFolderGroup.defaults, devices: [device],
            rows: FolderImportScan.rows(for: [place], synced: synced), onAdd: { _, _ in }, onClose: {}
        )
        let offers = ["PandaVJ", "New Project"].map { PendingFolder(syncthingFolderID: $0, name: $0, offeredBySyncthingDeviceID: "D") }
        let accept = FolderAcceptView(
            request: FolderAcceptRequest(folders: offers, parent: place), synced: [],
            plans: FolderAcceptPlan.plans(for: offers, in: place, synced: []), onAccept: { _ in }, onClose: {}
        )
        var folder = SyncFolder(
            id: UUID(), syncthingFolderID: "p", libraryID: nil, name: "PandaVJ", localURL: place, mode: .sendReceive, health: .healthy,
            progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: 0, isPaused: false, isRemoteOnly: false
        )
        folder.project = ProjectFolderSettings(skippedPaths: ["build"], savesGitHistory: true)
        let project = ProjectFolderView(folder: folder, suggestions: [
            .init(path: "build", bytes: 1_066_000_000, files: 10_056, caution: nil, isPlainOutput: true),
            .init(path: "SongBench/Best Of", bytes: 392_000_000, files: 34, caution: .recordings(34))
        ], onSave: { _ in }, onClose: {})
        let output = TestScratch.root.appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, view) in [("add", AnyView(add)), ("accept", AnyView(accept)), ("project", AnyView(project))] {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            XCTAssertGreaterThan(host.frame.height, 500, name)
            let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            try picture.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("folder-batch-\(name).png"))
        }
    }
}

private actor CountingDatabase: AppDatabase {
    private let base = InMemoryAppDatabase(snapshot: AppSnapshot(
        libraries: [], mediaItems: [], playbackStates: [:], playlists: [], devices: [], downloads: []
    ))
    private(set) var loads = 0
    func reset() { loads = 0 }
    func loadSnapshot() async throws -> AppSnapshot { loads += 1; return try await base.loadSnapshot() }
    func loadLibraries() async throws -> [Library] { loads += 1; return try await base.loadLibraries() }
    func loadMediaItems(libraryID: UUID) async throws -> [MediaItem] { try await base.loadMediaItems(libraryID: libraryID) }
    func loadPlayedItems() async throws -> [MediaItem] { try await base.loadPlayedItems() }
    func saveSnapshot(_ snapshot: AppSnapshot) async throws { try await base.saveSnapshot(snapshot) }
    func loadPlaylists() async throws -> [Playlist] { try await base.loadPlaylists() }
    func upsertPlaylist(_ playlist: Playlist) async throws { try await base.upsertPlaylist(playlist) }
    func deletePlaylist(id: UUID) async throws { try await base.deletePlaylist(id: id) }
    func upsertLibrary(_ library: Library) async throws { try await base.upsertLibrary(library) }
    func updateMediaIndex(for library: Library, changed: [MediaItem], removed: Set<UUID>) async throws {
        try await base.updateMediaIndex(for: library, changed: changed, removed: removed)
    }
    func removeLibrary(id: UUID) async throws { try await base.removeLibrary(id: id) }
    func playbackState(for mediaItemID: UUID) async throws -> PlaybackState? { try await base.playbackState(for: mediaItemID) }
    func savePlaybackState(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        try await base.savePlaybackState(state, for: mediaItemID)
    }
}

private struct BatchMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool { URL.pathExtension == "mp3" }
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(duration: 60, playbackKind: .audio)
    }
}

private actor StoppedBatchService: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .disabled }
    func setEnabled(_ enabled: Bool) async throws {}
    func runtime() async throws -> SyncthingRuntimeInfo { throw BackgroundSyncServiceError.notRunning }
    func openApprovalSettings() async {}
}
#endif
