import Foundation

protocol MediaGatewayProtocol: AnyObject {
    func fetchCatalogue() async throws -> [MediaItem]
    func remoteURL(for mediaItem: MediaItem) async throws -> URL
    func uploadToInbox(fileURL: URL) async throws
}

protocol MediaLibraryIndexing: AnyObject {
    func currentState() async -> MediaLibraryState
    /// The libraries as last loaded, without reading every media item again.
    func loadedLibraries() async -> [Library]
    func updates() async -> AsyncStream<MediaLibraryState>
    /// Returns once the saved index is loaded; the files are scanned afterwards.
    func start() async
    /// Whether `start()` has finished, for callers that must not wait for it.
    func hasStarted() async -> Bool
    func addFolders(at URLs: [URL]) async
    func rescan(libraryID: UUID) async
    func rescanAll() async
    func removeLibrary(id: UUID) async
    /// Notes that files at or under `relativePaths` are being made online only
    /// (DEC-0032), so their rows, and with them playback positions, stay in the
    /// index as not on this device instead of being dropped when the files go.
    func markOnlineOnly(libraryID: UUID, relativePaths: [String]) async
    /// Points a library at its folder's new location after the folder moved
    /// (DEC-0033), keeping every row, playback position and playlist entry.
    func relocateLibrary(id: UUID, to rootURL: URL) async
}

extension MediaLibraryIndexing {
    func loadedLibraries() async -> [Library] { await currentState().libraries }
    func hasStarted() async -> Bool { true }
    func markOnlineOnly(libraryID: UUID, relativePaths: [String]) async {}
    func relocateLibrary(id: UUID, to rootURL: URL) async {}
}

@MainActor
protocol MediaPlaybackManaging: AnyObject {
    var playbackState: PlaybackState { get }
    func load(_ mediaItem: MediaItem) async
    func togglePlayback()
    func seek(to position: TimeInterval)
    func skip(by interval: TimeInterval)
    func setRate(_ rate: Float)
    func checkpoint() async
    func stop() async
}

@MainActor
protocol DownloadManaging: AnyObject {
    var downloads: [DownloadItem] { get }
    func updates() -> AsyncStream<[DownloadItem]>
    func enqueueDownload(mediaItem: MediaItem) async
    func cancelDownload(id: UUID) async
    func pauseDownload(id: UUID) async
    func resumeDownload(id: UUID) async
    func removeLocalCopy(id: UUID) async
}
