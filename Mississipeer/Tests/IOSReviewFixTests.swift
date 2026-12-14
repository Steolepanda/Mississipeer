import CoreGraphics
import Foundation
import ImageIO
import PeerSyncKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Mississipeer

/// Portable checks for the 2026-10-03 iPhone/iPad review fixes (DEC-0021).
/// They run on the macOS host; the iOS-only call sites are exercised by the
/// iOS builds and remain subject to physical-device acceptance.
final class IOSReviewFixTests: XCTestCase {
    func testInactiveScenePhaseKeepsForegroundIntent() {
        XCTAssertEqual(ApplicationScenePolicy.foregroundIntent(for: .active), true)
        XCTAssertEqual(ApplicationScenePolicy.foregroundIntent(for: .background), false)
        XCTAssertNil(ApplicationScenePolicy.foregroundIntent(for: .inactive))
    }

    func testKeychainGroupRequiresExpandedTeamPrefix() {
        XCTAssertEqual(
            KeychainAccessGroup.normalized("ABCDE12345.com.steolepanda.mississipeer.shared"),
            "ABCDE12345.com.steolepanda.mississipeer.shared"
        )
        for rejected in [
            nil, "", "   ",
            "com.steolepanda.mississipeer.shared",
            ".com.steolepanda.mississipeer.shared",
            "$(AppIdentifierPrefix)com.steolepanda.mississipeer.shared",
            "A.B.com.steolepanda.mississipeer.shared",
            "ABCDE12345.com.example.other"
        ] {
            XCTAssertNil(KeychainAccessGroup.normalized(rejected), String(describing: rejected))
        }
    }

    func testContainerPathRebasesOntoTheCurrentContainer() {
        let old = "8F1C2B3A-1111-2222-3333-444455556666"
        let new = "0A0B0C0D-AAAA-BBBB-CCCC-DDDDEEEEFFFF"
        let home = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/\(new)", isDirectory: true)
        let folder = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/\(old)/Documents/Music", isDirectory: true)
        let file = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/\(old)/Documents/Music/a b.m4a")

        let rebasedFolder = ApplicationContainerPath.rebase(folder, toContainerHome: home)
        XCTAssertEqual(rebasedFolder.path, "/private/var/mobile/Containers/Data/Application/\(new)/Documents/Music")
        XCTAssertTrue(rebasedFolder.hasDirectoryPath)
        let rebasedFile = ApplicationContainerPath.rebase(file, toContainerHome: home)
        XCTAssertEqual(rebasedFile.lastPathComponent, "a b.m4a")
        XCTAssertFalse(rebasedFile.hasDirectoryPath)

        let current = home.appendingPathComponent("Documents/Video", isDirectory: true)
        XCTAssertEqual(ApplicationContainerPath.rebase(current, toContainerHome: home), current)

        let simulatorHome = URL(fileURLWithPath:
            "/Users/me/Library/Developer/CoreSimulator/Devices/X/data/Containers/Data/Application/\(new)")
        let simulatorFile = URL(fileURLWithPath:
            "/Users/me/Library/Developer/CoreSimulator/Devices/X/data/Containers/Data/Application/\(old)/Documents/a.mp4")
        XCTAssertEqual(
            ApplicationContainerPath.rebase(simulatorFile, toContainerHome: simulatorHome).path,
            simulatorHome.path + "/Documents/a.mp4"
        )
    }

