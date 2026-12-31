#if os(iOS)
import AVFoundation
import QuickLook
import SwiftUI

/// Asks a stack of nested folder views to pop back to one level. Level 0 is the
/// Folders list, level 1 a shared folder's root, and so on.
@MainActor
final class FolderBrowserNavigator: ObservableObject {
    @Published var target: Int?
}

/// Read-only view of a synced folder on this iPhone or iPad. Subfolders push
/// another level; audio and video open in the app's player (resume position,
/// picture in picture) and other files in Quick Look. Swipe left on a download
/// to remove this device's copy (DEC-0032); swipe right to download, or to
/// preview or share a file that is here. Tapping the title lists the path
/// back to Folders; the top-right menu sorts, and a row of chips under the
/// search field filters by kind or to downloaded items only. Items other devices
/// have but this one does not show as online only (tap to download) or
/// downloading, and a long press prioritises a download (DEC-0031). Nothing
/// moves, renames or deletes files on other devices (DEC-0030).
struct IOSFolderBrowserView: View {
    let folderID: UUID
    let title: String
    let root: URL
    let directory: URL
    /// `directory` relative to the root, as the engine names it ("" for the
    /// root). Built from names, never by resolving paths on disk: this view
    /// redraws often during a sync, and each file-system lookup on the main
    /// thread could wait behind the download's writes (DEC-0044).
    let relativeDirectory: String
    /// 1 for the shared folder's root, one more for each subfolder.
    let depth: Int
    @ObservedObject var viewModel: SyncViewModel
    let controller: any SyncthingControlling
    @ObservedObject var navigator: FolderBrowserNavigator
    /// Per-file progress; only the rows' progress views observe it (DEC-0044).
    let transfers: TransferProgressModel

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @AppStorage("folderBrowserSort") private var sort: FolderBrowserSort = .name
    @AppStorage("folderBrowserAscending") private var ascending = true
    @AppStorage("folderBrowserFilter") private var filter: FolderBrowserFilter = .all
    @AppStorage("folderBrowserDownloadedOnly") private var downloadedOnly = false
    /// Finder tag colors to show; empty shows everything. Not remembered: tags
    /// differ from folder to folder.
    @State private var tags = Set<FinderTagColor>()
    @State private var entries: [FolderBrowserEntry] = []
    /// Local and remote items merged, then sorted, filtered and searched. Kept
    /// in state so a sync snapshot, which redraws this view several times a
    /// second while a folder syncs, does not re-sort a large folder each time.
    @State private var allEntries: [FolderBrowserEntry] = []
    @State private var shown: [FolderBrowserEntry] = []
    @State private var previewURLs: [URL] = []
    @State private var summaries: [URL: FolderBrowserSummary] = [:]
    @State private var searchText = ""
    @State private var hasLoaded = false
    @State private var failed = false
    @State private var previewURL: URL?
    @State private var share: ManagedShareRecord?
    @State private var isShowingShare = false
    @State private var remote: [RemoteFolderEntry]?
    @State private var isConfirmingDownloadEverything = false
    @State private var isConfirmingRemoveAll = false
    @State private var isShowingPlayer = false
    @State private var isShowingDownloads = false
    @State private var unplayableMessage: String?
    /// The arrangement being worked out off the main thread; a newer one
    /// replaces it.
    @State private var arrangeTask: Task<Void, Never>?

    private var isRoot: Bool { depth == 1 }
    private var folder: SyncFolder? { viewModel.snapshot.folders.first { $0.id == folderID } }

    /// An item's folder-relative path, from its name.
    private func path(of entry: FolderBrowserEntry) -> String {
        relativeDirectory.isEmpty ? entry.name : "\(relativeDirectory)/\(entry.name)"
    }

