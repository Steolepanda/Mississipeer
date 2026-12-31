#if os(macOS)
import AppKit
import PeerSyncKit
import SwiftUI
import UniformTypeIdentifiers

private enum FolderImportRequest {
    case addFolder
    case joinShare(ShareInvite)
    case acceptPendingFolder(PendingFolder)
    case acceptAll([PendingFolder])

    var allowsSeveral: Bool { if case .addFolder = self { true } else { false } }
}

struct MacSyncFoldersView: View {
    @StateObject private var viewModel: SyncViewModel
    private let controller: any SyncthingControlling
    @Binding private var addAction: SyncAddAction?
    @State private var isImportingFolder = false
    @State private var folderImportRequest: FolderImportRequest?
    @State private var folderToMakeSelective: SyncFolder?
    @State private var modeChange: (folder: SyncFolder, mode: SyncFolderMode)?
    @State private var folderToStop: SyncFolder?
    @State private var isShowingShareKey = false
    @State private var shareKeyText = ""
    @State private var queuedFolderURL: URL?
    @State private var shareToShow: ManagedShareRecord?
    @State private var shares: [ManagedShareRecord] = []
    @State private var searchText = ""
    @State private var filter: SyncFolderFilter = .all
    @State private var detailFolder: SyncFolder?
    @State private var peerListFolder: SyncFolder?
    @State private var selectedRowID: UUID?
    @State private var hoveredRowID: UUID?
    @State private var compactLayout = false
    /// The folder whose files are shown in place of the list.
    @State private var browsingFolderID: UUID?
    @State private var folderToDownloadEverything: SyncFolder?
    @State private var isShowingSyncStatus = false
    @State private var folderToMakePrivate: SyncFolder?
    @State private var folderToClear: SyncFolder?
    @State private var projectFolder: SyncFolder?
    @State private var conflictFolder: SyncFolder?
    @State private var oldVersionsFolder: SyncFolder?
    /// A folder to show once the list has loaded.
    @State private var folderToShow: (id: UUID, conflicts: Bool)?
    @State private var groupFilter: SyncFolderGroupFilter = .all
    @State private var isEditingGroups = false
    @State private var dropTargetSection: String?
    @State private var foldersToAdd: FolderImportRequestItem?
    @State private var foldersToAccept: FolderAcceptRequest?
    @State private var exportRequest: FolderExportRequest?
    @State private var openedExport: FolderFileRequest?
    @State private var isChoosingExport = false
    @State private var joinWithExistingFiles: (invite: ShareInvite, url: URL)?
    @AppStorage(CollapsedFolderGroups.groupingKey) private var isGrouped = true
    @AppStorage(FolderListSort.storageKey) private var sort = FolderListSort()
    @AppStorage(CollapsedFolderGroups.storageKey) private var collapsedGroups = CollapsedFolderGroups()
    @Environment(\.privateModeLock) private var privateModeLock

    init(
        engine: any SyncEngineProtocol,
        controller: any SyncthingControlling,
        indexer: any MediaLibraryIndexing,
        addAction: Binding<SyncAddAction?>
    ) {
        self.controller = controller
        _addAction = addAction
        _viewModel = StateObject(wrappedValue: SyncViewModel(engine: engine, controller: controller, indexer: indexer))
    }

