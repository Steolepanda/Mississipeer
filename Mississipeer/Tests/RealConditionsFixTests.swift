import Foundation
import XCTest
@testable import Mississipeer

/// Regressions found by the 2026-11-05 real-conditions pass.
final class RealConditionsFixTests: XCTestCase {
    func testHelperRewriteKeepsPerFolderKeysItDoesNotModel() throws {
        let id = UUID().uuidString
        let removedID = UUID().uuidString
        let original = Data("""
        {"version":2,"folders":[
          {"id":"\(id)","name":"Notes","libraryID":"lib","isPaused":true,"futureKey":"kept"},
          {"id":"\(removedID)","name":"Gone","isPaused":true}
        ]}
        """.utf8)
        // The helper's model has no isPaused, and a cleared libraryID is omitted.
        let encoded = Data("""
        {"version":2,"folders":[{"id":"\(id)","name":"Renamed"}]}
        """.utf8)

        let merged = try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: original,
            in: encoded,
            modelledKeys: ["version", "folders"],
            modelledFolderKeys: ["id", "name", "libraryID"]
        )
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: merged) as? [String: Any])
        let folders = try XCTUnwrap(object["folders"] as? [[String: Any]])

        XCTAssertEqual(folders.count, 1, "A folder the mutation removed must stay removed.")
        XCTAssertEqual(folders[0]["isPaused"] as? Bool, true)
        XCTAssertEqual(folders[0]["futureKey"] as? String, "kept")
        XCTAssertEqual(folders[0]["name"] as? String, "Renamed")
        XCTAssertNil(folders[0]["libraryID"], "A modelled key the mutation cleared stays cleared.")
    }

    func testConfigurationPauseFlagSurvivesHelperStyleRewrite() throws {
        let record = ManagedSyncFolderRecord(
            id: UUID(),
            syncthingFolderID: "abcde-fghij",
            libraryID: nil,
            name: "Notes",
            localURL: URL(fileURLWithPath: "/tmp/notes"),
            mode: .sendReceive,
            sharedWithSyncthingDeviceIDs: [],
            isControlFolder: false,
            createdAt: Date(timeIntervalSince1970: 0),
            isPaused: true
        )
        var configuration = SyncConfiguration.empty
        configuration.folders = [record]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(configuration)

        var stripped = try XCTUnwrap(try JSONSerialization.jsonObject(with: original) as? [String: Any])
        var folders = try XCTUnwrap(stripped["folders"] as? [[String: Any]])
        folders[0].removeValue(forKey: "isPaused")
        stripped["folders"] = folders
        let helperEncoded = try JSONSerialization.data(withJSONObject: stripped)

        let merged = try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: original,
            in: helperEncoded,
            modelledKeys: Set(stripped.keys),
            modelledFolderKeys: ["id", "syncthingFolderID", "libraryID", "name", "localURL", "mode"]
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(SyncConfiguration.self, from: merged).folders.first?.isPaused, true)
    }

    func testPeerCountsUseSharedDevicesNotOnlyPairedOnes() {
        let counts = SyncFolderPeerCounts(
            sharedWith: ["SELF", "AIR", "PHONE", "OLD", "AIR"],
            localDeviceID: "SELF",
            connectedDeviceIDs: ["AIR", "PHONE", "UNRELATED", "SELF"]
        )
        XCTAssertEqual(counts.total, 3)
        XCTAssertEqual(counts.online, 2)
        XCTAssertEqual(SyncFolderPeerCounts(sharedWith: [], localDeviceID: nil, connectedDeviceIDs: ["AIR"]).total, 0)
    }

    #if os(macOS)
    func testConcurrentFolderAddsCreateOneLibrary() async throws {
        let (indexer, root, cleanup) = try await makeIndexer(database: InMemoryAppDatabase(snapshot: .empty))
        defer { cleanup() }

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { await indexer.addFolders(at: [root]) }
            }
        }

        let state = await indexer.currentState()
        XCTAssertEqual(state.libraries.count, 1)
        XCTAssertEqual(state.mediaItems.count, 1)
    }

    func testStartRemovesDuplicateLibrariesAndKeepsResumeAndPlaylists() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("fixture".utf8).write(to: root.appendingPathComponent("clip.mediafixture"))

        let boundID = UUID()
        let extraID = UUID()
        let library: (UUID) -> Library = { id in
            Library(id: id, name: "Notes", source: .localFolder, rootURL: root, securityScopedBookmark: nil,
                    mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
        }
        let boundItem = makeItem(libraryID: boundID, root: root)
        let extraItem = makeItem(libraryID: extraID, root: root)

        var snapshot = AppSnapshot.empty
        snapshot.libraries = [library(extraID), library(boundID)]
        snapshot.mediaItems = [extraItem, boundItem]
        let database = InMemoryAppDatabase(snapshot: snapshot)
        var saved = PlaybackState.empty
        saved.mediaItemID = extraItem.id
        saved.position = 42
        try await database.savePlaybackState(saved, for: extraItem.id)
        try await database.upsertPlaylist(Playlist(
            id: UUID(), name: "Mix",
            items: [PlaylistItem(id: UUID(), mediaItemID: extraItem.id, position: 0, addedAt: Date())],
            createdAt: Date(), updatedAt: Date()
        ))

        let store = SyncConfigurationStore(
            fileURL: TestScratch.makeDirectory().appendingPathComponent("configuration.json")
        )
        _ = try await store.update { configuration in
            configuration.folders = [ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: "abcde-fghij", libraryID: boundID, name: "Notes",
                localURL: root, mode: .sendReceive, sharedWithSyncthingDeviceIDs: [],
                isControlFolder: false, createdAt: Date()
            )]
        }
        let indexer = LocalMediaLibraryIndexer(
            database: database,
            scanner: AVFoundationMediaScanner(extractor: FixMetadataExtractor()),
            access: SecurityScopedLibraryAccess(),
            configurationStore: store
        )

        await indexer.start()

        let after = try await database.loadSnapshot()
        XCTAssertEqual(after.libraries.map(\.id), [boundID], "The folder's bound library is the one kept.")
        let kept = try XCTUnwrap(after.mediaItems.first { $0.libraryID == boundID })
        XCTAssertEqual(after.mediaItems.count, 1)
        let resumed = try await database.playbackState(for: kept.id)
        XCTAssertEqual(resumed?.position, 42)
        let playlists = try await database.loadPlaylists()
        XCTAssertEqual(playlists.first?.items.first?.mediaItemID, kept.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("clip.mediafixture").path))
    }

    private func makeItem(libraryID: UUID, root: URL) -> MediaItem {
        MediaItem(
            id: UUID(), libraryID: libraryID, source: .localFolder, title: "clip", artist: nil, albumTitle: nil,
            fileName: "clip.mediafixture", relativePath: "clip.mediafixture",
            mediaKind: MediaPlaybackKind.document.mediaKind, playbackKind: .document, duration: 0, fileSize: 7,
            fileModificationDate: nil, contentHash: nil, localURL: root.appendingPathComponent("clip.mediafixture"),
            remoteURL: nil, artworkURL: nil, isAvailableLocally: true, hostedByDeviceIDs: [], lastPlayedAt: nil,
            playbackPosition: 0
        )
    }

    private func makeIndexer(
        database: any AppDatabase
    ) async throws -> (LocalMediaLibraryIndexer, URL, () -> Void) {
        let root = TestScratch.makeDirectory()
        try Data("fixture".utf8).write(to: root.appendingPathComponent("clip.mediafixture"))
        let configurationRoot = TestScratch.makeDirectory()
        let store = SyncConfigurationStore(fileURL: configurationRoot.appendingPathComponent("configuration.json"))
        _ = try await store.update { configuration in
            configuration.folders = [ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: "abcde-fghij", libraryID: nil, name: "Notes",
                localURL: root, mode: .sendReceive, sharedWithSyncthingDeviceIDs: [],
                isControlFolder: false, createdAt: Date()
            )]
        }
        let indexer = LocalMediaLibraryIndexer(
            database: database,
            scanner: AVFoundationMediaScanner(extractor: FixMetadataExtractor()),
            access: SecurityScopedLibraryAccess(),
            configurationStore: store
        )
        return (indexer, root, {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: configurationRoot)
        })
    }
    #endif

    func testSVGDetectionIsTypeBased() {
        XCTAssertTrue(SVGPreview.isSVG(URL(fileURLWithPath: "/tmp/star.svg")))
        XCTAssertTrue(SVGPreview.isSVG(URL(fileURLWithPath: "/tmp/STAR.SVG")))
        XCTAssertFalse(SVGPreview.isSVG(URL(fileURLWithPath: "/tmp/star.png")))
        XCTAssertFalse(SVGPreview.isSVG(URL(fileURLWithPath: "/tmp/star")))
    }

    func testSVGPageCannotRunOrFetchAnything() throws {
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script><circle r="4"/></svg>"#.utf8)
        let page = try XCTUnwrap(SVGPreview.page(for: svg))

        XCTAssertTrue(page.contains("default-src 'none'"))
        XCTAssertTrue(page.contains("data:image/svg+xml;base64,\(svg.base64EncodedString())"))
        XCTAssertFalse(page.contains("<script"), "SVG markup must never be placed in the page itself.")
        XCTAssertTrue(page.contains("<img"), "Image mode is what stops SVG scripts and external loads.")
    }

    func testSVGPageRefusesWhatIsNotABoundedSVG() {
        XCTAssertNil(SVGPreview.page(for: Data("not an image".utf8)))
        XCTAssertNil(SVGPreview.page(for: Data(count: SVGPreview.maximumByteCount + 1)))
    }
}

private struct FixMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool { URL.pathExtension == "mediafixture" }
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(title: "clip", duration: 0, playbackKind: .document)
    }
}
