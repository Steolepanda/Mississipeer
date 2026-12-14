import Foundation

@MainActor
final class MockDownloadManager: DownloadManaging {
    private(set) var downloads: [DownloadItem] {
        didSet { continuations.values.forEach { $0.yield(downloads) } }
    }

    private var continuations: [UUID: AsyncStream<[DownloadItem]>.Continuation] = [:]

    init(downloads: [DownloadItem] = []) {
        self.downloads = downloads
    }

    func updates() -> AsyncStream<[DownloadItem]> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.yield(downloads)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    func enqueueDownload(mediaItem: MediaItem) async {
        if let index = downloads.firstIndex(where: { $0.mediaItemID == mediaItem.id }) {
            downloads[index].status = .queued
            downloads[index].keepsOffline = true
            return
        }
        downloads.append(
            DownloadItem(
                id: UUID(), mediaItemID: mediaItem.id, title: mediaItem.title,
                sourceURL: mediaItem.remoteURL, localURL: nil, status: .queued,
                progress: 0, bytesWritten: 0, totalBytes: mediaItem.fileSize,
                keepsOffline: true, errorDescription: nil, createdAt: Date()
            )
        )
    }

    func cancelDownload(id: UUID) async {
        update(id: id) { $0.status = .cancelled }
    }

    func pauseDownload(id: UUID) async {
        update(id: id) { $0.status = .paused }
    }

    func resumeDownload(id: UUID) async {
        update(id: id) { item in
            guard item.status == .paused else { return }
            item.status = .downloading
        }
    }

    func removeLocalCopy(id: UUID) async {
        guard let download = downloads.first(where: { $0.id == id }) else { return }
        if let localURL = download.localURL {
            try? FileManager.default.removeItem(at: localURL)
        }
        downloads.removeAll { $0.id == id }
    }

    private func update(id: UUID, change: (inout DownloadItem) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        change(&downloads[index])
    }
}
