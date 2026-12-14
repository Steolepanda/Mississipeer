import Combine
import Foundation

@MainActor
final class DownloadsViewModel: ObservableObject {
    @Published private(set) var downloads: [DownloadItem] = []

    private let manager: any DownloadManaging
    private var observationTask: Task<Void, Never>?

    init(manager: any DownloadManaging) {
        self.manager = manager
    }

    var active: [DownloadItem] { downloads.filter { $0.status == .downloading || $0.status == .paused } }
    var queued: [DownloadItem] { downloads.filter { $0.status == .queued } }
    var completed: [DownloadItem] { downloads.filter { $0.status == .completed } }
    var failed: [DownloadItem] { downloads.filter { $0.status == .failed } }

    func startObserving() {
        guard observationTask == nil else { return }
        let stream = manager.updates()
        observationTask = Task { [weak self] in
            for await downloads in stream {
                guard !Task.isCancelled else { return }
                self?.downloads = downloads
            }
        }
    }

    func pause(_ download: DownloadItem) async { await manager.pauseDownload(id: download.id) }
    func resume(_ download: DownloadItem) async { await manager.resumeDownload(id: download.id) }
    func cancel(_ download: DownloadItem) async { await manager.cancelDownload(id: download.id) }

    func remove(_ download: DownloadItem) async { await manager.removeLocalCopy(id: download.id) }

    deinit { observationTask?.cancel() }
}
