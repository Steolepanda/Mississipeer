import Combine
import Foundation

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var snapshot = SyncSnapshot.disabled
    @Published private(set) var indexStatus = "Loading…"
    @Published private(set) var libraries: [Library] = []
    @Published var errorMessage: String?

    private let syncEngine: any SyncEngineProtocol
    private let controller: any SyncthingControlling
    private let gateway: any MediaGatewayProtocol
    private let indexer: any MediaLibraryIndexing
    private var libraryState = MediaLibraryState.empty
    private var libraryUpdatesTask: Task<Void, Never>?
    private var syncUpdatesTask: Task<Void, Never>?

    init(
        syncEngine: any SyncEngineProtocol,
        controller: any SyncthingControlling,
        gateway: any MediaGatewayProtocol,
        indexer: any MediaLibraryIndexing
    ) {
        self.syncEngine = syncEngine
        self.controller = controller
        self.gateway = gateway
        self.indexer = indexer
    }

    func load() async {
        await indexer.start()
        snapshot = await syncEngine.snapshot()
        apply(await indexer.currentState())

        if libraryUpdatesTask == nil {
            libraryUpdatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await indexer.updates()
                for await state in stream where !Task.isCancelled { apply(state) }
            }
        }
        if syncUpdatesTask == nil {
            syncUpdatesTask = Task { [weak self] in
                guard let self else { return }
                let stream = await syncEngine.updates()
                for await state in stream where !Task.isCancelled {
                    snapshot = state
                    apply(libraryState)
                }
            }
        }
    }

    private func apply(_ value: MediaLibraryState) {
        libraryState = value
        let state = value.registered(in: snapshot)
        libraries = state.libraries
        if state.databaseError != nil { indexStatus = "Needs attention" }
        else if state.statusByLibraryID.values.contains(.scanning) { indexStatus = "Scanning…" }
        else if state.statusByLibraryID.values.contains(where: {
            if case .failed = $0 { return true }
            if case .unavailable = $0 { return true }
            return false
        }) { indexStatus = "Folder needs attention" }
        else { indexStatus = "\(state.mediaItems.count) indexed files" }
    }

    func setBackgroundSync(_ enabled: Bool) async {
        await updateService(enabled: enabled, homeHub: enabled && snapshot.isHomeHub)
    }

    func setHomeHub(_ enabled: Bool) async {
        await updateService(enabled: enabled || snapshot.backgroundSyncEnabled, homeHub: enabled)
    }

    func openApprovalSettings() async { await controller.openBackgroundSyncSettings() }

    func diagnosticsReport() -> String {
        SyncDiagnosticsReport.make(snapshot: snapshot)
    }

    private func updateService(enabled: Bool, homeHub: Bool) async {
        do {
            try await controller.setBackgroundSyncEnabled(enabled, homeHub: homeHub)
            snapshot = await syncEngine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    deinit {
        libraryUpdatesTask?.cancel()
        syncUpdatesTask?.cancel()
    }
}