    /// Changes as files arrive, so the list stays current while a folder syncs.
    /// Tenths of progress and the phase only: each reload asks the engine for
    /// the remote listing and transfer states, which competes with the
    /// download itself, and finer keys reloaded every few seconds mid-download.
    private var refreshKey: String {
        guard let folder = viewModel.snapshot.folders.first(where: { $0.id == folderID }) else { return "" }
        let phase = switch folder.activity {
        case .idle: "idle"
        case .indexing: "indexing"
        case .receivingFileList: "list"
        case .downloading: "downloading"
        }
        return "\(folder.totalItems)-\(Int(folder.progress * 10))-\(phase)-\(folder.needBytes == 0)-\(folder.selectedPaths.count)-\(folder.onlineOnlyPaths.count)-\(folder.isSelective)"
    }

    /// Rebuilds the shown rows from the loaded items and the current sort,
    /// filter and search, off the main thread so scrolling never waits on a
    /// sort. A newer call replaces one still running.
    private func arrange() {
        arrangeTask?.cancel()
        arrangeTask = Task { await arrangeNow() }
    }

    private func arrangeNow() async {
        let local = entries, remote = remote, directory = directory
        let isSelective = folder?.isSelective ?? false
        let selectedPaths = folder?.selectedPaths ?? [], onlineOnlyPaths = folder?.onlineOnlyPaths ?? []
        let sort = sort, ascending = ascending, filter = filter, downloadedOnly = downloadedOnly, tags = tags
        let summaries = summaries, query = searchText
        let result = await Task.detached(priority: .userInitiated) {
            FolderBrowserListing.arrangement(
                local: local, remote: remote, directory: directory,
                isSelective: isSelective, selectedPaths: selectedPaths, onlineOnlyPaths: onlineOnlyPaths,
                sort: sort, ascending: ascending, filter: filter, downloadedOnly: downloadedOnly, tags: tags,
                summaries: summaries, query: query
            )
        }.value
        guard !Task.isCancelled else { return }
        if allEntries != result.all { allEntries = result.all }
        if shown != result.shown {
            shown = result.shown
            previewURLs = result.shown.filter { !$0.isDirectory && $0.isLocal }.map(\.url)
        }
    }

    var body: some View {
        reloading(dialogs(listing))
    }

