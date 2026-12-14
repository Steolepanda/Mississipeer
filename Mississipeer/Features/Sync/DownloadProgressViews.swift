import SwiftUI

/// Per-file download progress for rows and the downloads summary (DEC-0044).
///
/// Kept apart from `SyncViewModel` on purpose: progress changes every few
/// seconds while files download, and only the small views that draw it observe
/// this model, so a progress tick never redraws a whole list.
@MainActor
final class TransferProgressModel: ObservableObject {
    /// How often the engine's progress is read while anything downloads. The
    /// engine itself reports every 5 s; reading more often only shortens the
    /// wait for the first report and for a finished file to leave the list.
    static let pollInterval: Duration = .seconds(2)

    struct State: Equatable {
        var files: FolderTransferProgress = [:]
        /// Smoothed bytes per second for each file, keyed like `key(_:_:)`.
        var rates: [String: Double] = [:]
        /// The most left to download in this run, for the summary bar. Reset
        /// once nothing is left.
        var baselineBytes: Int64 = 0
    }

    @Published private(set) var state = State()
    private var samples: [String: (bytesDone: Int64, at: Date)] = [:]

    nonisolated static func key(_ folderID: UUID, _ path: String) -> String { "\(folderID.uuidString)/\(path)" }

    func progress(folderID: UUID, path: String) -> FileTransferProgress? {
        state.files[folderID]?[path]
    }

    /// The files downloading at or under a directory, added together.
    func progress(folderID: UUID, under directory: String) -> FileTransferProgress? {
        guard let files = state.files[folderID] else { return nil }
        let prefix = directory + "/"
        let inside = files.filter { $0.key.hasPrefix(prefix) }.map(\.value)
        guard !inside.isEmpty else { return nil }
        return FileTransferProgress(
            bytesDone: inside.reduce(0) { $0 + $1.bytesDone },
            bytesTotal: inside.reduce(0) { $0 + $1.bytesTotal }
        )
    }

    func bytesPerSecond(folderID: UUID, path: String) -> Double? {
        state.rates[Self.key(folderID, path)]
    }

    /// Reads the engine's progress once. Only folders the interface may show
    /// are kept, so a private folder's files never appear while it is hidden
    /// (DEC-0033).
    func poll(controller: any SyncthingControlling, visibleFolderIDs: Set<UUID>, remainingBytes: Int64) async {
        let all = await controller.downloadProgress()
        apply(all.filter { visibleFolderIDs.contains($0.key) }, remainingBytes: remainingBytes, at: Date())
    }

    func apply(_ files: FolderTransferProgress, remainingBytes: Int64, at now: Date) {
        var next = state
        next.files = files
        var seen = Set<String>()
        for (folderID, paths) in files {
            for (path, progress) in paths {
                let key = Self.key(folderID, path)
                seen.insert(key)
                if let previous = samples[key] {
                    guard progress.bytesDone != previous.bytesDone else { continue }
                    let seconds = now.timeIntervalSince(previous.at)
                    if seconds > 0, progress.bytesDone > previous.bytesDone {
                        let rate = Double(progress.bytesDone - previous.bytesDone) / seconds
                        next.rates[key] = next.rates[key].map { $0 * 0.5 + rate * 0.5 } ?? rate
                    }
                }
                samples[key] = (progress.bytesDone, now)
            }
        }
        for key in samples.keys where !seen.contains(key) { samples[key] = nil }
        next.rates = next.rates.filter { seen.contains($0.key) }
        next.baselineBytes = remainingBytes > 0 ? max(next.baselineBytes, remainingBytes) : 0
        if next != state { state = next }
    }

    func clear() {
        samples = [:]
        if state != State() { state = State() }
    }

    /// Runs `poll` every `pollInterval` until cancelled. `inputs` is read each
    /// time, so folders that appear or go private are followed.
    func run(
        controller: any SyncthingControlling,
        inputs: @escaping @MainActor () -> (visible: Set<UUID>, remaining: Int64)
    ) async {
        while !Task.isCancelled {
            let current = inputs()
            await poll(controller: controller, visibleFolderIDs: current.visible, remainingBytes: current.remaining)
            do { try await Task.sleep(for: Self.pollInterval) } catch { break }
        }
    }
}

/// What the downloads summary row shows, worked out from the snapshot alone.
struct DownloadsSummary: Equatable {
    var fileCount: Int
    var remainingBytes: Int64
    var bytesPerSecond: Double?

    /// Folders receiving files now: running, not paused, with something left.
    static func folders(in snapshot: SyncSnapshot, only folderID: UUID? = nil) -> [SyncFolder] {
        guard snapshot.serviceState == .running else { return [] }
        return snapshot.folders.filter { folder in
            (folderID == nil || folder.id == folderID)
                && !folder.isRemoteOnly && !folder.isLocalOnly && !folder.isPaused
                && folder.mode != .sendOnly && folder.needBytes > 0
        }
    }

    init?(snapshot: SyncSnapshot, only folderID: UUID? = nil) {
        let folders = Self.folders(in: snapshot, only: folderID)
        guard !folders.isEmpty else { return nil }
        fileCount = folders.reduce(0) { $0 + $1.needFiles }
        remainingBytes = folders.reduce(0) { $0 + $1.needBytes }
        bytesPerSecond = snapshot.estimateBytesPerSecond
    }

    var title: String {
        switch fileCount {
        case 0: "Downloading"
        case 1: "Downloading 1 file"
        default: "Downloading \(fileCount.formatted()) files"
        }
    }

