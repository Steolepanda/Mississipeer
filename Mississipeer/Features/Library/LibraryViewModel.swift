import Combine
import Foundation

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All Types"
    case movies = "Video"
    case music = "Audio"
    case images = "Images"
    case pdfs = "PDF"
    case models = "3D Models"
    case documents = "Documents"
    var id: Self { self }

    func matches(_ item: MediaItem) -> Bool {
        switch self {
        case .all: true
        case .movies: item.playbackKind == .video
        case .music: item.playbackKind == .audio
        case .images: item.playbackKind == .image
        case .pdfs: item.playbackKind == .pdf
        case .models: item.playbackKind == .model
        case .documents: item.playbackKind == .document
        }
    }
}

enum LibraryAvailabilityFilter: String, CaseIterable, Identifiable {
    case all = "Any Availability"
    case onDevice = "On This Device"
    case elsewhere = "Available from Devices"
    var id: Self { self }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case title = "Title"
    case recentlyPlayed = "Recently Played"
    case recentlyChanged = "Recently Changed"
    var id: Self { self }
}

struct MediaFolderGroup: Identifiable {
    var library: Library
    var folder: String
    var items: [MediaItem]
    var id: String { "\(library.id.uuidString):\(folder)" }
}

@MainActor
final class LibraryViewModel: ObservableObject {
    @Published private(set) var media: [MediaItem] = [] { didSet { recompute() } }
    @Published private(set) var libraries: [Library] = [] { didSet { recompute() } }
    @Published private(set) var statuses: [UUID: LibraryScanStatus] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var isLoading = true
    @Published var filter: LibraryFilter = .all { didSet { if filter != oldValue { recompute() } } }
    @Published var availability: LibraryAvailabilityFilter = .all { didSet { if availability != oldValue { recompute() } } }
    @Published var sort: LibrarySort = .title { didSet { if sort != oldValue { recompute() } } }
    @Published var searchText = "" { didSet { if searchText != oldValue { recompute() } } }
    /// Filtered, sorted and grouped once per change of the items or the
    /// filters. Views read these several times per redraw, and a redraw happens
    /// whenever anything published changes; computing them on each read sorted
    /// the whole library several times per redraw.
    @Published private(set) var filteredMedia: [MediaItem] = []
    @Published private(set) var continueItems: [MediaItem] = []
    @Published private(set) var folderGroups: [MediaFolderGroup] = []

    // Compatibility for existing downloaded-filter callers; one availability
    // selection prevents contradictory availability filters.
    var onlyShowDownloadedMedia: Bool {
        get { availability == .onDevice }
        set { availability = newValue ? .onDevice : .all }
    }

    private let indexer: any MediaLibraryIndexing
    private let engine: (any SyncEngineProtocol)?
    private var libraryState = MediaLibraryState.empty
    private var snapshot = SyncSnapshot.disabled
    private var updatesTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?

    init(indexer: any MediaLibraryIndexing, engine: (any SyncEngineProtocol)? = nil) {
        self.indexer = indexer
        self.engine = engine
    }

    var hasFilters: Bool { !searchText.isEmpty || filter != .all || availability != .all }
    var isScanning: Bool { statuses.values.contains(.scanning) }
    private func recompute() {
        let filtered = media.filter { item in
            filter.matches(item) && matchesAvailability(item) && matchesSearch(item)
        }.sorted(by: compare)
        filteredMedia = filtered
        continueItems = filtered.filter { $0.playbackKind.isTimeBased && $0.playbackPosition > 0 }
            .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        folderGroups = libraries.flatMap { library in
            let folders = Dictionary(grouping: filtered.filter { $0.libraryID == library.id }) { item in
                let parent = (item.relativePath as NSString).deletingLastPathComponent
                return parent.isEmpty ? "Top Level" : parent
            }
            // `filtered` is already sorted, and grouping keeps that order.
            return folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).map {
                MediaFolderGroup(library: library, folder: $0, items: folders[$0, default: []])
            }
        }
    }

    func load() async {
        if updatesTask == nil {
            updatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await indexer.updates()
                for await state in stream where !Task.isCancelled {
                    libraryState = state
                    apply()
                }
            }
        }
        if let engine, syncTask == nil {
            syncTask = Task { [weak self] in
                guard let self else { return }
                let stream = await engine.updates()
                for await value in stream where !Task.isCancelled {
                    let changed = Self.registrationKey(value) != Self.registrationKey(snapshot)
                    snapshot = value
                    if changed { apply() }
                }
            }
            snapshot = await engine.snapshot()
        }
        await indexer.start()
        libraryState = await indexer.currentState()
        isLoading = false
        apply()
    }

    func clearFilters() { searchText = ""; filter = .all; availability = .all }
    func rescan(_ library: Library) async { await indexer.rescan(libraryID: library.id) }
    func rescanAll() async {
        // Unregistered historical libraries are never rescanned by this UI.
        for library in libraries { await indexer.rescan(libraryID: library.id) }
    }

    /// Publishes only what changed. A sync snapshot arrives several times a
    /// second while files download, and almost never changes which folders are
    /// registered; republishing the whole library each time redrew Media (even
    /// while another tab is showing) and stalled scrolling elsewhere.
    private func apply() {
        let state = engine == nil ? libraryState : libraryState.registered(in: snapshot)
        if media != state.mediaItems { media = state.mediaItems }
        if libraries != state.libraries { libraries = state.libraries }
        if statuses != state.statusByLibraryID { statuses = state.statusByLibraryID }
        let error: String? = state.databaseError == nil ? nil : "The media index could not be read. Retry scanning your libraries."
        if errorMessage != error { errorMessage = error }
    }

    /// What `MediaLibraryState.registered(in:)` reads from a snapshot.
    private static func registrationKey(_ snapshot: SyncSnapshot) -> [String] {
        snapshot.folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly }.map {
            "\($0.libraryID?.uuidString ?? "-")|\($0.localURL?.standardizedFileURL.path ?? "-")"
        }
    }
    private func matchesAvailability(_ item: MediaItem) -> Bool {
        switch availability {
        case .all: true
        case .onDevice: item.source != .demo && item.isAvailableLocally
        case .elsewhere: !item.isAvailableLocally && !item.hostedByDeviceIDs.isEmpty
        }
    }
    private func matchesSearch(_ item: MediaItem) -> Bool {
        guard !searchText.isEmpty else { return true }
        return [item.title, item.artist, item.albumTitle, item.relativePath, item.fileName]
            .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(searchText) }
    }
    private func compare(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        switch sort {
        case .title: break
        case .recentlyPlayed:
            if lhs.lastPlayedAt != rhs.lastPlayedAt { return (lhs.lastPlayedAt ?? .distantPast) > (rhs.lastPlayedAt ?? .distantPast) }
        case .recentlyChanged:
            if lhs.fileModificationDate != rhs.fileModificationDate { return (lhs.fileModificationDate ?? .distantPast) > (rhs.fileModificationDate ?? .distantPast) }
        }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
    deinit { updatesTask?.cancel(); syncTask?.cancel() }
}