    func testContainerPathLeavesNonContainerPathsUnchanged() {
        let macHome = URL(fileURLWithPath: "/Users/me", isDirectory: true)
        let macFolder = URL(fileURLWithPath: "/Volumes/Media/Music", isDirectory: true)
        let sandbox = URL(fileURLWithPath: "/Users/me/Library/Containers/com.example/Data/Music", isDirectory: true)
        let containerHome = URL(fileURLWithPath:
            "/var/mobile/Containers/Data/Application/0A0B0C0D-AAAA-BBBB-CCCC-DDDDEEEEFFFF")
        XCTAssertEqual(ApplicationContainerPath.rebase(macFolder, toContainerHome: macHome), macFolder)
        XCTAssertEqual(ApplicationContainerPath.rebase(macFolder, toContainerHome: containerHome), macFolder)
        XCTAssertEqual(ApplicationContainerPath.rebase(sandbox, toContainerHome: containerHome), sandbox)
        XCTAssertNil(ApplicationContainerPath.containerComponents(of: URL(string: "https://example.invalid/a")!))
        #if os(macOS)
        XCTAssertNil(ApplicationContainerPath.currentHome)
        XCTAssertEqual(ApplicationContainerPath.rebasedForCurrentContainer(macFolder), macFolder)
        #endif
    }

    func testDisplayLabelNeverExposesTheContainerPath() {
        let id = "0A0B0C0D-AAAA-BBBB-CCCC-DDDDEEEEFFFF"
        let home = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/\(id)", isDirectory: true)
        let inside = home.appendingPathComponent("Documents/Music", isDirectory: true)
        let provider = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Films")

        XCTAssertEqual(ApplicationContainerPath.displayLabel(for: inside, home: home), "On this device › Documents/Music")
        XCTAssertEqual(ApplicationContainerPath.displayLabel(for: home, home: home), "On this device")
        XCTAssertEqual(ApplicationContainerPath.displayLabel(for: provider, home: home), "Films")
        XCTAssertEqual(ApplicationContainerPath.displayLabel(for: provider, home: nil), provider.path)
        XCTAssertNil(ApplicationContainerPath.displayLabel(for: nil, home: home))
    }

    func testResumePositionIsClampedOnlyToAKnownDuration() {
        XCTAssertEqual(PlaybackResumePolicy.clampedPosition(42, duration: 0), 42)
        XCTAssertEqual(PlaybackResumePolicy.clampedPosition(42, duration: 30), 30)
        XCTAssertEqual(PlaybackResumePolicy.clampedPosition(12, duration: 30), 12)
        XCTAssertEqual(PlaybackResumePolicy.clampedPosition(-5, duration: 30), 0)
        XCTAssertEqual(PlaybackResumePolicy.clampedPosition(.nan, duration: 30), 0)
        XCTAssertEqual(PlaybackResumePolicy.clampedPosition(42, duration: .infinity), 42)
    }

    @MainActor
    func testUnknownIndexedDurationKeepsTheSavedResumePosition() async throws {
        let root = TestScratch.makeDirectory()
        let file = root.appendingPathComponent("unreadable.m4a")
        try Data("not decodable audio".utf8).write(to: file)
        let item = MediaItem(id: UUID(), libraryID: nil, source: .downloaded, title: "Unknown length",
                             fileName: file.lastPathComponent, relativePath: file.lastPathComponent,
                             mediaKind: MediaPlaybackKind.audio.mediaKind, playbackKind: .audio,
                             duration: 0, fileSize: 19, localURL: file, isAvailableLocally: true,
                             hostedByDeviceIDs: [], playbackPosition: 0)
        let store = MockPlaybackStateStore()
        var saved = PlaybackState.empty
        saved.mediaItemID = item.id
        saved.position = 42
        try await store.save(saved, for: item.id)
        let service = MediaPlayerService(stateStore: store)

        await service.load(item)

        XCTAssertEqual(service.playbackState.position, 42, accuracy: 0.001)
        await service.stop()
        let persisted = try await store.state(for: item.id)
        XCTAssertEqual(persisted?.position ?? 0, 42, accuracy: 0.001)
    }

