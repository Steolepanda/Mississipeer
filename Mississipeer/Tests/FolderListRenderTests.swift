#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Mississipeer

/// Draws the Mac folder list off screen, with one folder selected.
@MainActor
final class FolderListRenderTests: XCTestCase {
    private actor ListEngine: SyncEngineProtocol {
        let value: SyncSnapshot
        init(_ value: SyncSnapshot) { self.value = value }
        func status() async -> SyncStatus { .ready }
        func snapshot() async -> SyncSnapshot { value }
        func updates() async -> AsyncStream<SyncSnapshot> { AsyncStream { $0.yield(value); $0.finish() } }
        func synchronize() async throws {}
    }

    func testTheFolderListShowsItsBadgesAndTheMenuOfTheSelectedRow() async throws {
        var folders: [SyncFolder] = []
        for (name, isSelective) in [("Everything", false), ("Selective", true), ("Selected and selective", true)] {
            var folder = SyncFolder(
                id: UUID(), syncthingFolderID: name, libraryID: nil, name: name, localURL: URL(fileURLWithPath: "/tmp/\(name)"),
                mode: .sendReceive, health: .healthy, progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [],
                conflictCount: 0, isPaused: false, isRemoteOnly: false
            )
            folder.isSelective = isSelective
            folder.totalBytes = 80_000_000_000
            folder.localBytes = isSelective ? 12_300_000_000 : nil
            folder.peerCounts.total = 2
            folder.peerCounts.online = isSelective ? 1 : 0
            folders.append(folder)
        }
        for (name, group, change) in [
            ("Two versions", 0, { $0.conflictCount = 2 }),
            ("Downloading", 0, { $0.health = .syncing; $0.progress = 0.4; $0.needBytes = 9_000_000_000 }),
            ("Paused", 1, { $0.isPaused = true; $0.health = .paused })
        ] as [(String, Int, (inout SyncFolder) -> Void)] {
            var folder = folders[0]
            folder.id = UUID()
            folder.name = name
            folder.groupID = SyncFolderGroup.defaults[group].id
            change(&folder)
            folders.append(folder)
        }
        var snapshot = SyncSnapshot.disabled
        snapshot.folderGroups = SyncFolderGroup.defaults
        snapshot.serviceState = .running
        snapshot.folders = folders
        let output = TestScratch.root.appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, appearance, width) in [("dark", NSAppearance.Name.darkAqua, 1_000), ("light", .aqua, 1_000), ("compact", .darkAqua, 800)] as [(String, NSAppearance.Name, CGFloat)] {
            var action: SyncAddAction? = .showFolder(folders[2].id, conflicts: false)
            let list = MacSyncFoldersView(
                engine: ListEngine(snapshot), controller: MockSyncthingController(), indexer: MockMediaLibraryIndexer(),
                addAction: Binding(get: { action }, set: { action = $0 })
            )
            let size = CGSize(width: width, height: 560)
            let host = NSHostingView(rootView: list.tint(AppTheme.accent).frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
            }
            let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            try picture.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("folder-list-\(name).png"))
            // The row's right end, where the menu is, must hold something light on the accent.
            var white = 0
            let scale = CGFloat(picture.pixelsWide) / size.width
            for x in stride(from: Int((width - 48) * scale), to: Int((width - 22) * scale), by: 1) {
                for y in 0..<picture.pixelsHigh {
                    guard let left = picture.colorAt(x: Int((width - 100) * scale), y: y)?.usingColorSpace(.sRGB),
                          left.blueComponent - left.redComponent > 0.3,
                          let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.85 { white += 1 }
                }
            }
            XCTAssertGreaterThan(white, 10, "\(name): the menu button is visible on the selected row")
            window.sheets.forEach { window.endSheet($0) }
            window.close()
        }
    }
}
#endif
