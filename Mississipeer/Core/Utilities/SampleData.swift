import Foundation

enum SampleData {
    static let macMiniID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let iPhoneID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    static let iPadID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    static let nasID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!

    static let devices: [Device] = [
        Device(id: macMiniID, name: "Mac mini", role: .homeHub, isOnline: true, lastSeen: date(-30), hostedLibrarySize: 1_460_000_000_000, isHomeHub: true, isEncryptedMirror: false),
        Device(id: iPhoneID, name: "iPhone", role: .player, isOnline: true, lastSeen: date(-60), hostedLibrarySize: 38_000_000_000, isHomeHub: false, isEncryptedMirror: false),
        Device(id: iPadID, name: "iPad", role: .fullLibrary, isOnline: false, lastSeen: date(-1_800), hostedLibrarySize: 680_000_000_000, isHomeHub: false, isEncryptedMirror: false),
        Device(id: nasID, name: "NAS", role: .encryptedMirror, isOnline: true, lastSeen: date(-90), hostedLibrarySize: 2_100_000_000_000, isHomeHub: false, isEncryptedMirror: true)
    ]

    static let mediaItems: [MediaItem] = [
        media("10000000-0000-0000-0000-000000000001", "Into the Current", "into-the-current.m4v", "Movies", .movie, 7_128, 7_800_000_000, true, [macMiniID, iPadID, nasID], 2_460),
        media("10000000-0000-0000-0000-000000000002", "Northern Lights", "northern-lights.mp4", "Movies", .movie, 6_420, 6_250_000_000, false, [macMiniID, nasID], 0),
        media("10000000-0000-0000-0000-000000000003", "Blue Hour", "blue-hour.m4a", "Music/Low Tides", .music, 248, 19_000_000, true, [macMiniID, iPhoneID, iPadID], 73),
        media("10000000-0000-0000-0000-000000000004", "River Glass", "river-glass.m4a", "Music/Low Tides", .music, 301, 24_000_000, true, [macMiniID, iPhoneID], 0),
        media("10000000-0000-0000-0000-000000000005", "Delta Sleep", "delta-sleep.flac", "Music/Night", .music, 276, 72_000_000, false, [macMiniID, iPadID, nasID], 0),
        media("10000000-0000-0000-0000-000000000006", "Warehouse Session 04", "warehouse-session-04.m4a", "DJ Sets", .djSet, 5_448, 690_000_000, false, [macMiniID, nasID], 1_120),
        media("10000000-0000-0000-0000-000000000007", "Color Grading Essentials", "lesson-06.mp4", "Courses/Color", .course, 2_706, 2_400_000_000, false, [macMiniID], 982),
        media("10000000-0000-0000-0000-000000000008", "Summer at the Lake", "summer-at-the-lake.mov", "Family/2025", .familyVideo, 814, 3_100_000_000, true, [macMiniID, iPhoneID, nasID], 0)
    ]

    static let library = Library(
        id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
        name: "Demo Library",
        source: .demo,
        rootURL: nil,
        securityScopedBookmark: nil,
        mediaItemIDs: mediaItems.map(\.id),
        hostedByDeviceIDs: [macMiniID, iPadID, nasID],
        lastIndexedAt: date(-600)
    )

    static let downloads: [DownloadItem] = [
        download("40000000-0000-0000-0000-000000000001", for: mediaItems[5], status: .downloading, progress: 0.62, keepsOffline: true),
        download("40000000-0000-0000-0000-000000000002", for: mediaItems[6], status: .queued, progress: 0, keepsOffline: true),
        download("40000000-0000-0000-0000-000000000003", for: mediaItems[0], status: .completed, progress: 1, keepsOffline: true)
    ]

    static let playlists: [Playlist] = [
        Playlist(
            id: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!,
            name: "Evening Flow",
            items: Array(mediaItems[2...4].enumerated()).map { index, item in
                let ids = [
                    UUID(uuidString: "31000000-0000-0000-0000-000000000001")!,
                    UUID(uuidString: "31000000-0000-0000-0000-000000000002")!,
                    UUID(uuidString: "31000000-0000-0000-0000-000000000003")!
                ]
                return PlaylistItem(id: ids[index], mediaItemID: item.id, position: index, addedAt: date(-3_600))
            },
            createdAt: date(-86_400),
            updatedAt: date(-3_600)
        )
    ]

    static var snapshot: AppSnapshot {
        AppSnapshot(
            libraries: [library],
            mediaItems: mediaItems,
            playbackStates: [:],
            playlists: playlists,
            devices: devices,
            downloads: downloads
        )
    }

    private static func media(
        _ id: String,
        _ title: String,
        _ fileName: String,
        _ path: String,
        _ kind: MediaKind,
        _ duration: TimeInterval,
        _ size: Int64,
        _ isLocal: Bool,
        _ hosts: [UUID],
        _ position: TimeInterval
    ) -> MediaItem {
        MediaItem(
            id: UUID(uuidString: id)!,
            libraryID: libraryIDForSamples,
            source: .demo,
            title: title,
            artist: kind == .music || kind == .djSet ? "Demo Artist" : nil,
            albumTitle: kind == .music ? "Demo Album" : nil,
            fileName: fileName,
            relativePath: "\(path)/\(fileName)",
            mediaKind: kind,
            playbackKind: kind == .music || kind == .djSet ? .audio : .video,
            duration: duration,
            fileSize: size,
            fileModificationDate: nil,
            contentHash: "sha256:\(id.replacingOccurrences(of: "-", with: ""))",
            localURL: nil,
            remoteURL: URL(string: "https://media.mississipeer.invalid/\(fileName)"),
            artworkURL: nil,
            isAvailableLocally: false,
            hostedByDeviceIDs: hosts,
            lastPlayedAt: position > 0 ? date(-7_200) : nil,
            playbackPosition: position
        )
    }

    private static func download(_ id: String, for item: MediaItem, status: DownloadStatus, progress: Double, keepsOffline: Bool) -> DownloadItem {
        DownloadItem(
            id: UUID(uuidString: id)!,
            mediaItemID: item.id,
            title: item.title,
            sourceURL: item.remoteURL,
            localURL: status == .completed ? item.localURL : nil,
            status: status,
            progress: progress,
            bytesWritten: Int64(Double(item.fileSize) * progress),
            totalBytes: item.fileSize,
            keepsOffline: keepsOffline,
            errorDescription: nil,
            createdAt: date(-5_400)
        )
    }

    private static func date(_ offset: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_788_796_800 + offset)
    }

    private static let libraryIDForSamples = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!
}