    var body: some View {
        Group {
            if let folder = browsingFolder, let root = folder.localURL {
                MacFolderBrowserView(
                    folderID: folder.id,
                    root: root,
                    viewModel: viewModel,
                    searchText: $searchText,
                    onClose: closeBrowser,
                    onShowDetails: { detailFolder = folder }
                )
                .id(folder.id)
            } else {
                folderList
            }
        }
        .searchable(text: $searchText, prompt: browsingFolder == nil ? "Search folders" : "Search this folder")
        .modifier(FolderFileSheets(
            viewModel: viewModel, controller: controller,
            export: $exportRequest, opened: $openedExport, isChoosingFile: $isChoosingExport
        ))
        .task {
            await viewModel.load()
            await reloadShares()
            consumeAddAction()
        }
        .onChange(of: viewModel.snapshot) { _ in
            // A disconnected folder closes its browser.
            if browsingFolderID != nil, browsingFolder == nil { browsingFolderID = nil }
            showRequestedFolder()
            Task { await reloadSharesAndResolveQueuedShare() }
        }
        .onChange(of: addAction) { _ in consumeAddAction() }
        .confirmationDialog("Download everything in this folder?", isPresented: Binding(
            get: { folderToDownloadEverything != nil }, set: { if !$0 { folderToDownloadEverything = nil } }
        ), titleVisibility: .visible) {
            Button("Download Everything") {
                guard let folder = folderToDownloadEverything else { return }
                folderToDownloadEverything = nil
                Task { await viewModel.downloadEverything(folder) }
            }
            Button("Cancel", role: .cancel) { folderToDownloadEverything = nil }
        } message: {
            if let folder = folderToDownloadEverything {
                Text(downloadEverythingMessage(folder))
            }
        }
        .confirmationDialog("Turn on selective sync for this folder?", isPresented: Binding(
            get: { folderToMakeSelective != nil }, set: { if !$0 { folderToMakeSelective = nil } }
        ), titleVisibility: .visible) {
            Button("Turn On Selective Sync") {
                guard let folder = folderToMakeSelective else { return }
                folderToMakeSelective = nil
                Task { await viewModel.turnOnSelectiveSync(folder) }
            }
            Button("Cancel", role: .cancel) { folderToMakeSelective = nil }
        } message: {
            if let folder = folderToMakeSelective { Text(SyncViewModel.turnOnSelectiveMessage(folder)) }
        }
        .fileImporter(
            isPresented: $isImportingFolder, allowedContentTypes: [.folder],
            allowsMultipleSelection: folderImportRequest?.allowsSeveral ?? false
        ) { result in
            handleFolderImport(result)
        }
        .sheet(item: $foldersToAdd) { request in
            FolderImportView(
                request: request,
                synced: syncedURLs,
                groups: viewModel.snapshot.folderGroups,
                devices: viewModel.snapshot.devices,
                onAdd: { await viewModel.addFolders($0, newGroup: $1) },
                onClose: { foldersToAdd = nil }
            )
        }
        .sheet(item: $foldersToAccept) { request in
            FolderAcceptView(
                request: request,
                synced: syncedURLs,
                onAccept: { await viewModel.accept($0) },
                onClose: { foldersToAccept = nil }
            )
        }
        .confirmationDialog("Use the files already in this folder?", isPresented: Binding(
            get: { joinWithExistingFiles != nil }, set: { if !$0 { joinWithExistingFiles = nil } }
        ), titleVisibility: .visible) {
            Button("Use Existing Files") {
                guard let join = joinWithExistingFiles else { return }
                joinWithExistingFiles = nil
                Task { await joinShare(join.invite, at: join.url, usingExistingFiles: true) }
            }
            Button("Cancel", role: .cancel) { joinWithExistingFiles = nil }
        } message: {
            if let join = joinWithExistingFiles { Text(existingFilesMessage(join.invite, at: join.url)) }
        }
        .alert("Two-way sync can modify files", isPresented: Binding(
            get: { modeChange != nil }, set: { if !$0 { modeChange = nil } }
        )) {
            Button("Enable Two-Way", role: .destructive) {
                guard let change = modeChange else { return }
                modeChange = nil
                Task { await viewModel.setMode(change.mode, for: change.folder) }
            }
            Button("Cancel", role: .cancel) { modeChange = nil }
        } message: {
            Text("Changes and deletions can travel in both directions. Mississipeer never resolves conflicting versions automatically.")
        }
        .confirmationDialog("Disconnect this library from this Mac?", isPresented: Binding(
            get: { folderToStop != nil }, set: { if !$0 { folderToStop = nil } }
        ), titleVisibility: .visible) {
            Button("Disconnect Library", role: .destructive) {
                guard let folder = folderToStop else { return }
                folderToStop = nil
                Task { await viewModel.stop(folder) }
            }
            Button("Cancel", role: .cancel) { folderToStop = nil }
        } message: {
            Text("Your files and saved playback positions stay on disk. This folder leaves sync and is hidden from the media library until added again.")
        }
        .confirmationDialog("Remove all downloads in this folder?", isPresented: Binding(
            get: { folderToClear != nil }, set: { if !$0 { folderToClear = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Downloads", role: .destructive) {
                guard let folder = folderToClear else { return }
                folderToClear = nil
                Task { await viewModel.removeAllDownloads(in: folder) }
            }
            Button("Cancel", role: .cancel) { folderToClear = nil }
        } message: {
            Text(SyncViewModel.removeAllDownloadsMessage)
        }
        .confirmationDialog("Make this folder private?", isPresented: Binding(
            get: { folderToMakePrivate != nil }, set: { if !$0 { folderToMakePrivate = nil } }
        ), titleVisibility: .visible) {
            Button("Make Private") {
                guard let folder = folderToMakePrivate else { return }
                folderToMakePrivate = nil
                let canAuthenticate = privateModeLock?.canAuthenticate ?? false
                Task { await viewModel.setPrivate(true, for: folder, canAuthenticate: canAuthenticate) }
            }
            Button("Cancel", role: .cancel) { folderToMakePrivate = nil }
        } message: {
            Text("It keeps syncing, but it is hidden from Folders and Media until you click the lock and use Touch ID or your login password. On this Mac its files stay where they are and remain visible in Finder. Private hides the folder; it does not encrypt it.")
        }
        .sheet(isPresented: $isShowingShareKey) {
            ShareKeyEntryView(
                controller: controller,
                initialText: shareKeyText,
                onValidated: { invite in
                    isShowingShareKey = false
                    presentFolderImporter(for: .joinShare(invite))
                }
            )
        }
        .sheet(item: $shareToShow) { share in
            ShareFolderView(share: share, controller: controller)
        }
        .sheet(isPresented: $isEditingGroups) {
            FolderGroupsEditor(groups: viewModel.snapshot.folderGroups) { groups in
                Task { await viewModel.setGroups(groups) }
            }
        }
        .sheet(item: $projectFolder) { folder in
            ProjectFolderView(
                folder: folder,
                loadHistory: { await viewModel.gitHistory(of: folder) },
                onSaveHistory: { await viewModel.saveGitHistory(of: folder) },
                onRestoreHistory: { await viewModel.restoreGitHistory($0, in: folder) },
                onSave: { await viewModel.setProject($0, for: folder) },
                onClose: { projectFolder = nil }
            )
        }
        .sheet(item: $conflictFolder) { folder in
            FolderConflictsView(
                folder: folder, deviceName: { deviceName(shortID: $0) },
                onChanged: { Task { await viewModel.rescan(folder) } }, onClose: { conflictFolder = nil }
            )
        }
        .sheet(item: $oldVersionsFolder) { folder in
            OldVersionsView(folder: folder, onChanged: { Task { await viewModel.rescan(folder) } }, onClose: { oldVersionsFolder = nil })
        }
        .sheet(item: $peerListFolder) { folder in
            FolderPeerListView(viewModel: viewModel, folderID: folder.id) { peerListFolder = nil }
        }
        .sheet(item: $detailFolder) { folder in
            if let row = viewModel.unifiedRows.first(where: { $0.id == folder.id }) {
                folderDetail(row)
            } else {
                VStack { Text("This folder is no longer registered."); Button("Done") { detailFolder = nil } }.padding(24)
            }
        }
        .alert("Sync needs attention", isPresented: Binding(
            get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } }
        )) { Button("OK") { viewModel.errorMessage = nil } } message: {
            Text(viewModel.errorMessage ?? "Unknown error")
        }
    }

    private var browsingFolder: SyncFolder? {
        guard let id = browsingFolderID else { return nil }
        return viewModel.snapshot.folders.first { $0.id == id && $0.localURL != nil }
    }

    private func openBrowser(_ row: UnifiedSyncFolderRow) {
        guard !row.isRemoteOnly, row.folder.localURL != nil else {
            detailFolder = row.folder
            return
        }
        selectedRowID = row.id
        searchText = ""
        browsingFolderID = row.id
    }

