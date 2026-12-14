import Combine
import Foundation

@MainActor
final class DevicesViewModel: ObservableObject {
    @Published private(set) var snapshot = SyncSnapshot.disabled
    @Published var errorMessage: String?

    private let engine: any SyncEngineProtocol
    private let controller: any SyncthingControlling
    private var updatesTask: Task<Void, Never>?

    init(engine: any SyncEngineProtocol, controller: any SyncthingControlling) {
        self.engine = engine
        self.controller = controller
    }

    var devices: [PairedDevice] { snapshot.devices }
    var onlineCount: Int { devices.filter { $0.connectionState == .online }.count }
    var hostedBytes: Int64 { devices.reduce(0) { $0 + $1.hostedBytes } }

    func folders(for device: PairedDevice) -> [SyncFolder] {
        snapshot.folders.filter { $0.sharedWithDeviceIDs.contains(device.id) }
    }

    func load() async {
        snapshot = await engine.snapshot()
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            guard let self else { return }
            let stream = await engine.updates()
            for await value in stream where !Task.isCancelled { snapshot = value }
        }
    }

    func setShared(_ shared: Bool, folder: SyncFolder, device: PairedDevice) async {
        do {
            try await controller.shareFolder(folderID: folder.id, with: device.id, shared: shared)
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    func forget(_ device: PairedDevice) async {
        do {
            try await controller.forgetDevice(id: device.id)
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    func accept(_ folder: PendingFolder, at URL: URL) async {
        do {
            try await controller.acceptFolder(
                folder.syncthingFolderID,
                from: folder.offeredBySyncthingDeviceID,
                at: URL,
                mode: .receiveOnly
            )
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    func accept(_ device: PendingDevice) async {
        do {
            try await controller.acceptPendingDevice(device)
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    func reject(_ device: PendingDevice) async {
        do {
            try await controller.rejectPendingDevice(device)
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    func reject(_ folder: PendingFolder) async {
        do {
            try await controller.rejectPendingFolder(folder)
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    func setPaused(_ paused: Bool, device: PairedDevice) async {
        do {
            try await controller.setDevicePaused(id: device.id, paused: paused)
            snapshot = await engine.snapshot()
        } catch { errorMessage = error.localizedDescription }
    }

    deinit { updatesTask?.cancel() }
}
