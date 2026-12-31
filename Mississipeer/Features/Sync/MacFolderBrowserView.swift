#if os(macOS)
import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// One row of the Mac folder browser's table. Sizes of subfolders fill in once
/// counted, so the row carries its own sortable values.
private struct MacBrowserRow: Identifiable, Hashable {
    var entry: FolderBrowserEntry
    var size: Int64
    var summary: FolderBrowserSummary?
    var kind: String
    /// Sorts on-this-Mac first, then downloading, queued, waiting, online only.
    var availabilityRank: Int

    var id: URL { entry.url }
    var name: String { entry.name }
    var modified: Date { entry.modifiedAt ?? .distantPast }
    /// Items not on this Mac have no creation date and sort by modification.
    var created: Date { entry.createdAt ?? entry.modifiedAt ?? .distantPast }
    /// Folders sort ahead of files whatever the column.
    var folderFirst: Int { entry.isDirectory ? 0 : 1 }
}

/// Read-only view of a synced folder inside the Mac app's Folders screen, so its
/// files can be browsed without Finder. Subfolders open in place with a clickable
/// path; files open in Quick Look or their default app. Reveal in Finder stays at
/// the top. Items other devices have but this Mac does not are listed as online
/// only or downloading, and can be downloaded or prioritised (DEC-0031). Like the
/// iPhone browser it never moves, renames or deletes anything (DEC-0030).
struct MacFolderBrowserView: View {
    let folderID: UUID
    let root: URL
    @ObservedObject var viewModel: SyncViewModel
    @Binding var searchText: String
    let onClose: () -> Void
    let onShowDetails: () -> Void

    @State private var directory: URL
    @State private var entries: [FolderBrowserEntry] = []
    @State private var summaries: [URL: FolderBrowserSummary] = [:]
    @State private var selection = Set<URL>()
    @State private var sortOrder = [KeyPathComparator(\MacBrowserRow.name, comparator: .localizedStandard)]
    @AppStorage("folderBrowserFilter") private var filter: FolderBrowserFilter = .all
    @AppStorage("folderBrowserDownloadedOnly") private var downloadedOnly = false
    /// Finder tag colors to show; empty shows everything. Cleared on opening
    /// another folder, as on iPhone and iPad, because tags differ per folder.
    @State private var tags = Set<FinderTagColor>()
    @State private var hasLoaded = false
    /// The directory the current listing is of, so a reload of the same folder
    /// can wait for it to settle while opening another lists at once.
    @State private var loadedDirectory: URL?
    @State private var failed = false
    @State private var previewURL: URL?
    @State private var remote: [RemoteFolderEntry]?
    @State private var isConfirmingDownloadEverything = false
    @State private var isConfirmingRemoveAll = false

    init(
        folderID: UUID,
        root: URL,
        viewModel: SyncViewModel,
        searchText: Binding<String>,
        onClose: @escaping () -> Void,
        onShowDetails: @escaping () -> Void
    ) {
        self.folderID = folderID
        self.root = root
        self.viewModel = viewModel
        _searchText = searchText
        self.onClose = onClose
        self.onShowDetails = onShowDetails
        _directory = State(initialValue: root)
    }

    private var folder: SyncFolder? {
        viewModel.snapshot.folders.first { $0.id == folderID }
    }

    /// Changes as files arrive, so the list stays current while a folder syncs.
    private var refreshKey: String {
        guard let folder else { return directory.path }
        return "\(directory.path)-\(folder.totalItems)-\(Int(folder.progress * 100))-\(folder.selectedPaths.count)-\(folder.onlineOnlyPaths.count)-\(folder.isSelective)"
    }

    private var relativeDirectory: String { FolderBrowserListing.relativePath(of: directory, root: root) }

    private var allEntries: [FolderBrowserEntry] {
        FolderBrowserListing.merged(
            local: entries,
            remote: remote,
            directory: directory,
            isSelective: folder?.isSelective ?? false,
            selectedPaths: folder?.selectedPaths ?? [],
            onlineOnlyPaths: folder?.onlineOnlyPaths ?? []
        )
    }

