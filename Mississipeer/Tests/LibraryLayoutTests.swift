import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Mississipeer
#if os(macOS)
import AppKit
import SwiftUI
#endif

/// Media's List, Grid and Cover Flow layouts and their thumbnails (DEC-0035).
final class LibraryLayoutTests: XCTestCase {
    func testEachTypeRemembersItsOwnLayoutWithSensibleDefaults() {
        XCTAssertEqual(LibraryLayout.layout(for: .all, in: ""), .list)
        XCTAssertEqual(LibraryLayout.layout(for: .music, in: ""), .coverFlow)
        XCTAssertEqual(LibraryLayout.layout(for: .images, in: ""), .grid)
        XCTAssertEqual(LibraryLayout.layout(for: .movies, in: "not json"), .grid)

        var stored = LibraryLayout.storing(.grid, for: .music, in: "")
        stored = LibraryLayout.storing(.coverFlow, for: .all, in: stored)
        XCTAssertEqual(LibraryLayout.layout(for: .music, in: stored), .grid)
        XCTAssertEqual(LibraryLayout.layout(for: .all, in: stored), .coverFlow)
        XCTAssertEqual(LibraryLayout.layout(for: .images, in: stored), .grid, "Others keep their default")
    }

    func testCoverFlowFocusStaysInsideTheList() {
        XCTAssertEqual(CoverFlowView.clampedIndex(-3, count: 5), 0)
        XCTAssertEqual(CoverFlowView.clampedIndex(9, count: 5), 4)
        XCTAssertEqual(CoverFlowView.clampedIndex(2, count: 5), 2)
        XCTAssertEqual(CoverFlowView.clampedIndex(2, count: 0), 0)
    }

    func testThumbnailsAreMadeOnlyForFilesOnThisDeviceAndAreCached() async throws {
        let root = TestScratch.makeDirectory()
        let access = SecurityScopedLibraryAccess()
        let library = try await registeredLibrary(root: root, access: access)
        let photo = try makeItem(library: library, name: "Red.png", colour: (0.9, 0.2, 0.2))
        let loader = MediaThumbnailLoader(access: access)

        let first = await loader.thumbnail(for: photo, pixelSize: 128)
        XCTAssertNotNil(first, "A photo on this device gets a thumbnail")
        let again = await loader.thumbnail(for: photo, pixelSize: 128)
        XCTAssertTrue(first === again, "The second request is served from memory")

        var remote = photo
        remote.isAvailableLocally = false
        let none = await loader.thumbnail(for: remote, pixelSize: 64)
        XCTAssertNil(none, "Online-only files are never read")
    }

    #if os(macOS)
    @MainActor
    func testGridRendersWithThumbnails() async throws {
        let root = TestScratch.makeDirectory()
        let container = AppContainer(database: InMemoryAppDatabase(snapshot: .empty),
            syncEngine: MockSyncEngine(), syncthingController: MockSyncthingController(),
            libraryIndexer: MockMediaLibraryIndexer(), playbackStateStore: MockPlaybackStateStore())
        let library = try await registeredLibrary(root: root, access: container.libraryAccess)
        let colours: [(String, (CGFloat, CGFloat, CGFloat))] = [
            ("Sunset.png", (0.95, 0.45, 0.2)), ("Lagoon.png", (0.1, 0.6, 0.75)), ("Forest.png", (0.2, 0.55, 0.3)),
            ("Dusk.png", (0.45, 0.3, 0.7)), ("Sand.png", (0.85, 0.75, 0.5)),
        ]
        var items = try colours.map { try makeItem(library: library, name: $0.0, colour: $0.1) }
        var song = items[0]
        song = MediaItem(id: UUID(), libraryID: library.id, source: .localFolder, title: "Evening Jazz",
                         artist: "Quartet", fileName: "Evening Jazz.mp3", relativePath: "Evening Jazz.mp3",
                         mediaKind: .music, playbackKind: .audio, duration: 200, fileSize: 1,
                         localURL: nil, isAvailableLocally: false, hostedByDeviceIDs: [], playbackPosition: 0)
        items.append(song)
        let group = MediaFolderGroup(library: library, folder: "Top Level", items: items)

        for (name, view, size) in [
            ("grid", AnyView(MediaGridView(groups: [group], loader: container.mediaThumbnails, onPlay: { _ in })), CGSize(width: 900, height: 520)),
            // Cover Flow is not snapshotted here: bitmap snapshots ignore its 3D
            // transforms. It was checked with ImageRenderer during development.
        ] {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = window.contentView!.bounds
            // Test-only wait for thumbnails and layout to commit, not a product interval.
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
            }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 1_000)
            try bytes.write(to: URL(fileURLWithPath: "/private/tmp/mississipeer-\(name).png"))
            window.close()
        }
    }
    #endif

    // MARK: Helpers

    private func registeredLibrary(root: URL, access: SecurityScopedLibraryAccess) async throws -> Library {
        var library = Library(id: UUID(), name: "Photos", source: .localFolder, rootURL: root,
                              securityScopedBookmark: nil, mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
        library.securityScopedBookmark = try await access.bookmark(for: root)
        return try await access.register(library)
    }

    private func makeItem(library: Library, name: String, colour: (CGFloat, CGFloat, CGFloat)) throws -> MediaItem {
        let url = library.rootURL!.appendingPathComponent(name)
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: colour.0, green: colour.1, blue: colour.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return MediaItem(id: UUID(), libraryID: library.id, source: .localFolder,
                         title: (name as NSString).deletingPathExtension, fileName: name, relativePath: name,
                         mediaKind: .image, playbackKind: .image, duration: 0, fileSize: size,
                         localURL: url, isAvailableLocally: true, hostedByDeviceIDs: [], playbackPosition: 0)
    }
}