    /// The rows, search field and empty states.
    private var listing: some View {
        List {
            if isRoot, let summary = DownloadsSummary(snapshot: viewModel.snapshot, only: folderID) {
                DownloadsSummaryRow(summary: summary, model: transfers) { isShowingDownloads = true }
            }
            if isRoot, let folder, folder.isSelective {
                selectiveBanner(folder)
            }
            ForEach(shown) { entry in
                Group {
                if entry.isDirectory {
                    NavigationLink {
                        IOSFolderBrowserView(
                            folderID: folderID,
                            title: entry.name,
                            root: root,
                            directory: entry.url,
                            relativeDirectory: path(of: entry),
                            depth: depth + 1,
                            viewModel: viewModel,
                            controller: controller,
                            navigator: navigator,
                            transfers: transfers
                        )
                    } label: {
                        row(for: entry)
                    }
                } else {
                    Button {
                        open(entry)
                    } label: {
                        row(for: entry)
                    }
                    .foregroundStyle(.primary)
                }
                }
                .contextMenu { contextMenu(for: entry) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { trailingSwipeActions(for: entry) }
                .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingSwipeActions(for: entry) }
            }
        }
        .listStyle(.plain)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always))
        .safeAreaInset(edge: .top, spacing: 0) {
            FolderBrowserFilterBar(
                filter: $filter,
                downloadedOnly: $downloadedOnly,
                tags: $tags,
                availableTags: FolderBrowserListing.tagColors(in: allEntries),
                showsDownloadedToggle: allEntries.contains { !$0.isLocal }
            )
            .background(.bar)
        }
        .overlay {
            if failed {
                ContentUnavailableView(
                    "This Folder Could Not Be Read",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Pull down to try again.")
                )
            } else if hasLoaded, allEntries.isEmpty {
                ContentUnavailableView(
                    "No Files Here",
                    systemImage: "folder",
                    description: Text("Files appear here once they have reached this device.")
                )
            } else if hasLoaded, shown.isEmpty {
                if searchText.isEmpty {
                    ContentUnavailableView {
                        Label(downloadedOnly ? "Nothing Downloaded" : "Nothing Matches",
                              systemImage: downloadedOnly ? "arrow.down.circle" : tags.isEmpty ? filter.symbolName : "tag")
                    } description: {
                        Text(!tags.isEmpty
                             ? "Nothing here has \(FolderRowText.tagNames(tags)) and matches the other filters."
                             : downloadedOnly
                             ? (filter == .all ? "Nothing in this folder is on this device yet." : "No \(filter.label.lowercased()) here are on this device yet.")
                             : "No \(filter.label.lowercased()) in this folder.")
                    } actions: {
                        Button("Show All Items") { filter = .all; downloadedOnly = false; tags = [] }
                    }
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        }
    }

    /// Title, toolbar, sheets, confirmations and alerts.
    private func dialogs(_ content: some View) -> some View {
        content
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { pathMenu }
            if isRoot, let share {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingShare = true
                    } label: {
                        if share.isRecipient {
                            Label("Share Details", systemImage: "info.circle")
                        } else {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
        }
        .sheet(isPresented: $isShowingShare) {
            if let share { IOSShareFolderView(share: share, controller: controller) }
        }
        .sheet(isPresented: $isShowingDownloads) {
            DownloadsListView(viewModel: viewModel, model: transfers, onlyFolderID: folderID)
        }
        .quickLookPreview($previewURL, in: previewURLs)
        .confirmationDialog(
            "Download everything in this folder?",
            isPresented: $isConfirmingDownloadEverything,
            titleVisibility: .visible
        ) {
            Button("Download Everything") {
                if let folder { Task { await viewModel.downloadEverything(folder) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(downloadEverythingMessage)
        }
        .confirmationDialog(
            isRoot ? "Remove all downloads in this folder?" : "Remove downloads in \(directory.lastPathComponent)?",
            isPresented: $isConfirmingRemoveAll,
            titleVisibility: .visible
        ) {
            Button("Remove Downloads", role: .destructive) {
                let directory = relativeDirectory
                if let folder { Task { await viewModel.removeAllDownloads(in: folder, under: directory) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SyncViewModel.removeAllDownloadsMessage)
        }
        .sheet(isPresented: $isShowingPlayer) {
            NavigationStack {
                NowPlayingView(viewModel: container.playerViewModel)
                    .navigationTitle("Now Playing")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isShowingPlayer = false }
                        }
                    }
            }
        }
        .alert(
            "This File Can't Be Played Yet",
            isPresented: Binding(get: { unplayableMessage != nil }, set: { if !$0 { unplayableMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(unplayableMessage ?? "")
        }
    }

    /// Loading, coalesced reloads and re-arranging when the sort or selection changes.
    private func reloading(_ content: some View) -> some View {
        content
        .refreshable {
            summaries = [:]
            await reload()
            await summarize()
        }
        .task(id: refreshKey) {
            // The first load is immediate. Later ones wait for the folder to
            // settle: during a sync the key changes often, and each change
            // cancels the wait, so a burst of updates costs one reload (DEC-0038).
            if hasLoaded {
                do { try await Task.sleep(for: FolderBrowserListing.refreshCoalescing) } catch { return }
            }
            await reload()
            await summarize()
        }
        .onChange(of: sort) { arrange() }
        .onChange(of: ascending) { arrange() }
        .onChange(of: filter) { arrange() }
        .onChange(of: downloadedOnly) { arrange() }
        .onChange(of: tags) { arrange() }
        .onChange(of: searchText) { arrange() }
        // Choosing or removing a download changes item states at once, without
        // waiting for the next reload.
        .onChange(of: folder?.selectedPaths) { arrange() }
        .onChange(of: folder?.onlineOnlyPaths) { arrange() }
        .task {
            guard isRoot else { return }
            share = await controller.listShares().first { $0.folderRecordID == folderID }
        }
        .onChange(of: navigator.target) { _, target in
            // The level just above the chosen one pops, taking every deeper
            // level with it.
            guard let target, target >= 1, target == depth - 1 else { return }
            navigator.target = nil
            dismiss()
        }
    }

    /// The title, which opens the path from this folder back to Folders.
    private var pathMenu: some View {
        // Names from the folder-relative path; no lookups on disk.
        let ancestry = [rootTitle] + relativeDirectory.split(separator: "/").map(String.init)
        return Menu {
            ForEach(Array(ancestry.enumerated().reversed()), id: \.offset) { index, name in
                let level = index + 1
                Button {
                    if level != depth { navigator.target = level }
                } label: {
                    Label(name, systemImage: level == depth ? "checkmark" : "folder")
                }
                .disabled(level == depth)
            }
            Divider()
            Button {
                navigator.target = 0
            } label: {
                Label("Folders", systemImage: "list.bullet")
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
        .accessibilityLabel("\(title), folder path")
    }

    /// The shared folder's own name, which its root directory may not match.
    private var rootTitle: String {
        viewModel.snapshot.folders.first { $0.id == folderID }?.name ?? root.lastPathComponent
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: Binding(
                get: { sort },
                set: { newValue in
                    if newValue == sort {
                        ascending.toggle()
                    } else {
                        sort = newValue
                        // Newest and largest first are the useful defaults.
                        ascending = newValue == .name
                    }
                }
            )) {
                ForEach(FolderBrowserSort.allCases) { option in
                    if option == sort {
                        Label(option.label, systemImage: ascending ? "chevron.up" : "chevron.down").tag(option)
                    } else {
                        Text(option.label).tag(option)
                    }
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down.circle")
        }
    }

    private func subtitle(for entry: FolderBrowserEntry) -> String {
        let size = ByteCountFormatter.string(fromByteCount: entry.byteCount, countStyle: .file)
        let rate = viewModel.snapshot.estimateBytesPerSecond
        switch entry.availability {
        case .onlineOnly:
            if entry.isDirectory { return "Online only" }
            if let time = TransferEstimate.text(remainingBytes: entry.byteCount, bytesPerSecond: rate) {
                return "Online only, \(size) · \(time) to download"
            }
            return "Online only, \(size)"
        case .downloading:
            if entry.isDirectory { return "Downloading" }
            if let time = TransferEstimate.text(remainingBytes: entry.byteCount, bytesPerSecond: rate) {
                return "Downloading \(size) · \(time)"
            }
            return "Downloading \(size)"
        case .queued:
            if entry.isDirectory { return "Waiting to download" }
            return "Waiting to download, \(size)"
        case .waitingForDevice:
            return entry.isDirectory ? "Waiting for a device" : "Waiting for a device, \(size)"
        case .local:
            break
        }
        if entry.isDirectory {
            guard let summary = summaries[entry.url] else { return "Counting…" }
            let size = ByteCountFormatter.string(fromByteCount: summary.byteCount, countStyle: .file)
            return "\(size), \(summary.fileCount == 1 ? "1 file" : "\(summary.fileCount.formatted()) files")"
        }
        if sort == .created, let created = entry.createdAt {
            return "\(size), created \(Self.relativeDate.localizedString(for: created, relativeTo: .now))"
        }
        guard let modified = entry.modifiedAt else { return size }
        return "\(size), modified \(Self.relativeDate.localizedString(for: modified, relativeTo: .now))"
    }

    /// A row; items waiting to download show their bar and time left once the
    /// engine reports them (DEC-0044).
    private func row(for entry: FolderBrowserEntry) -> some View {
        IOSFolderBrowserRow(
            entry: entry,
            subtitle: subtitle(for: entry),
            progress: entry.availability.isPending
                ? IOSFolderBrowserRow.Progress(
                    model: transfers, folderID: folderID, path: path(of: entry),
                    folderRate: viewModel.snapshot.estimateBytesPerSecond
                )
                : nil
        )
        .equatable()
    }

    private static let relativeDate: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private func reload() async {
        let directory = directory
        let root = root
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws -> [FolderBrowserEntry] in
                // A directory that exists only on other devices has no local
                // listing yet; that is empty, not an error.
                guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
                return try FolderBrowserListing.entries(in: directory, root: root)
            }
        }.value
        guard !Task.isCancelled else { return }
        // Local items show at once; asking the engine what other devices have
        // can take a moment in a large folder.
        switch result {
        case let .success(entries):
            if entries != self.entries {
                // A changed listing can change subfolder totals too.
                if hasLoaded { summaries = [:] }
                self.entries = entries
            }
            failed = false
        case .failure:
            failed = true
        }
        if !hasLoaded { await arrangeNow() }
        let remote: [RemoteFolderEntry]? = if let folder { await viewModel.remoteEntries(in: folder, directory: relativeDirectory) } else { nil }
        guard !Task.isCancelled else { return }
        self.remote = remote
        arrangeTask?.cancel()
        await arrangeNow()
        hasLoaded = true
    }

    private func open(_ entry: FolderBrowserEntry) {
        switch entry.availability {
        case .local:
            switch FolderBrowserFileKind(url: entry.url) {
            case .audio, .video:
                Task { await openInPlayer(entry) }
            case .image, .pdf, .document:
                previewURL = entry.url
            }
        case .onlineOnly:
            download(entry, prioritize: true)
        case .downloading, .queued, .waitingForDevice:
            break
        }
    }

    /// Plays an indexed audio or video file in the shared player, which keeps
    /// its resume position and offers picture in picture, and repackages
    /// containers Apple's player refuses (DEC-0036). A file not indexed yet that
    /// AVFoundation can play opens in Quick Look; otherwise the reason is shown
    /// instead of a blank preview.
    private func openInPlayer(_ entry: FolderBrowserEntry) async {
        let items = await container.libraryIndexer.currentState().mediaItems
        if let item = FolderBrowserListing.mediaItem(at: entry.url, in: items), item.playbackKind.isTimeBased {
            await container.playerViewModel.prepare(toSelect: item)
            await container.playerViewModel.select(item)
            isShowingPlayer = true
            return
        }
        let playable = (try? await AVURLAsset(url: entry.url).load(.isPlayable)) ?? false
        if playable {
            previewURL = entry.url
        } else if (try? await MediaFormatRegistry.standard.metadata(for: entry.url)) != nil {
            unplayableMessage = "\(entry.name) is still being added to Media. Try again in a moment."
        } else {
            unplayableMessage = "\(entry.name) uses a format Mississipeer can't play yet, such as VP9 or WMV video. It is on this device; you can share it to another app."
        }
    }

    private func canRemove(_ entry: FolderBrowserEntry) -> Bool {
        guard let folder else { return false }
        return FolderBrowserListing.canRemoveDownload(
            path(of: entry),
            mode: folder.mode, isSelective: folder.isSelective,
            selectedPaths: folder.selectedPaths, onlineOnlyPaths: folder.onlineOnlyPaths
        )
    }

    /// Swipe left: remove this device's copy, or stop a pending download. The
    /// file stays on other devices and its Media row and position are kept.
    @ViewBuilder private func trailingSwipeActions(for entry: FolderBrowserEntry) -> some View {
        if canRemove(entry) {
            Button {
                removeDownload(entry)
            } label: {
                Label(entry.availability.isPending ? "Stop Download" : "Remove Download", systemImage: "icloud.and.arrow.up")
            }
            .tint(.red)
        }
    }

    /// Swipe right: download (first in line) what is not here; preview or share
    /// a file that is.
    @ViewBuilder private func leadingSwipeActions(for entry: FolderBrowserEntry) -> some View {
        if !entry.isLocal {
            Button {
                download(entry, prioritize: true)
            } label: {
                Label(entry.availability == .onlineOnly ? "Download" : "Prioritize", systemImage: "arrow.down.circle")
            }
            .tint(.accentColor)
        } else if !entry.isDirectory {
            ShareLink(item: entry.url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .tint(.blue)
            Button {
                previewURL = entry.url
            } label: {
                Label("Quick Look", systemImage: "eye")
            }
            .tint(.gray)
        }
    }

    private func removeDownload(_ entry: FolderBrowserEntry) {
        guard let folder else { return }
        let relativePath = path(of: entry)
        Task { await viewModel.makeOnlineOnly([relativePath], in: folder) }
    }

    /// The row turns to "Waiting to download" at once, before the engine
    /// answers, so a swipe never waits on it and the next swipe can follow.
    private func download(_ entry: FolderBrowserEntry, prioritize: Bool) {
        guard let folder else { return }
        if entry.availability == .onlineOnly {
            if let index = shown.firstIndex(where: { $0.id == entry.id }) { shown[index].availability = .queued }
            if let index = allEntries.firstIndex(where: { $0.id == entry.id }) { allEntries[index].availability = .queued }
        }
        let relativePath = path(of: entry)
        Task { await viewModel.download([relativePath], in: folder, prioritize: prioritize) }
    }

    @ViewBuilder private func contextMenu(for entry: FolderBrowserEntry) -> some View {
        let relativePath = path(of: entry)
        let canChoose = FolderBrowserListing.canChoose(
            relativePath, isSelective: folder?.isSelective ?? false,
            selectedPaths: folder?.selectedPaths ?? [], onlineOnlyPaths: folder?.onlineOnlyPaths ?? []
        )
        let canRemove = folder.map {
            FolderBrowserListing.canRemoveDownload(
                relativePath, mode: $0.mode, isSelective: $0.isSelective,
                selectedPaths: $0.selectedPaths, onlineOnlyPaths: $0.onlineOnlyPaths
            )
        } ?? false
        if canChoose {
            Button {
                download(entry, prioritize: false)
            } label: {
                Label(entry.isDirectory ? "Download Folder" : "Download", systemImage: "arrow.down.circle")
            }
        }
        if !entry.isLocal || (entry.isDirectory && canChoose) || (entry.isDirectory && folder?.needBytes ?? 0 > 0) {
            Button {
                download(entry, prioritize: true)
            } label: {
                Label("Prioritize Download", systemImage: "arrow.up.to.line.circle")
            }
        }
        if entry.isLocal, !entry.isDirectory {
            Button {
                previewURL = entry.url
            } label: {
                Label("Quick Look", systemImage: "eye")
            }
            ShareLink(item: entry.url) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }
        if canRemove {
            Divider()
            Button(role: .destructive) {
                removeDownload(entry)
            } label: {
                Label(entry.availability.isPending ? "Stop Download" : "Remove Download", systemImage: "icloud.and.arrow.up")
            }
        }
    }

    /// Shown at the top of a selective folder: what selective means and the
    /// switch to download everything.
    private func selectiveBanner(_ folder: SyncFolder) -> some View {
        let takesNewFiles = folder.selectedPaths.contains(SelectiveIgnorePatterns.wholeFolder)
        return VStack(alignment: .leading, spacing: 8) {
            Label(takesNewFiles ? "Selective sync is on" : "Only files you choose download", systemImage: "icloud.and.arrow.down")
                .font(.subheadline.weight(.semibold))
            Text("Tap an online-only file to download it. Swipe left on a download to remove it from this device and free space; it stays on your other devices.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Download Everything…") { isConfirmingDownloadEverything = true }
                if !SyncViewModel.downloadedPaths(in: folder, under: relativeDirectory).isEmpty {
                    Button(isRoot ? "Remove All Downloads…" : "Remove Downloads Here…", role: .destructive) {
                        isConfirmingRemoveAll = true
                    }
                }
            }
            .font(.subheadline)
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }

    private var downloadEverythingMessage: String {
        guard let folder else { return "" }
        let size = ByteCountFormatter.string(fromByteCount: folder.totalBytes, countStyle: .file)
        var text = "All \(size) of \(folder.name) downloads to this device and stays in sync."
        if let time = TransferEstimate.text(remainingBytes: folder.totalBytes, bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond) {
            text += " At the current speed that takes \(time)."
        }
        text += " You can turn selective sync back on later."
        return text
    }

    /// Counts each subfolder off the main thread, filling rows in as it goes.
    /// A newer reload cancels it.
    /// Only subfolders not counted yet are walked: a reload with the same
    /// listing keeps the totals it has, so syncing does not re-walk every
    /// subfolder of a large folder over and over.
    private func summarize() async {
        for entry in entries where entry.isDirectory && summaries[entry.url] == nil {
            let url = entry.url
            let summary = await Task.detached(priority: .utility) {
                FolderBrowserListing.summary(of: url)
            }.value
            guard !Task.isCancelled else { return }
            summaries[url] = summary
        }
        if sort == .size { arrange() }
    }
}

/// One browser row. Equatable, so a sync snapshot that redraws the browser
/// skips rows whose item and text did not change.
private struct IOSFolderBrowserRow: View, Equatable {
    /// Where a pending item's progress comes from.
    struct Progress {
        let model: TransferProgressModel
        let folderID: UUID
        let path: String
        let folderRate: Double?
    }

    let entry: FolderBrowserEntry
    let subtitle: String
    var progress: Progress?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.subtitle == rhs.subtitle
            && lhs.progress?.path == rhs.progress?.path && lhs.progress?.folderID == rhs.progress?.folderID
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if entry.isDirectory {
                    FolderRowIcon()
                } else {
                    FileKindTile(kind: FolderBrowserFileKind(url: entry.url))
                }
            }
            .opacity(entry.isLocal ? 1 : 0.45)
            .overlay(alignment: .bottomTrailing) { AvailabilityBadge(availability: entry.availability) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.name)
                        .font(.title3)
                        .lineLimit(2)
                    FinderTagDots(colors: entry.tagColors)
                }
                if let progress {
                    RowDownloadProgress(
                        model: progress.model, folderID: progress.folderID, path: progress.path,
                        isDirectory: entry.isDirectory, fallback: subtitle, folderRate: progress.folderRate
                    )
                } else {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

/// A small badge on an item's icon: a cloud when it is online only, an arrow
/// while it downloads, a clock while it waits its turn, a warning cloud while no
/// device that has it is connected, nothing when it is on this device.
struct AvailabilityBadge: View {
    let availability: FolderItemAvailability

    var body: some View {
        switch availability {
        case .local:
            EmptyView()
        case .onlineOnly:
            badge("icloud.fill", color: .secondary)
                .accessibilityLabel("Online only")
        case .downloading:
            badge("arrow.down.circle.fill", color: .accentColor)
                .accessibilityLabel("Downloading")
        case .queued:
            badge("clock.fill", color: .accentColor)
                .accessibilityLabel("Waiting to download")
        case .waitingForDevice:
            badge("exclamationmark.icloud.fill", color: .orange)
                .accessibilityLabel("Waiting for a device")
        }
    }

    private func badge(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .background(Circle().fill(Color(uiColor: .systemBackground)).padding(-1))
            .offset(x: 2, y: 2)
    }
}

/// A coloured tile with the file's kind, in place of a thumbnail.
private struct FileKindTile: View {
    let kind: FolderBrowserFileKind

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(color)
            .frame(width: 40, height: 40)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 46, height: 40)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch kind {
        case .audio: "music.note"
        case .video: "film"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .document: "doc.fill"
        }
    }

    private var color: Color {
        switch kind {
        case .audio: .pink
        case .video: .purple
        case .image: .green
        case .pdf: .red
        case .document: .gray
        }
    }
}
#endif
