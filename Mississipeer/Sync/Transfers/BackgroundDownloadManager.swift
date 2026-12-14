import Foundation

/// Downloads media from an HTTP/HTTPS media gateway. This is intentionally not
/// a mechanism for running permanent Syncthing peer-to-peer sync in iOS background time.
@MainActor
final class BackgroundDownloadManager: NSObject, DownloadManaging {
    private(set) var downloads: [DownloadItem] = [] {
        didSet { continuations.values.forEach { $0.yield(downloads) } }
    }

    private var continuations: [UUID: AsyncStream<[DownloadItem]>.Continuation] = [:]
    private var downloadIDsByTaskIdentifier: [Int: UUID] = [:]

    private lazy var session: URLSession = {
        #if os(iOS)
        let configuration = URLSessionConfiguration.background(
            withIdentifier: "com.steolepanda.mississipeer.background-downloads"
        )
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        #else
        let configuration = URLSessionConfiguration.default
        #endif
        configuration.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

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
        guard let url = mediaItem.remoteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            appendFailure(for: mediaItem, message: "A valid media gateway URL is required.")
            return
        }

        let download = DownloadItem(
            id: UUID(), mediaItemID: mediaItem.id, title: mediaItem.title,
            sourceURL: url, localURL: nil, status: .downloading,
            progress: 0, bytesWritten: 0, totalBytes: mediaItem.fileSize,
            keepsOffline: true, errorDescription: nil, createdAt: Date()
        )
        downloads.append(download)
        let task = session.downloadTask(with: url)
        downloadIDsByTaskIdentifier[task.taskIdentifier] = download.id
        task.resume()
    }

    func cancelDownload(id: UUID) async {
        await task(for: id)?.cancel()
        removeTaskMapping(for: id)
        update(id: id) { $0.status = .cancelled }
    }

    func pauseDownload(id: UUID) async {
        guard let task = await task(for: id) else { return }
        task.suspend()
        update(id: id) { $0.status = .paused }
    }

    func resumeDownload(id: UUID) async {
        guard let task = await task(for: id) else { return }
        task.resume()
        update(id: id) { $0.status = .downloading }
    }

    func removeLocalCopy(id: UUID) async {
        guard let download = downloads.first(where: { $0.id == id }) else { return }
        if let task = await task(for: id) {
            task.cancel()
        }
        removeTaskMapping(for: id)
        if let localURL = download.localURL {
            try? FileManager.default.removeItem(at: localURL)
        }
        downloads.removeAll { $0.id == id }
    }

    private func task(for downloadID: UUID) async -> URLSessionTask? {
        let taskID = downloadIDsByTaskIdentifier.first { $0.value == downloadID }?.key
        guard let taskID else { return nil }
        let tasks = await session.allTasks
        return tasks.first { $0.taskIdentifier == taskID }
    }

    private func removeTaskMapping(for downloadID: UUID) {
        downloadIDsByTaskIdentifier = downloadIDsByTaskIdentifier.filter { $0.value != downloadID }
    }

    private func appendFailure(for item: MediaItem, message: String) {
        downloads.append(
            DownloadItem(
                id: UUID(), mediaItemID: item.id, title: item.title,
                sourceURL: item.remoteURL, localURL: nil, status: .failed,
                progress: 0, bytesWritten: 0, totalBytes: item.fileSize,
                keepsOffline: false, errorDescription: message, createdAt: Date()
            )
        )
    }

    private func update(id: UUID, change: (inout DownloadItem) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        change(&downloads[index])
    }

    nonisolated private static func moveDownloadedFile(_ temporaryURL: URL, suggestedName: String?) throws -> URL {
        let manager = FileManager.default
        let base = try manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base.appendingPathComponent("Mississipeer/Offline Media", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = suggestedName ?? temporaryURL.lastPathComponent
        let destination = directory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try manager.moveItem(at: temporaryURL, to: destination)
        return destination
    }

    // TODO: Restore task/download mappings after process relaunch and persist resume data.
    // TODO: Hand background URLSession completion events from the iOS app delegate bridge.
    // TODO: Add a File Provider extension for placeholder files in a later phase.
}

extension BackgroundDownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor [weak self] in
            guard let self,
                  let id = downloadIDsByTaskIdentifier[downloadTask.taskIdentifier] else { return }
            update(id: id) { item in
                item.status = .downloading
                item.bytesWritten = totalBytesWritten
                item.totalBytes = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : item.totalBytes
                item.progress = item.totalBytes > 0 ? Double(totalBytesWritten) / Double(item.totalBytes) : 0
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let result = Result { try Self.moveDownloadedFile(location, suggestedName: downloadTask.response?.suggestedFilename) }
        Task { @MainActor [weak self] in
            guard let self,
                  let id = downloadIDsByTaskIdentifier[downloadTask.taskIdentifier] else { return }
            // Keep the mapping until didCompleteWithError so the completion
            // callback can finish the lifecycle cleanup for both success and
            // failure.
            switch result {
            case let .success(destination):
                update(id: id) { item in
                    item.status = .completed
                    item.progress = 1
                    item.bytesWritten = item.totalBytes
                    item.localURL = destination
                }
            case let .failure(error):
                update(id: id) { item in
                    item.status = .failed
                    item.errorDescription = error.localizedDescription
                }
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self,
                  let id = downloadIDsByTaskIdentifier[task.taskIdentifier] else { return }
            removeTaskMapping(for: id)
            guard let error else { return }
            update(id: id) { item in
                guard item.status != .cancelled else { return }
                item.status = .failed
                item.errorDescription = error.localizedDescription
            }
        }
    }
}