    func testLibraryRescanTriggersOnlyWhenAFolderFinishesSyncing() {
        let date = Date(timeIntervalSince1970: 1)
        func stateChanged(_ id: Int, folder: String, from: String, to: String) -> SyncthingEventDTO {
            SyncthingEventDTO(id: id, globalID: nil, type: "StateChanged", time: date, data: .object([
                "folder": .string(folder), "from": .string(from), "to": .string(to)
            ]))
        }
        let events = [
            stateChanged(1, folder: "pulled", from: "syncing", to: "idle"),
            stateChanged(2, folder: "scanned", from: "scanning", to: "idle"),
            stateChanged(3, folder: "started", from: "idle", to: "syncing"),
            SyncthingEventDTO(id: 4, globalID: nil, type: "FolderSummary", time: date, data: .object([
                "folder": .string("summary"), "from": .string("syncing"), "to": .string("idle")
            ])),
            SyncthingEventDTO(id: 5, globalID: nil, type: "StateChanged", time: date, data: nil),
            stateChanged(6, folder: "pulled", from: "syncing", to: "idle")
        ]
        XCTAssertEqual(SyncthingLibraryRescanTrigger.folderIDsFinishingSync(in: events), ["pulled"])
        #if os(macOS)
        XCTAssertFalse(SyncthingLibraryRescanTrigger.isPlatformDefault)
        #else
        XCTAssertTrue(SyncthingLibraryRescanTrigger.isPlatformDefault)
        #endif
    }

    #if os(iOS)
    func testIOSIndexesSyncRegisteredFoldersOnlyInsideManagedRoot() async throws {
        let fileManager = FileManager.default
        let managedRoot = try ManagedFolderRoot.makeDestination(
            named: "Media Index Test",
            fileManager: fileManager
        )
        defer { try? fileManager.removeItem(at: managedRoot) }
        let mediaFile = managedRoot.appendingPathComponent("clip.mediafixture")
        try Data("fixture".utf8).write(to: mediaFile)

        let outsideRoot = TestScratch.makeDirectory()
        defer { try? fileManager.removeItem(at: outsideRoot) }
        let outsideFile = outsideRoot.appendingPathComponent("outside.mediafixture")
        try Data("fixture".utf8).write(to: outsideFile)

        let configurationStore = SyncConfigurationStore(
            fileURL: TestScratch.makeDirectory().appendingPathComponent("configuration.json")
        )
        _ = try await configurationStore.update { configuration in
            configuration.folders.append(contentsOf: [managedRoot, outsideRoot].enumerated().map { index, root in
                ManagedSyncFolderRecord(
                    id: UUID(),
                    syncthingFolderID: "ios-media-index-\(index)",
                    libraryID: nil,
                    name: root.lastPathComponent,
                    localURL: root,
                    mode: .receiveOnly,
                    sharedWithSyncthingDeviceIDs: [],
                    isControlFolder: false,
                    createdAt: Date()
                )
            })
        }
        let indexer = LocalMediaLibraryIndexer(
            database: InMemoryAppDatabase(snapshot: .empty),
            scanner: AVFoundationMediaScanner(extractor: ManagedFolderMetadataExtractor()),
            access: SecurityScopedLibraryAccess(),
            configurationStore: configurationStore
        )

        await indexer.start()
        await indexer.addFolders(at: [managedRoot, outsideRoot])
        let state = await indexer.currentState()

        XCTAssertEqual(state.libraries.count, 1)
        XCTAssertEqual(state.libraries.first?.rootURL.map(SyncPathValidator.canonical), SyncPathValidator.canonical(managedRoot))
        XCTAssertEqual(state.mediaItems.map { $0.fileName }, [mediaFile.lastPathComponent])
        XCTAssertEqual(state.mediaItems.first?.playbackKind, .document)
    }
    #endif

    func testEmbeddedArtworkDecodesToABoundedThumbnail() throws {
        let width = 1_200, height = 900
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let decoded = try XCTUnwrap(PlaybackArtwork.decode(data as Data))
        XCTAssertEqual(max(decoded.width, decoded.height), PlaybackArtwork.maximumPixelSize)
        XCTAssertNil(PlaybackArtwork.decode(Data("not an image".utf8)))
    }
}

#if os(iOS)
private struct ManagedFolderMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool {
        URL.pathExtension == "mediafixture"
    }

    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(
            title: URL.deletingPathExtension().lastPathComponent,
            duration: 0,
            playbackKind: .document
        )
    }
}
#endif
