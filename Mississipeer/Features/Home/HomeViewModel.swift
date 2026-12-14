import Combine
import Foundation

@MainActor
final class HomeViewModel: ObservableObject {
    @Published private(set) var media: [MediaItem] = []
    @Published private(set) var devices: [Device] = []
    @Published private(set) var syncStatus: SyncStatus = .offline

    private let indexer: any MediaLibraryIndexing
    private let deviceManager: any DeviceManaging
    private let syncEngine: any SyncEngineProtocol
    private var libraryUpdatesTask: Task<Void, Never>?
    private var syncUpdatesTask: Task<Void, Never>?

    init(indexer: any MediaLibraryIndexing, devices: any DeviceManaging, syncEngine: any SyncEngineProtocol) {
        self.indexer = indexer
        self.deviceManager = devices
        self.syncEngine = syncEngine
    }

    var continueWatching: [MediaItem] {
        media
            .filter { $0.playbackPosition > 0 && $0.playbackPosition < $0.duration }
            .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
    }

    var recentlyAdded: [MediaItem] {
        Array(
            media.sorted {
                ($0.fileModificationDate ?? .distantPast) > ($1.fileModificationDate ?? .distantPast)
            }
            .prefix(5)
        )
    }

    var downloaded: [MediaItem] {
        media.filter(\.isAvailableLocally).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func load() async {
        await indexer.start()
        media = await indexer.currentState().mediaItems
        devices = await deviceManager.devices()
        syncStatus = await syncEngine.status()
        if libraryUpdatesTask == nil {
            libraryUpdatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await indexer.updates()
                for await state in stream where !Task.isCancelled { media = state.mediaItems }
            }
        }
        if syncUpdatesTask == nil {
            syncUpdatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await syncEngine.updates()
                for await snapshot in stream where !Task.isCancelled {
                    syncStatus = snapshot.overallStatus
                    devices = await deviceManager.devices()
                }
            }
        }
    }

    deinit {
        libraryUpdatesTask?.cancel()
        syncUpdatesTask?.cancel()
    }
}