    private var rows: [MacBrowserRow] {
        let filtered = FolderBrowserListing.arranged(allEntries, sort: .name, ascending: true, filter: filter, downloadedOnly: downloadedOnly, tags: tags, summaries: summaries)
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let matching = query.isEmpty ? filtered : filtered.filter { $0.name.localizedStandardContains(query) }
        let mapped = matching.map { entry in
            MacBrowserRow(
                entry: entry,
                size: entry.isDirectory ? (summaries[entry.url]?.byteCount ?? -1) : entry.byteCount,
                summary: summaries[entry.url],
                kind: Self.kindLabel(for: entry),
                availabilityRank: entry.availability.rank
            )
        }
        return mapped.sorted { lhs, rhs in
            if lhs.folderFirst != rhs.folderFirst { return lhs.folderFirst < rhs.folderFirst }
            for comparator in sortOrder {
                switch comparator.compare(lhs, rhs) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: continue
                }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    var body: some View {
        let allEntries = allEntries
        let rows = rows
        VStack(spacing: 0) {
            header
            FolderBrowserFilterBar(
                filter: $filter,
                downloadedOnly: $downloadedOnly,
                tags: $tags,
                availableTags: FolderBrowserListing.tagColors(in: allEntries),
                showsDownloadedToggle: allEntries.contains { !$0.isLocal }
            )
            Divider()
            if let folder, folder.isSelective, directory == root {
                selectiveBar(folder)
                Divider()
            }
            table(rows)
                .overlay { emptyState(shown: rows) }
            Divider()
            footer(rows)
        }
        .quickLookPreview($previewURL, in: rows.filter { !$0.entry.isDirectory && $0.entry.isLocal }.map(\.entry.url))
        .confirmationDialog("Download everything in this folder?", isPresented: $isConfirmingDownloadEverything, titleVisibility: .visible) {
            Button("Download Everything") {
                if let folder { Task { await viewModel.downloadEverything(folder) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(downloadEverythingMessage)
        }
        .confirmationDialog(
            relativeDirectory.isEmpty ? "Remove all downloads in this folder?" : "Remove downloads in \(directory.lastPathComponent)?",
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
        .task(id: refreshKey) {
            // Opening a folder lists it at once; while the same folder syncs,
            // a burst of updates costs one reload (DEC-0038).
            if loadedDirectory == directory {
                do { try await Task.sleep(for: FolderBrowserListing.refreshCoalescing) } catch { return }
            }
            await reload()
            await summarize()
        }
        .onChange(of: directory) { _ in
            selection = []
            searchText = ""
            tags = []
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: goUp) {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .help(directory == root ? "Back to Folders" : "Enclosing Folder")
            .keyboardShortcut(.upArrow, modifiers: .command)
            .accessibilityLabel(directory == root ? "Back to Folders" : "Enclosing Folder")

            pathBar
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting(selectedURLs.isEmpty ? [directory] : selectedURLs)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .help("Show this folder, or the selected items, in Finder")

            Button(action: onShowDetails) {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .help("Folder details and actions")
            .accessibilityLabel("Folder Details")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// "Folders › Shared › Photos › 2024", each part clickable.
    private var pathBar: some View {
        let ancestry = FolderBrowserListing.ancestry(of: directory, root: root)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button("Folders", action: onClose)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                ForEach(Array(ancestry.enumerated()), id: \.offset) { index, url in
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    let isCurrent = index == ancestry.count - 1
                    Button {
                        directory = url
                    } label: {
                        Label(index == 0 ? rootTitle : url.lastPathComponent, systemImage: index == 0 ? "folder.fill" : "folder")
                            .symbolRenderingMode(.hierarchical)
                            .labelStyle(.titleAndIcon)
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    .disabled(isCurrent)
                }
            }
        }
    }

    private var rootTitle: String { folder?.name ?? root.lastPathComponent }

    // MARK: Table

    private func table(_ rows: [MacBrowserRow]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                HStack(spacing: 8) {
                    Image(nsImage: Self.icon(for: row.entry))
                        .resizable()
                        .frame(width: 18, height: 18)
                        .opacity(row.entry.isLocal ? 1 : 0.45)
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(row.entry.isLocal ? Color.primary : Color.secondary)
                    FinderTagDots(colors: row.entry.tagColors)
                }
            }
            .width(min: 200, ideal: 360)
            TableColumn("Date Modified", value: \.modified) { row in
                Text(row.entry.modifiedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 170)
            TableColumn("Date Created", value: \.created) { row in
                Text(row.entry.createdAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 170)
            TableColumn("Size", value: \.size) { row in
                Text(sizeText(row))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 110)
            TableColumn("Status", value: \.availabilityRank) { row in
                statusCell(row.entry)
            }
            .width(min: 110, ideal: 170)
            TableColumn("Kind", value: \.kind) { row in
                Text(row.kind)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 140)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            contextMenu(for: urls, rows: rows)
        } primaryAction: { urls in
            open(urls, rows: rows)
        }
    }

    @ViewBuilder private func contextMenu(for urls: Set<URL>, rows: [MacBrowserRow]) -> some View {
        let items = rows.filter { urls.contains($0.id) }
        let choosable = items.filter { canChoose($0.entry) }
        let notHere = items.filter { !$0.entry.isLocal || ($0.entry.isDirectory && (canChoose($0.entry) || (folder?.needBytes ?? 0) > 0)) }
        if !choosable.isEmpty {
            Button(choosable.count == 1 ? "Download" : "Download \(choosable.count) Items") {
                download(choosable.map(\.entry), prioritize: false)
            }
        }
        if !notHere.isEmpty {
            Button("Prioritize Download") { download(notHere.map(\.entry), prioritize: true) }
        }
        let removable = items.filter { canRemove($0.entry) }
        if !removable.isEmpty {
            let stopsOnly = removable.allSatisfy { $0.entry.availability.isPending }
            Button(stopsOnly
                   ? (removable.count == 1 ? "Stop Download" : "Stop \(removable.count) Downloads")
                   : (removable.count == 1 ? "Remove Download" : "Remove \(removable.count) Downloads")) {
                removeDownloads(removable.map(\.entry))
            }
        }
        if !choosable.isEmpty || !notHere.isEmpty || !removable.isEmpty { Divider() }
        let localItems = items.filter(\.entry.isLocal)
        if localItems.count == 1, let item = localItems.first, item.entry.isDirectory {
            Button("Open") { directory = item.entry.url }
        } else if !localItems.isEmpty {
            Button("Quick Look") {
                previewURL = localItems.first { !$0.entry.isDirectory }?.entry.url
            }
            .disabled(!localItems.contains { !$0.entry.isDirectory })
            Button(localItems.count == 1 ? "Open with Default App" : "Open \(localItems.count) Items") {
                for item in localItems { NSWorkspace.shared.open(item.entry.url) }
            }
        }
        if !localItems.isEmpty {
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(localItems.map(\.entry.url))
            }
            Button(localItems.count == 1 ? "Copy Path" : "Copy Paths") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(localItems.map(\.entry.url.path).joined(separator: "\n"), forType: .string)
            }
            if localItems.count == 1, let item = localItems.first {
                ShareLink(item: item.entry.url) { Text("Share…") }
            }
        }
    }

    private func canChoose(_ entry: FolderBrowserEntry) -> Bool {
        FolderBrowserListing.canChoose(
            FolderBrowserListing.relativePath(of: entry.url, root: root),
            isSelective: folder?.isSelective ?? false,
            selectedPaths: folder?.selectedPaths ?? [],
            onlineOnlyPaths: folder?.onlineOnlyPaths ?? []
        )
    }

    private func canRemove(_ entry: FolderBrowserEntry) -> Bool {
        guard let folder else { return false }
        return FolderBrowserListing.canRemoveDownload(
            FolderBrowserListing.relativePath(of: entry.url, root: root),
            mode: folder.mode, isSelective: folder.isSelective,
            selectedPaths: folder.selectedPaths, onlineOnlyPaths: folder.onlineOnlyPaths
        )
    }

    private func removeDownloads(_ entries: [FolderBrowserEntry]) {
        guard let folder else { return }
        let paths = entries.map { FolderBrowserListing.relativePath(of: $0.url, root: root) }
        Task { await viewModel.makeOnlineOnly(paths, in: folder) }
    }

    private func download(_ entries: [FolderBrowserEntry], prioritize: Bool) {
        guard let folder else { return }
        let paths = entries.map { FolderBrowserListing.relativePath(of: $0.url, root: root) }
        Task { await viewModel.download(paths, in: folder, prioritize: prioritize) }
    }

    @ViewBuilder private func statusCell(_ entry: FolderBrowserEntry) -> some View {
        let rate = viewModel.snapshot.estimateBytesPerSecond
        switch entry.availability {
        case .local:
            Text("On this Mac").foregroundStyle(.tertiary)
        case .onlineOnly:
            Label(entry.isDirectory
                  ? "Online only"
                  : TransferEstimate.text(remainingBytes: entry.byteCount, bytesPerSecond: rate).map { "Online only · \($0)" } ?? "Online only",
                  systemImage: "icloud")
                .foregroundStyle(.secondary)
                .help("Double-click to download")
        case .downloading:
            Label(entry.isDirectory
                  ? "Downloading"
                  : TransferEstimate.text(remainingBytes: entry.byteCount, bytesPerSecond: rate).map { "Downloading · \($0)" } ?? "Downloading",
                  systemImage: "arrow.down.circle")
                .foregroundStyle(Color.accentColor)
        case .queued:
            Label("Waiting to download", systemImage: "clock")
                .foregroundStyle(Color.accentColor)
        case .waitingForDevice:
            Label("Waiting for a device", systemImage: "exclamationmark.icloud")
                .foregroundStyle(.orange)
                .help("No connected device has this item. It downloads when one connects.")
        }
    }

    private func selectiveBar(_ folder: SyncFolder) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.and.arrow.down").foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Selective sync is on").font(.callout.weight(.semibold))
                Text(folder.selectedPaths.contains(SelectiveIgnorePatterns.wholeFolder)
                     ? "Right-click an item and choose Remove Download to free its space. Double-click an online-only file to get it back. New files keep downloading."
                     : "Only files you choose download. Double-click an online-only file; right-click to prioritize or to remove a download.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !SyncViewModel.downloadedPaths(in: folder, under: relativeDirectory).isEmpty {
                Button(relativeDirectory.isEmpty ? "Remove All Downloads…" : "Remove Downloads Here…") {
                    isConfirmingRemoveAll = true
                }
            }
            Button("Download Everything…") { isConfirmingDownloadEverything = true }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var downloadEverythingMessage: String {
        guard let folder else { return "" }
        let size = ByteCountFormatter.string(fromByteCount: folder.totalBytes, countStyle: .file)
        var text = "All \(size) of \(folder.name) downloads to this Mac and stays in sync."
        if let time = TransferEstimate.text(remainingBytes: folder.totalBytes, bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond) {
            text += " At the current speed that takes \(time)."
        }
        return text + " You can turn selective sync back on later."
    }

    /// Double-click or Return: a folder opens in place, a file opens in Quick Look.
    private func open(_ urls: Set<URL>, rows: [MacBrowserRow]) {
        let items = rows.filter { urls.contains($0.id) }
        if items.count == 1, let item = items.first {
            if item.entry.isDirectory {
                directory = item.entry.url
            } else if item.entry.availability == .onlineOnly {
                download([item.entry], prioritize: true)
            } else if item.entry.isLocal {
                previewURL = item.entry.url
            }
        } else {
            for item in items where !item.entry.isDirectory && item.entry.isLocal { NSWorkspace.shared.open(item.entry.url) }
        }
    }

    @ViewBuilder private func emptyState(shown: [MacBrowserRow]) -> some View {
        if failed {
            unavailable("This Folder Could Not Be Read", symbol: "exclamationmark.triangle",
                        message: "It may have been moved, or Mississipeer may have lost access to it.")
        } else if hasLoaded, allEntries.isEmpty {
            unavailable("No Files Here", symbol: "folder",
                        message: "Files appear here once they have reached this Mac.")
        } else if hasLoaded, shown.isEmpty {
            VStack(spacing: 10) {
                unavailable(downloadedOnly && searchText.isEmpty && tags.isEmpty ? "Nothing Downloaded" : "Nothing Matches",
                            symbol: downloadedOnly && searchText.isEmpty && tags.isEmpty ? "arrow.down.circle" : "magnifyingglass",
                            message: !searchText.isEmpty ? "No items named “\(searchText)” in this folder."
                                : !tags.isEmpty ? "Nothing here has \(FolderRowText.tagNames(tags)) and matches the other filters."
                                : downloadedOnly ? "Nothing here is on this Mac yet."
                                : "No \(filter.label.lowercased()) in this folder.")
                Button("Show All Items") { filter = .all; downloadedOnly = false; tags = []; searchText = "" }
            }
        }
    }

    private func unavailable(_ title: String, symbol: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.title3.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .allowsHitTesting(false)
    }

    private func footer(_ rows: [MacBrowserRow]) -> some View {
        let folders = rows.filter(\.entry.isDirectory).count
        let files = rows.count - folders
        let bytes = rows.filter { !$0.entry.isDirectory }.reduce(Int64(0)) { $0 + $1.entry.byteCount }
        let onlineOnly = rows.filter { $0.entry.availability == .onlineOnly }.count
        var parts: [String] = []
        if folders > 0 { parts.append(folders == 1 ? "1 folder" : "\(folders) folders") }
        parts.append(files == 1 ? "1 file" : "\(files.formatted()) files")
        if files > 0 { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        if onlineOnly > 0 { parts.append("\(onlineOnly) online only") }
        if !selection.isEmpty { parts.append("\(selection.count) selected") }
        return HStack {
            Text(parts.joined(separator: " · "))
            Spacer()
            if let folder, folder.needBytes > 0, !folder.isPaused {
                let left = ByteCountFormatter.string(fromByteCount: folder.needBytes, countStyle: .file)
                if let time = TransferEstimate.text(remainingBytes: folder.needBytes, bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond) {
                    Text("\(left) to download · \(time) left")
                } else {
                    Text("\(left) to download")
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: Helpers

    private var selectedURLs: [URL] { Array(selection) }

    private func goUp() {
        let ancestry = FolderBrowserListing.ancestry(of: directory, root: root)
        if ancestry.count > 1 {
            directory = ancestry[ancestry.count - 2]
        } else {
            onClose()
        }
    }

    private func sizeText(_ row: MacBrowserRow) -> String {
        if row.entry.isDirectory {
            guard let summary = row.summary else { return "—" }
            let count = summary.fileCount == 1 ? "1 item" : "\(summary.fileCount.formatted()) items"
            return summary.fileCount == 0 ? "Empty" : "\(ByteCountFormatter.string(fromByteCount: summary.byteCount, countStyle: .file)), \(count)"
        }
        return ByteCountFormatter.string(fromByteCount: row.entry.byteCount, countStyle: .file)
    }

    private static func kindLabel(for entry: FolderBrowserEntry) -> String {
        if entry.isDirectory { return "Folder" }
        return UTType(filenameExtension: entry.url.pathExtension, conformingTo: .item)?.localizedDescription ?? "Document"
    }

    private static func icon(for entry: FolderBrowserEntry) -> NSImage {
        if entry.isLocal { return NSWorkspace.shared.icon(forFile: entry.url.path) }
        if entry.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        let type = UTType(filenameExtension: entry.url.pathExtension, conformingTo: .item) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }

    private func reload() async {
        let directory = directory
        let root = root
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws -> [FolderBrowserEntry] in
                // A directory only other devices have yet is empty here, not unreadable.
                guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
                return try FolderBrowserListing.entries(in: directory, root: root)
            }
        }.value
        let remote: [RemoteFolderEntry]? = if let folder { await viewModel.remoteEntries(in: folder, directory: relativeDirectory) } else { nil }
        guard !Task.isCancelled else { return }
        self.remote = remote
        switch result {
        case let .success(entries):
            if entries != self.entries || loadedDirectory != directory { summaries = [:] }
            self.entries = entries
            failed = false
        case .failure:
            self.entries = []
            failed = true
        }
        loadedDirectory = directory
        hasLoaded = true
    }

    /// Counts each subfolder off the main thread, filling rows in as it goes.
    /// Subfolders already counted for this listing are not walked again.
    private func summarize() async {
        for entry in entries where entry.isDirectory && summaries[entry.url] == nil {
            let url = entry.url
            let summary = await Task.detached(priority: .utility) {
                FolderBrowserListing.summary(of: url)
            }.value
            guard !Task.isCancelled else { return }
            summaries[url] = summary
        }
    }
}
#endif
