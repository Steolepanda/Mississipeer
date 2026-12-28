import Foundation

enum LibraryScanStatus: Equatable, Sendable {
    case idle
    case scanning
    case unavailable(String)
    case failed(String)

    var label: String {
        switch self {
        case .idle: "Up to date"
        case .scanning: "Scanning…"
        case .unavailable: "Folder unavailable"
        case .failed: "Scan failed"
        }
    }
}

struct MediaLibraryState: Sendable {
    var libraries: [Library]
    var mediaItems: [MediaItem]
    var statusByLibraryID: [UUID: LibraryScanStatus]
    var databaseError: String?

    static let empty = MediaLibraryState(
        libraries: [],
        mediaItems: [],
        statusByLibraryID: [:],
        databaseError: nil
    )
}

extension MediaLibraryState {
    /// Keep historical indexes on disk, but only expose libraries registered
    /// with the sync coordinator. Paused/offline folders remain registered.
    func registered(in snapshot: SyncSnapshot) -> MediaLibraryState {
        let localFolders = snapshot.folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly }
        let boundIDs = Set(localFolders.compactMap(\.libraryID))
        let roots = Set(localFolders.compactMap { $0.localURL?.standardizedFileURL })
        let allowed = Set(libraries.filter { library in
            boundIDs.contains(library.id) || library.rootURL.map { roots.contains($0.standardizedFileURL) } == true
        }.map(\.id))
        return MediaLibraryState(
            libraries: libraries.filter { allowed.contains($0.id) },
            mediaItems: mediaItems.filter { $0.libraryID.map(allowed.contains) == true && $0.source != .demo },
            statusByLibraryID: statusByLibraryID.filter { allowed.contains($0.key) },
            databaseError: databaseError
        )
    }
}

extension SyncSnapshot {
    /// What `MediaLibraryState.registered(in:)` reads. A snapshot arrives several
    /// times a second while files download and almost never changes this.
    var mediaRegistrationKey: [String] {
        folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly }.map {
            "\($0.libraryID?.uuidString ?? "-")|\($0.localURL?.standardizedFileURL.path ?? "-")"
        }
    }
}