    var detail: String {
        var parts = ["\(ByteCountFormatter.string(fromByteCount: remainingBytes, countStyle: .file)) left"]
        if let rate = bytesPerSecond, rate >= TransferEstimate.minimumRate { parts.append(TransferEstimate.rateText(rate)) }
        if let time = TransferEstimate.text(remainingBytes: remainingBytes, bytesPerSecond: bytesPerSecond) { parts.append(time) }
        return parts.joined(separator: " · ")
    }
}

/// "45% · 120 MB of 270 MB · about 2 min".
enum FileTransferText {
    static func line(_ progress: FileTransferProgress, bytesPerSecond: Double?) -> String {
        let done = ByteCountFormatter.string(fromByteCount: progress.bytesDone, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: progress.bytesTotal, countStyle: .file)
        var text = "\(Int((progress.fraction * 100).rounded(.down)))% · \(done) of \(total)"
        if let time = TransferEstimate.text(remainingBytes: progress.remainingBytes, bytesPerSecond: bytesPerSecond) {
            text += " · \(time)"
        }
        return text
    }
}

/// A row's download bar and line, or `fallback` while the engine has not
/// reported this item yet.
struct RowDownloadProgress: View {
    @ObservedObject var model: TransferProgressModel
    let folderID: UUID
    let path: String
    let isDirectory: Bool
    let fallback: String
    /// The folder's overall rate, used until this file has a rate of its own.
    var folderRate: Double?

    var body: some View {
        let progress = isDirectory
            ? model.progress(folderID: folderID, under: path)
            : model.progress(folderID: folderID, path: path)
        if let progress {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress.fraction)
                    .tint(.accentColor)
                    .animation(.easeOut(duration: 0.4), value: progress.fraction)
                Text(FileTransferText.line(
                    progress,
                    bytesPerSecond: isDirectory ? folderRate : (model.bytesPerSecond(folderID: folderID, path: path) ?? folderRate)
                ))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(fallback)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// The row at the top of Folders, or of a folder, while files download:
/// how many, how much is left and how long. Tapping it lists each download.
struct DownloadsSummaryRow: View {
    let summary: DownloadsSummary
    @ObservedObject var model: TransferProgressModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 46, height: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.title)
                        .font(.headline)
                    if model.state.baselineBytes > 0 {
                        ProgressView(value: fraction)
                            .animation(.easeOut(duration: 0.4), value: fraction)
                    }
                    Text(summary.detail)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows each download")
    }

    private var fraction: Double {
        let baseline = model.state.baselineBytes
        guard baseline > 0 else { return 0 }
        return min(1, max(0, 1 - Double(summary.remainingBytes) / Double(baseline)))
    }
}

/// Every file downloading now, with its bar, and what is still waiting in
/// each folder.
struct DownloadsListView: View {
    @ObservedObject var viewModel: SyncViewModel
    @ObservedObject var model: TransferProgressModel
    var onlyFolderID: UUID?
    @Environment(\.dismiss) private var dismiss

    private struct Item: Identifiable {
        var folder: SyncFolder
        var path: String
        var progress: FileTransferProgress
        var id: String { TransferProgressModel.key(folder.id, path) }
    }

    var body: some View {
        NavigationStack {
            List {
                let folders = DownloadsSummary.folders(in: viewModel.snapshot, only: onlyFolderID)
                let items = items(in: folders)
                if let summary = DownloadsSummary(snapshot: viewModel.snapshot, only: onlyFolderID) {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(summary.title).font(.headline)
                            Text(summary.detail)
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Downloading Now") {
                    if items.isEmpty {
                        Text(folders.isEmpty ? "Nothing is downloading." : "Waiting for the first progress report…")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text((item.path as NSString).lastPathComponent)
                                .font(.body)
                                .lineLimit(2)
                            Text(folderLine(item))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            ProgressView(value: item.progress.fraction)
                                .animation(.easeOut(duration: 0.4), value: item.progress.fraction)
                            Text(FileTransferText.line(
                                item.progress,
                                bytesPerSecond: model.bytesPerSecond(folderID: item.folder.id, path: item.path)
                                    ?? viewModel.snapshot.estimateBytesPerSecond
                            ))
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
                }
                let waiting = waitingLines(folders: folders, items: items)
                if !waiting.isEmpty {
                    Section("Waiting") {
                        ForEach(waiting, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("Downloads")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func items(in folders: [SyncFolder]) -> [Item] {
        folders.flatMap { folder in
            (model.state.files[folder.id] ?? [:]).map { Item(folder: folder, path: $0.key, progress: $0.value) }
        }
        .sorted { lhs, rhs in
            if lhs.folder.name != rhs.folder.name { return lhs.folder.name.localizedStandardCompare(rhs.folder.name) == .orderedAscending }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    private func folderLine(_ item: Item) -> String {
        let directory = (item.path as NSString).deletingLastPathComponent
        return directory.isEmpty ? item.folder.name : "\(item.folder.name) › \(directory.replacingOccurrences(of: "/", with: " › "))"
    }

    /// "Holiday: 12 more files, 1.2 GB".
    private func waitingLines(folders: [SyncFolder], items: [Item]) -> [String] {
        folders.compactMap { folder in
            let active = items.filter { $0.folder.id == folder.id }
            let files = max(0, folder.needFiles - active.count)
            guard files > 0 else { return nil }
            let activeRemaining = active.reduce(Int64(0)) { $0 + $1.progress.remainingBytes }
            let bytes = max(0, folder.needBytes - activeRemaining)
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return "\(folder.name): \(files == 1 ? "1 more file" : "\(files.formatted()) more files"), \(size)"
        }
    }
}
