import Combine
import Foundation
import SwiftUI

protocol ApplicationSceneLifecycleManaging: AnyObject, Sendable {
    func setApplicationActive(_ active: Bool) async
}

/// Maps the aggregated scene phase to the foreground runtime intent
/// (DEC-0021). `.inactive` is transient on iOS — Control Center, Notification
/// Center, the app switcher, call banners, and system prompts such as the
/// Local Network permission alert all pass through it — so it keeps the
/// current intent instead of tearing down the embedded engine.
enum ApplicationScenePolicy {
    static func foregroundIntent(for phase: ScenePhase) -> Bool? {
        switch phase {
        case .active: true
        case .background: false
        case .inactive: nil
        @unknown default: nil
        }
    }
}

@MainActor
final class AppContainer: ObservableObject {
    let database: any AppDatabase
    let syncEngine: any SyncEngineProtocol
    let syncthingController: any SyncthingControlling
    let mediaGateway: any MediaGatewayProtocol
    let libraryIndexer: any MediaLibraryIndexing
    let downloadManager: any DownloadManaging
    let playlistManager: any PlaylistManaging
    let playbackStateStore: any PlaybackStateStoring
    let deviceManager: any DeviceManaging
    let libraryAccess: SecurityScopedLibraryAccess
    let mediaPreviews: MediaPreviewCache
    let mediaThumbnails: MediaThumbnailLoader
    let mediaPlayer: MediaPlayerService
    let playerViewModel: PlayerViewModel
    let privateMode: PrivateModeLock
    #if os(iOS)
    private let privacyCover: PrivacyCoverWindows
    #endif
    private let sceneLifecycleManager: (any ApplicationSceneLifecycleManaging)?

    init(
        database: (any AppDatabase)? = nil,
        syncEngine: (any SyncEngineProtocol)? = nil,
        syncthingController: (any SyncthingControlling)? = nil,
        mediaGateway: any MediaGatewayProtocol = MockMediaGateway(),
        libraryIndexer: (any MediaLibraryIndexing)? = nil,
        downloadManager: (any DownloadManaging)? = nil,
        playlistManager: (any PlaylistManaging)? = nil,
        playbackStateStore: (any PlaybackStateStoring)? = nil,
        deviceManager: (any DeviceManaging)? = nil,
        mediaPlayer: MediaPlayerService? = nil,
        privateMode: PrivateModeLock? = nil
    ) {
        let resolvedDatabase = database ?? SQLiteAppDatabase.applicationDatabase()
        let resolvedPlaylistManager = playlistManager ?? DatabasePlaylistManager(database: resolvedDatabase)
        let resolvedConfigurationStore = SyncConfigurationStore()
        let resolvedAccess = SecurityScopedLibraryAccess()
        let resolvedPreviews = MediaPreviewCache(access: resolvedAccess)
        let resolvedStateStore = playbackStateStore ?? DatabasePlaybackStateStore(database: resolvedDatabase)
        let resolvedIndexer = libraryIndexer ?? LocalMediaLibraryIndexer(
            database: resolvedDatabase,
            access: resolvedAccess,
            previews: resolvedPreviews,
            configurationStore: resolvedConfigurationStore
        )
        let resolvedMediaPlayer = mediaPlayer ?? MediaPlayerService(
            stateStore: resolvedStateStore,
            libraryAccess: resolvedAccess
        )
        let productionSync = SyncthingCoordinator(
            configurationStore: resolvedConfigurationStore,
            identityStore: DeviceIdentityStore(),
            serviceManager: SyncServiceManagerFactory.makeProduction(),
            indexer: resolvedIndexer
        )
        let resolvedSyncEngine = syncEngine ?? productionSync
        let resolvedPrivateMode = privateMode ?? PrivateModeLock()
        self.privateMode = resolvedPrivateMode
        #if os(iOS)
        privacyCover = PrivacyCoverWindows(lock: resolvedPrivateMode)
        #endif
        self.database = resolvedDatabase
        // DEC-0033: every screen reads sync state through the privacy filter.
        self.syncEngine = PrivacyFilteredSyncEngine(base: resolvedSyncEngine, lock: resolvedPrivateMode)
        self.syncthingController = syncthingController ?? productionSync
        self.mediaGateway = mediaGateway
        self.libraryIndexer = resolvedIndexer
        self.downloadManager = downloadManager ?? MockDownloadManager()
        self.playlistManager = resolvedPlaylistManager
        self.playbackStateStore = resolvedStateStore
        self.deviceManager = deviceManager ?? productionSync
        self.libraryAccess = resolvedAccess
        self.mediaPreviews = resolvedPreviews
        self.mediaThumbnails = MediaThumbnailLoader(access: resolvedAccess)
        self.sceneLifecycleManager = resolvedSyncEngine as? any ApplicationSceneLifecycleManaging
        self.mediaPlayer = resolvedMediaPlayer
        self.playerViewModel = PlayerViewModel(
            service: resolvedMediaPlayer,
            indexer: resolvedIndexer,
            playlistManager: resolvedPlaylistManager,
            engine: self.syncEngine
        )
    }

    func setApplicationActive(_ active: Bool) async {
        await sceneLifecycleManager?.setApplicationActive(active)
    }
}
