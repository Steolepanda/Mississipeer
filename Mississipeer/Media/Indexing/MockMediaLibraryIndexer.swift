import Foundation

actor MockMediaLibraryIndexer: MediaLibraryIndexing {
    private var state = MediaLibraryState(
        libraries: [SampleData.library],
        mediaItems: SampleData.mediaItems,
        statusByLibraryID: [SampleData.library.id: .idle],
        databaseError: nil
    )

    func currentState() async -> MediaLibraryState { state }

    func updates() async -> AsyncStream<MediaLibraryState> {
        let current = state
        return AsyncStream { continuation in
            continuation.yield(current)
            continuation.finish()
        }
    }

    func start() async {}
    func addFolders(at URLs: [URL]) async { _ = URLs }
    func rescan(libraryID: UUID) async { _ = libraryID }
    func rescanAll() async {}
    private(set) var onlineOnlyMarks: [(libraryID: UUID, paths: [String])] = []
    func markOnlineOnly(libraryID: UUID, relativePaths: [String]) async {
        onlineOnlyMarks.append((libraryID, relativePaths))
    }
    private(set) var relocations: [(libraryID: UUID, rootURL: URL)] = []
    func relocateLibrary(id: UUID, to rootURL: URL) async {
        relocations.append((id, rootURL))
    }
    func removeLibrary(id: UUID) async {
        state.libraries.removeAll { $0.id == id }
        state.mediaItems.removeAll { $0.libraryID == id }
    }
}