    private func closeBrowser() {
        searchText = ""
        browsingFolderID = nil
    }

    private var folderList: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            if filter == .changes {
                RecentChangesView(viewModel: viewModel, searchText: searchText, onShowOldVersions: { oldVersionsFolder = $0 })
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        serviceBanner
                        pendingSection
                        folderSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            Divider()
            statusBar
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onAppear { compactLayout = proxy.size.width < 960 }
                    .onChange(of: proxy.size.width) { compactLayout = $0 < 960 }
            }
        }
    }

    /// Resilio-style text tabs; search lives in the toolbar.
    private var filterBar: some View {
        let countable = countableRows
        return HStack(spacing: 4) {
            ForEach(SyncFolderFilter.allCases) { option in
                Button { filter = option } label: {
                    HStack(spacing: 5) {
                        Text(option.rawValue)
                        if let count = option.count(in: countable) {
                            Text(count.formatted())
                                .monospacedDigit()
                                .foregroundStyle(option == .attention ? Color.orange : Color.secondary)
                        }
                    }
                        .lineLimit(1)
                        .fontWeight(filter == option ? .semibold : .regular)
                        .foregroundStyle(filter == option ? AppTheme.accent : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if option != SyncFolderFilter.allCases.last {
                    Divider().frame(height: 14)
                }
            }
            Spacer()
            Menu {
                FolderGroupFilterItems(
                    groups: viewModel.snapshot.folderGroups,
                    filter: $groupFilter,
                    isGrouped: $isGrouped,
                    onExport: { exportRequest = FolderExportRequest(filter: groupFilter, snapshot: viewModel.snapshot) },
                    onEdit: { isEditingGroups = true }
                )
            } label: {
                Text(groupFilter.title(in: viewModel.snapshot.folderGroups))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Show one color group, or change how folders are grouped")
            .accessibilityLabel("Color groups")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    /// Pause All pauses every folder individually, so the owner can then
    /// resume just the one folder they want to sync.
    private var statusBar: some View {
        let allPaused = SyncViewModel.isEverythingPaused(viewModel.snapshot)
        let hasPausable = !SyncViewModel.pausableFolders(in: viewModel.snapshot).isEmpty
        return HStack(spacing: 12) {
            Button {
                Task { await viewModel.setAllPaused(!allPaused) }
            } label: {
                Label(allPaused ? "Resume All" : "Pause All", systemImage: allPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.borderless)
            .disabled(!hasPausable || viewModel.isWorking)
            .help(allPaused ? "Resume every folder" : "Pause every folder. Resume any single folder from its row.")
            Spacer()
            Text(SyncViewModel.statusSummary(for: viewModel.snapshot))
                .foregroundStyle(.secondary)
            Spacer()
            PeerTransportBadge(transports: viewModel.snapshot.connectionTransports)
                .foregroundStyle(.secondary)
            if let rate = viewModel.snapshot.downloadBytesPerSecond, rate >= TransferEstimate.minimumRate {
                Label(TransferEstimate.rateText(rate), systemImage: "arrow.down")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if viewModel.isWorking {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    isShowingSyncStatus.toggle()
                } label: {
                    Image(systemName: viewModel.snapshot.serviceState == .running ? "waveform.path.ecg" : "exclamationmark.triangle")
                        .foregroundStyle(viewModel.snapshot.serviceState == .running ? Color.secondary : Color.orange)
                }
                .buttonStyle(.borderless)
                .help("Sync status")
                .accessibilityLabel("Sync status")
                .popover(isPresented: $isShowingSyncStatus, arrowEdge: .top) {
                    MacSyncStatusPopover(viewModel: viewModel)
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder private var serviceBanner: some View {
        if viewModel.snapshot.serviceState != .running || viewModel.snapshot.errorMessage != nil {
            HStack(spacing: 14) {
                Image(systemName: viewModel.snapshot.serviceState == .requiresApproval ? "exclamationmark.triangle.fill" : "arrow.triangle.2.circlepath")
                    .font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.snapshot.serviceState == .running ? "Sync needs attention" : viewModel.snapshot.serviceState.label).font(.headline)
                    Text(viewModel.snapshot.errorMessage ?? "Sync starts automatically while Mississipeer is open.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if viewModel.snapshot.serviceState == .requiresApproval {
                    Button("Open Login Items") { Task { await viewModel.openApprovalSettings() } }
                }
            }
            .mediaPanel()
        }
    }

    @ViewBuilder private var pendingSection: some View {
        if !viewModel.snapshot.pendingFolders.isEmpty || !viewModel.snapshot.pendingShareOperations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !viewModel.snapshot.pendingFolders.isEmpty {
                    HStack {
                        Text("Requests to Review").font(.headline)
                        Spacer()
                        if viewModel.snapshot.pendingFolders.count > 1 {
                            Button("Accept All…") { presentFolderImporter(for: .acceptAll(viewModel.snapshot.pendingFolders)) }
                                .help("Choose one place for all of them. Copies that are already there are used.")
                        }
                    }
                    ForEach(viewModel.snapshot.pendingFolders) { folder in
                        HStack(spacing: 12) {
                            Image(systemName: "folder.badge.questionmark").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(folder.name).font(.headline)
                                Text("Receive Only is the safe default for a shared folder.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Reject", role: .destructive) { Task { await viewModel.reject(folder) } }
                            Button("Choose Destination") {
                                presentFolderImporter(for: .acceptPendingFolder(folder))
                            }
                                .buttonStyle(.borderedProminent)
                        }
                        .mediaPanel()
                    }
                }
                if !viewModel.snapshot.pendingShareOperations.isEmpty {
                    Text("Waiting for Sync to Start").font(.headline)
                }
                ForEach(viewModel.snapshot.pendingShareOperations) { operation in
                    HStack(spacing: 12) {
                        Image(systemName: operation.state.isFailed ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                            .foregroundStyle(operation.state.isFailed ? .orange : AppTheme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(operation.displayName).font(.headline)
                            Text(operation.state.label).font(.caption).foregroundStyle(.secondary)
                            if case let .failed(message) = operation.state { Text(message).font(.caption).foregroundStyle(.red) }
                        }
                        Spacer()
                        if case .failed = operation.state {
                            Button("Retry") { Task { await viewModel.retryPendingOperation(id: operation.id) } }
                        }
                        Button("Cancel", role: .destructive) { Task { await viewModel.cancelPendingOperation(id: operation.id) } }
                    }
                    .mediaPanel()
                }
            }
        }
    }

    private func consumeAddAction() {
        guard let action = addAction else { return }
        addAction = nil
        switch action {
        case .addFolder(let URL):
            if let URL { Task { await addLibrary(at: URL) } }
            else { presentFolderImporter(for: .addFolder) }
        case .addFolders(let URLs):
            Task { await addLibraries(at: URLs) }
        case .importFolders(let URL):
            if let URL { openedExport = FolderFileRequest(url: URL) } else { isChoosingExport = true }
        case .enterKey(let text):
            shareKeyText = text
            isShowingShareKey = true
        case .showRecentChanges:
            closeBrowser()
            filter = .changes
        case let .showFolder(id, conflicts):
            folderToShow = (id, conflicts)
            showRequestedFolder()
        }
    }

    private func showRequestedFolder() {
        guard let request = folderToShow,
              let folder = viewModel.snapshot.folders.first(where: { $0.id == request.id }) else { return }
        folderToShow = nil
        closeBrowser()
        filter = .all
        groupFilter = .all
        selectedRowID = folder.id
        if request.conflicts { conflictFolder = folder } else { detailFolder = folder }
    }

    private func deviceName(shortID: String) -> String? {
        if viewModel.snapshot.localSyncthingDeviceID?.hasPrefix(shortID) == true { return "this Mac" }
        return viewModel.snapshot.devices.first { $0.syncthingDeviceID?.hasPrefix(shortID) == true }?.name
            ?? viewModel.snapshot.provisionalShareDevices.first { $0.syncthingDeviceID.hasPrefix(shortID) }?.name
    }

    private func presentFolderImporter(for request: FolderImportRequest) {
        folderImportRequest = request
        isImportingFolder = true
    }

    private func handleFolderImport(_ result: Result<[URL], Error>) {
        guard let request = folderImportRequest else { return }
        folderImportRequest = nil
        let URLs: [URL]
        switch result {
        case let .success(chosen): URLs = chosen
        case let .failure(importError):
            viewModel.errorMessage = importError.localizedDescription
            return
        }
        guard let URL = URLs.first else { return }

        switch request {
        case .addFolder:
            Task { await addLibraries(at: URLs) }
        case let .joinShare(invite):
            Task { await joinShare(invite, at: URL) }
        case let .acceptPendingFolder(folder):
            Task { await viewModel.accept(folder, at: URL, mode: .receiveOnly) }
        case let .acceptAll(folders):
            foldersToAccept = FolderAcceptRequest(folders: folders, parent: URL)
        }
    }

    private func joinShare(_ invite: ShareInvite, at URL: URL, usingExistingFiles: Bool = false) async {
        do {
            shareToShow = try await controller.joinShare(invite, at: URL, usingExistingFiles: usingExistingFiles)
            await viewModel.load()
        } catch SyncConfigurationError.destinationNotEmpty {
            joinWithExistingFiles = (invite, URL)
        } catch is BackgroundSyncServiceError {
            // joinShare has already persisted the queued operation.
            // End this transient key/destination flow instead of
            // presenting the key as if validation had failed.
            isShowingShareKey = false
            shareKeyText = ""
            await viewModel.load()
            viewModel.errorMessage = "This shared folder was queued. It will be added automatically once sync has started."
        } catch {
            viewModel.errorMessage = error.localizedDescription
            isShowingShareKey = true
        }
    }

    private func existingFilesMessage(_ invite: ShareInvite, at URL: URL) -> String {
        var text = "\(URL.lastPathComponent) already has files. Choose this only if they are a copy of \(invite.folderName), for example from Resilio Sync. Matching files are not downloaded again, and if a file differs, both versions are kept. The whole folder syncs."
        if invite.permission == .readWrite { text += " Files that are only on this Mac are sent to the other devices." }
        return text
    }

    private var syncedURLs: [URL] { viewModel.snapshot.folders.compactMap(\.localURL) }

    /// One ordinary folder is added at once. Several, or a place that holds
    /// projects, are shown first.
    private func addLibraries(at URLs: [URL], groupID: UUID? = nil) async {
        let synced = syncedURLs
        if URLs.count == 1, groupID == nil {
            let isPlain = await Task.detached(priority: .userInitiated) {
                FolderImportScan.candidate(URLs[0], synced: synced).inner.isEmpty
            }.value
            if isPlain {
                await addLibrary(at: URLs[0])
                return
            }
        }
        guard !URLs.isEmpty else { return }
        foldersToAdd = FolderImportRequestItem(urls: URLs, groupID: groupID)
    }

    @ViewBuilder private var folderSection: some View {
        if viewModel.unifiedRows.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "folder.badge.plus").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Add your first folder").font(.title2.bold())
                Text("Drop one or more folders here, or enter a key someone shared with you. Their media appears in Media.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Add a Folder") { presentFolderImporter(for: .addFolder) }.buttonStyle(.borderedProminent)
                    Button("Enter a Key or Link") { isShowingShareKey = true }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280)
        } else if sections.isEmpty {
            VStack(spacing: 10) {
                Text("No folders match this search and filter.").foregroundStyle(.secondary)
                Button("Clear Filters") { searchText = ""; filter = .all; groupFilter = .all }
            }
            .frame(maxWidth: .infinity, minHeight: 160)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Spacer().frame(width: 26)
                    HStack(spacing: 14) {
                        sortHeading("Name", .name)
                        // Under the name in a compact window, like the value.
                        if compactLayout { sortHeading("Size", .size) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    sortHeading("Status", .status).frame(width: statusWidth, alignment: .leading)
                    if !compactLayout {
                        sortHeading("Size", .size).frame(width: sizeWidth, alignment: .leading)
                        Text("Peers online").frame(width: 100, alignment: .leading)
                        Text("Sync Direction").frame(width: directionWidth, alignment: .leading)
                    }
                    Spacer().frame(width: actionsWidth)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                Divider()
                if showsHeadings {
                    ForEach(sections) { groupSection($0) }
                } else {
                    folderRows(sort.sorted(sections.flatMap(\.rows)))
                }
            }
        }
    }

    private var sections: [SyncFolderSection] {
        SyncFolderSection.sections(sort.sorted(visibleRows), groups: viewModel.snapshot.folderGroups, filter: groupFilter)
    }

    /// Until a folder is put in a group there is nothing to head.
    private var showsHeadings: Bool { isGrouped && sections.contains { $0.group != nil } }

    /// A heading with its rows. Dropping a folder anywhere on it moves the
    /// folder into that group.
    private func groupSection(_ section: SyncFolderSection) -> some View {
        // A search always shows what it found.
        let isCollapsed = searchText.isEmpty && collapsedGroups.contains(section.id)
        return VStack(spacing: 0) {
            FolderGroupHeading(section: section, isCollapsed: isCollapsed) { collapsedGroups.toggle(section.id) } onExport: {
                exportRequest = FolderExportRequest(group: section.group, snapshot: viewModel.snapshot)
            }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(dropTargetSection == section.id ? 0.14 : 0.05))
            Divider()
            if !isCollapsed { folderRows(section.rows) }
        }
        .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: Binding(
            get: { dropTargetSection == section.id },
            set: { targeted in
                if targeted { dropTargetSection = section.id }
                else if dropTargetSection == section.id { dropTargetSection = nil }
            }
        )) { providers in
            drop(providers, on: section.group?.id)
            return true
        }
    }

    /// Rows of this list move to the group; folders from Finder are added to it.
    private func drop(_ providers: [NSItemProvider], on groupID: UUID?) {
        Task { @MainActor in
            if FolderDrop.hasFiles(providers) {
                if let file = await FolderDrop.exportFile(from: providers) {
                    openedExport = FolderFileRequest(url: file)
                    return
                }
                let folders = await FolderDrop.folders(from: providers)
                if folders.isEmpty { viewModel.errorMessage = "Only folders can be synced. Drop a folder instead." }
                await addLibraries(at: folders, groupID: groupID)
                return
            }
            for provider in providers {
                let text: String? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
                }
                guard let id = text.flatMap(UUID.init(uuidString:)),
                      let folder = viewModel.snapshot.folders.first(where: { $0.id == id }) else { continue }
                await viewModel.setGroup(groupID, for: folder)
            }
        }
    }

    private func folderRows(_ rows: [UnifiedSyncFolderRow]) -> some View {
        ForEach(rows) { row in
            if row.isRemoteOnly || row.isLocalOnly {
                folderRow(row)
            } else {
                folderRow(row).draggable(row.id.uuidString)
            }
            Divider()
        }
    }

    private func group(of folder: SyncFolder) -> SyncFolderGroup? {
        viewModel.snapshot.folderGroups.first { $0.id == folder.groupID }
    }

    private var actionsWidth: CGFloat { 84 }
    private var directionWidth: CGFloat { 120 }
    private var statusWidth: CGFloat { 220 }
    private var sizeWidth: CGFloat { 120 }

    /// Pressing a heading sorts by it; pressing it again turns the order around.
    private func sortHeading(_ title: String, _ column: FolderListSort.Column) -> some View {
        Button { sort.press(column) } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: sort.isReversed ? "chevron.down" : "chevron.up")
                    .font(.caption2.weight(.semibold))
                    .opacity(sort.column == column ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(title.lowercased())")
        .accessibilityLabel("Sort by \(title.lowercased())")
        .accessibilityValue(sort.column == column ? (sort.isReversed ? "Reversed" : "Selected") : "")
    }

    private func folderRow(_ row: UnifiedSyncFolderRow) -> some View {
        let folder = row.folder
        let isSelected = selectedRowID == row.id
        let showsActions = isSelected || hoveredRowID == row.id
        return HStack(spacing: 12) {
            Image(systemName: row.isRemoteOnly ? "icloud" : "folder.fill")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.white : group(of: folder)?.color ?? Color.secondary)
                .frame(width: 26)
                .accessibilityLabel(group(of: folder).map { "Group: \($0.name)" } ?? "Folder")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(folder.name).lineLimit(1).truncationMode(.middle)
                    if folder.isPrivate { PrivateFolderBadge() }
                    if folder.isSelective { SelectiveFolderBadge() }
                }
                if compactLayout {
                    HStack(spacing: 10) {
                        peerButton(row) {
                            HStack(spacing: 4) {
                                Text("\(peerSummary(folder)) peers online")
                                PeerTransportBadge(transports: folder.peerCounts.transports)
                            }
                        }
                        if let direction = row.direction { SyncDirectionLabel(mode: direction) }
                        if let size = folder.sizeText { sizeLabel(size, folder) }
                    }
                    .lineLimit(1)
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            statusLabel(row)
                .foregroundStyle(isSelected ? Color.white : healthTint(folder))
                .lineLimit(1)
                .frame(width: statusWidth, alignment: .leading)
            if !compactLayout {
                sizeLabel(folder.sizeText ?? "—", folder)
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .frame(width: sizeWidth, alignment: .leading)
                peerButton(row) {
                    HStack(spacing: 6) {
                        Text(peerSummary(folder)).monospacedDigit()
                        PeerTransportBadge(transports: folder.peerCounts.transports)
                    }
                }
                .foregroundStyle(isSelected ? Color.white : AppTheme.accent)
                .frame(width: 100, alignment: .leading)
                Group {
                    if let direction = row.direction { SyncDirectionLabel(mode: direction) } else { Text("—") }
                }
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .frame(width: directionWidth, alignment: .leading)
            }
            HStack(spacing: 10) {
                if showsActions {
                    if isPausable(row) {
                        Button { Task { await viewModel.setPaused(!folder.isPaused, for: folder) } } label: {
                            Image(systemName: folder.isPaused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(.borderless)
                        .help(folder.agentHold != nil ? "Sync \(folder.name) now, without waiting for the agent"
                              : folder.isPaused ? "Resume \(folder.name)" : "Pause \(folder.name)")
                        .accessibilityLabel(folder.agentHold != nil ? "Sync \(folder.name) now"
                                            : folder.isPaused ? "Resume \(folder.name)" : "Pause \(folder.name)")
                    }
                    if canShare(row) {
                        Button { share(folder) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Share \(folder.name)")
                            .accessibilityLabel("Share \(folder.name)")
                    }
                    rowMenu(for: row, isSelected: isSelected)
                }
            }
            .foregroundStyle(isSelected ? Color.white : AppTheme.accent)
            .frame(width: actionsWidth, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 11)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background {
            FolderActivityFill(
                activity: folder.isPaused || row.isRemoteOnly ? .idle : folder.activity,
                tint: isSelected ? .white : AppTheme.accent
            )
        }
        .background(isSelected ? AppTheme.accent : (hoveredRowID == row.id ? AppTheme.accent.opacity(0.08) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hoveredRowID = $0 ? row.id : (hoveredRowID == row.id ? nil : hoveredRowID) }
        .onTapGesture { openBrowser(row) }
        .help(row.isRemoteOnly ? "Not on this Mac" : "Click to browse \(folder.name)")
        .contextMenu { rowMenuItems(for: row) }
        .accessibilityElement(children: .contain)
    }

    /// The peer count opens the folder's peer list where the folder is on
    /// this Mac and synced; elsewhere it stays plain text.
    @ViewBuilder
    private func peerButton(_ row: UnifiedSyncFolderRow, @ViewBuilder label: () -> some View) -> some View {
        if row.isRemoteOnly || row.isLocalOnly {
            label()
        } else {
            Button { peerListFolder = row.folder } label: { label().contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Show the devices \(row.folder.name) syncs with")
                .accessibilityLabel("\(peerSummary(row.folder)) peers online. Show peer list")
        }
    }

    private func sizeLabel(_ text: String, _ folder: SyncFolder) -> some View {
        Text(text)
            .monospacedDigit()
            .help(folder.isSelective && folder.localBytes != nil ? "How much of the folder is on this Mac" : "Size of the folder")
            .accessibilityLabel("Size: \(text)")
    }

    /// "Two versions found" opens the comparison.
    @ViewBuilder private func statusLabel(_ row: UnifiedSyncFolderRow) -> some View {
        let label = Label(statusText(row), systemImage: healthSymbol(row.folder))
        if canCompare(row.folder), !row.folder.isPaused {
            Button { conflictFolder = row.folder } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Compare the versions and choose one")
        } else {
            label.help(healthLabel(row.folder))
        }
    }

    private func canCompare(_ folder: SyncFolder) -> Bool {
        folder.conflictCount > 0 && !folder.isRemoteOnly && folder.localURL != nil
    }

    private func statusText(_ row: UnifiedSyncFolderRow) -> String {
        let folder = row.folder
        if row.isRemoteOnly { return "Not on this Mac" }
        if let hold = folder.agentHold, !hold.isPausedByOwner { return hold.label }
        if folder.isDriveDisconnected { return "Drive not connected" }
        if folder.isPaused { return "Paused" }
        if folder.conflictCount > 0 { return "Two versions found (\(folder.conflictCount))" }
        if folder.activity.isActive {
            if case .downloading = folder.activity,
               let time = TransferEstimate.text(remainingBytes: folder.needBytes, bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond) {
                return "\(folder.activity.label) · \(time)"
            }
            return folder.activity.label
        }
        if folder.health == .syncing, folder.progress < 0.999 {
            if let time = TransferEstimate.text(remainingBytes: folder.needBytes, bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond) {
                return "Syncing \(Int(folder.progress * 100))% · \(time)"
            }
            return "Syncing \(Int(folder.progress * 100))%"
        }
        if folder.isUpToDateWithoutDevices { return "Up to date · no device online" }
        if folder.health == .healthy { return "Up to date" }
        return folder.health.label
    }

    private func isPausable(_ row: UnifiedSyncFolderRow) -> Bool { !row.isRemoteOnly && !row.isLocalOnly }

    private func canShare(_ row: UnifiedSyncFolderRow) -> Bool {
        guard !row.isRemoteOnly, !row.isLocalOnly else { return false }
        return shares.first(where: { $0.folderRecordID == row.folder.id })?.isRecipient != true
    }

    private func share(_ folder: SyncFolder) {
        if let existing = shares.first(where: { $0.folderRecordID == folder.id }), !existing.isRecipient {
            shareToShow = existing
        } else {
            Task { await createShare(for: folder) }
        }
    }

    private var visibleRows: [UnifiedSyncFolderRow] {
        searchedRows.filter(filter.matches)
    }

    private var searchedRows: [UnifiedSyncFolderRow] {
        viewModel.unifiedRows.filter { searchText.isEmpty || $0.folder.name.localizedCaseInsensitiveContains(searchText) }
    }

    /// What the numbers on the tabs count: the search and the group shown apply,
    /// so a number is always what its tab lists.
    private var countableRows: [UnifiedSyncFolderRow] {
        SyncFolderSection.sections(searchedRows, groups: viewModel.snapshot.folderGroups, filter: groupFilter).flatMap(\.rows)
    }

    private func peerSummary(_ folder: SyncFolder) -> String {
        "\(folder.peerCounts.online) of \(folder.peerCounts.total)"
    }

    private func addLibrary(at URL: URL) async {
        await viewModel.addFolder(URL)
        if let folder = viewModel.snapshot.folders.first(where: { $0.localURL.map(canonical) == canonical(URL) }) {
            detailFolder = folder
        }
    }

    private func folderDetail(_ row: UnifiedSyncFolderRow) -> some View {
        let folder = row.folder
        return VStack(alignment: .leading, spacing: 18) {
            HStack { Text(folder.name).font(.title2.bold()); Spacer(); Button("Done") { detailFolder = nil } }
            LabeledContent("Status", value: folder.agentHold?.label ?? healthLabel(folder))
            if folder.project != nil { LabeledContent("Project folder", value: "Skips generated files and waits for quiet") }
            if let group = group(of: folder) { LabeledContent("Color group", value: group.name) }
            LabeledContent("Direction", value: folder.mode.label)
            if !row.isRemoteOnly {
                LabeledContent("Download", value: folder.isSelective ? "Chosen files only (selective sync)" : "Everything")
            }
            LabeledContent("Peers online") {
                if row.isRemoteOnly || row.isLocalOnly {
                    Text(peerSummary(folder))
                } else {
                    Button(peerSummary(folder)) {
                        detailFolder = nil
                        peerListFolder = folder
                    }
                    .buttonStyle(.link)
                    .help("Show the devices \(folder.name) syncs with")
                }
            }
            if !folder.peerCounts.transports.isEmpty {
                LabeledContent("Connection") {
                    Label {
                        Text(PeerTransportBadge.text(for: folder.peerCounts.transports))
                    } icon: {
                        PeerTransportBadge(transports: folder.peerCounts.transports)
                    }
                }
            }
            LabeledContent("Files", value: "\(folder.totalItems)")
            LabeledContent("Size", value: MediaFormatting.byteFormatter.string(fromByteCount: folder.totalBytes))
            if folder.isSelective, let local = folder.localBytes {
                LabeledContent("On this Mac", value: MediaFormatting.byteFormatter.string(fromByteCount: local))
            }
            if let URL = folder.localURL {
                DisclosureGroup("Folder location") { Text(URL.path).textSelection(.enabled).font(.caption) }
            }
            if folder.conflictCount > 0 {
                HStack {
                    Label("Two versions found. No files are removed until you choose.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    if canCompare(folder) {
                        Button("Compare Versions…") { detailFolder = nil; conflictFolder = folder }
                    }
                }
            }
            if !row.isRemoteOnly {
                HStack {
                    if browsingFolderID != folder.id, folder.localURL != nil {
                        Button("Browse Files") {
                            detailFolder = nil
                            openBrowser(row)
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                    Button("Reveal in Finder") { if let URL = folder.localURL { NSWorkspace.shared.activateFileViewerSelecting([URL]) } }
                    if canShare(row) {
                        Button("Share Folder…") {
                            detailFolder = nil
                            share(folder)
                        }
                    }
                    rowMenu(for: row)
                }
                Text("Pair a device in Settings and choose it under Share with Trusted Devices, or create a share key. Only folders registered with sync appear in Media.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Enter a Key or Link") { detailFolder = nil; isShowingShareKey = true }
            }
        }.padding(24).frame(minWidth: 520, minHeight: 340)
    }

    private func rowMenu(for row: UnifiedSyncFolderRow, isSelected: Bool = false) -> some View {
        Menu { rowMenuItems(for: row) } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.white : AppTheme.accent)
                .contentShape(Rectangle())
        }
        // The borderless menu style ignores the label's color and uses the
        // accent, which cannot be seen on a selected row.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions for \(row.folder.name)")
    }

    @ViewBuilder private func rowMenuItems(for row: UnifiedSyncFolderRow) -> some View {
        let folder = row.folder
        if !row.isRemoteOnly, folder.localURL != nil {
            Button("Browse Files") { openBrowser(row) }
        }
        Button("Details…") { selectedRowID = row.id; detailFolder = folder }
        Divider()
        if row.isLocalOnly {
            Button("Rescan") { Task { await viewModel.rescan(folder) } }
            if let URL = folder.localURL {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL]) }
            }
            Divider()
            Button("Remove from Library Index", role: .destructive) { Task { await viewModel.removeLocalIndex(folder) } }
        } else if row.isRemoteOnly {
            Text("Remote folders cannot be changed here")
        } else {
            Button(folder.agentHold != nil ? "Sync Now" : folder.isPaused ? "Resume" : "Pause") { Task { await viewModel.setPaused(!folder.isPaused, for: folder) } }
            Button("Rescan") { Task { await viewModel.rescan(folder) } }
            if let URL = folder.localURL {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL]) }
            }
            if canCompare(folder) {
                Button("Compare Versions…") { detailFolder = nil; conflictFolder = folder }
            }
            if folder.localURL != nil, !folder.isDriveDisconnected {
                Button("Old Versions…") { detailFolder = nil; oldVersionsFolder = folder }
            }
            FolderGroupMenu(
                folder: folder,
                groups: viewModel.snapshot.folderGroups,
                onChoose: { groupID in Task { await viewModel.setGroup(groupID, for: folder) } },
                onEdit: { detailFolder = nil; isEditingGroups = true }
            )
            if !folder.isSelective {
                Button("Project Settings…") { detailFolder = nil; projectFolder = folder }
            }
            if SyncViewModel.canTurnOnSelectiveSync(folder) {
                Button("Turn On Selective Sync…") { detailFolder = nil; folderToMakeSelective = folder }
            }
            if folder.isSelective {
                Button("Download Everything…") { folderToDownloadEverything = folder }
                if !SyncViewModel.downloadedPaths(in: folder).isEmpty {
                    Button("Remove All Downloads…") { folderToClear = folder }
                }
            }
            if !folder.isShareFolder {
                Menu("Sync Direction") {
                    // A selective folder must be able to download again (DEC-0060).
                    ForEach(SyncFolderMode.allCases.filter { !(folder.isSelective && $0 == .sendOnly) }) { mode in
                        Button(mode.label) {
                            if mode == .sendReceive && folder.mode != .sendReceive { modeChange = (folder, mode) }
                            else { Task { await viewModel.setMode(mode, for: folder) } }
                        }
                    }
                }
            }
            if !folder.isShareFolder {
                Menu("Share with Trusted Devices") {
                    if viewModel.snapshot.devices.isEmpty { Text("Pair a device in Settings first") }
                    ForEach(viewModel.snapshot.devices) { device in
                        let shared = folder.sharedWithDeviceIDs.contains(device.id)
                        Button { Task { await viewModel.share(!shared, folder: folder, device: device) } } label: {
                            Label(device.name, systemImage: shared ? "checkmark" : "circle")
                        }
                    }
                }
            }
            if let share = shares.first(where: { $0.folderRecordID == folder.id }), !share.isRecipient {
                Button("Manage Share…") { shareToShow = share }
            }
            if privateModeLock != nil {
                Button(folder.isPrivate ? "Remove from Private" : "Make Private…") {
                    if folder.isPrivate {
                        Task { await viewModel.setPrivate(false, for: folder, canAuthenticate: true) }
                    } else {
                        folderToMakePrivate = folder
                    }
                }
            }
            Divider()
            Button("Disconnect", role: .destructive) { folderToStop = folder }
        }
    }

    private func createShare(for folder: SyncFolder) async {
        guard let URL = folder.localURL else {
            viewModel.errorMessage = "This library has no local folder to share."
            return
        }
        await createShare(for: URL)
    }

    private func createShare(for URL: URL) async {
        do {
            let share = try await controller.createOrReuseShare(at: URL)
            shares = await controller.listShares()
            shareToShow = share
            await viewModel.load()
        } catch is BackgroundSyncServiceError {
            queuedFolderURL = canonical(URL)
            await viewModel.load()
            await reloadSharesAndResolveQueuedShare()
            viewModel.errorMessage = "This library was queued for sharing. Its share key will be created automatically once sync has started."
        } catch {
            viewModel.errorMessage = error.localizedDescription
        }
    }

    private func reloadShares() async {
        shares = await controller.listShares()
    }

    private func reloadSharesAndResolveQueuedShare() async {
        await reloadShares()
        guard let share = SyncViewModel.completedSourceShare(
            snapshot: viewModel.snapshot,
            shares: shares,
            queuedFolderURL: queuedFolderURL
        ) else { return }
        queuedFolderURL = nil
        shareToShow = share
    }

    private func canonical(_ URL: URL) -> URL {
        SyncPathValidator.canonical(URL)
    }

    private func downloadEverythingMessage(_ folder: SyncFolder) -> String {
        let size = ByteCountFormatter.string(fromByteCount: folder.totalBytes, countStyle: .file)
        var text = "All \(size) of \(folder.name) downloads to this Mac and stays in sync."
        if let time = TransferEstimate.text(remainingBytes: folder.totalBytes, bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond) {
            text += " At the current speed that takes \(time)."
        }
        return text + " You can turn selective sync back on later."
    }

    private func healthLabel(_ folder: SyncFolder) -> String {
        if folder.isDriveDisconnected { return "The drive or card with this folder is not connected" }
        if folder.isUpToDateWithoutDevices { return "Everything known is here. Changes made elsewhere arrive once a device is online." }
        return folder.conflictCount > 0 ? "Two versions found" : folder.health.label
    }
    private func healthSymbol(_ folder: SyncFolder) -> String {
        if folder.agentHold?.isPausedByOwner == false { return "hourglass" }
        if folder.isDriveDisconnected { return "externaldrive.badge.xmark" }
        if folder.isPaused { return "pause.circle" }
        if folder.conflictCount > 0 { return "exclamationmark.triangle.fill" }
        switch folder.health { case .healthy: return "checkmark"; case .syncing: return "arrow.triangle.2.circlepath"; case .paused: return "pause.circle.fill"; case .remoteOnly: return "icloud"; default: return "exclamationmark.triangle.fill" }
    }
    private func healthTint(_ folder: SyncFolder) -> Color {
        if folder.isPaused || folder.isDriveDisconnected || folder.isUpToDateWithoutDevices { return .secondary }
        if folder.conflictCount > 0 { return .orange }
        switch folder.health { case .healthy: return .green; case .syncing: return .blue; case .remoteOnly: return .secondary; case .paused, .waitingForDevice: return .orange; default: return .red }
    }
}

/// Which way a folder syncs, as an arrow and its name.
private struct SyncDirectionLabel: View {
    let mode: SyncFolderMode

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: mode.symbol).imageScale(.small)
            Text(mode.label)
        }
        .help(mode.explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sync direction: \(mode.label)")
    }
}

/// What the status bar's right-hand icon opens: whether sync is running, the
/// current download speed, and what is left to download.
private struct MacSyncStatusPopover: View {
    @ObservedObject var viewModel: SyncViewModel

    var body: some View {
        let snapshot = viewModel.snapshot
        let local = snapshot.folders.filter { !$0.isRemoteOnly }
        let need = local.reduce(Int64(0)) { $0 + ($1.isPaused ? 0 : $1.needBytes) }
        VStack(alignment: .leading, spacing: 10) {
            Label(snapshot.serviceState == .running ? snapshot.overallStatus.label : snapshot.serviceState.label,
                  systemImage: symbol(snapshot))
                .foregroundStyle(tint(snapshot))
                .font(.headline)
            if let message = snapshot.errorMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            LabeledContent("Download speed", value: snapshot.downloadBytesPerSecond.flatMap {
                $0 >= TransferEstimate.minimumRate ? TransferEstimate.rateText($0) : nil
            } ?? "Idle")
            LabeledContent("Left to download", value: need > 0 ? ByteCountFormatter.string(fromByteCount: need, countStyle: .file) : "Nothing")
            if let time = TransferEstimate.text(remainingBytes: need, bytesPerSecond: snapshot.estimateBytesPerSecond) {
                LabeledContent("Time left", value: time)
            }
            LabeledContent("Folders", value: "\(local.count) on this Mac, \(local.filter(\.isPaused).count) paused")
            if let version = snapshot.syncthingVersion {
                LabeledContent("Sync engine", value: version)
            }
            Divider()
            Button("Check All Folders for Changes") {
                Task { for folder in local where !folder.isPaused { await viewModel.rescan(folder) } }
            }
            .disabled(snapshot.serviceState != .running || local.isEmpty)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func symbol(_ snapshot: SyncSnapshot) -> String {
        guard snapshot.serviceState == .running else { return "exclamationmark.triangle" }
        switch snapshot.overallStatus {
        case .ready: return "checkmark.circle"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .waitingForDevice: return "desktopcomputer"
        case .offline: return "wifi.slash"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private func tint(_ snapshot: SyncSnapshot) -> Color {
        guard snapshot.serviceState == .running else { return .orange }
        switch snapshot.overallStatus {
        case .ready: return .green
        case .syncing: return .blue
        case .failed, .waitingForDevice, .offline: return .orange
        }
    }
}

#endif
