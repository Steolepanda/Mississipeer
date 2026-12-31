#if os(iOS)
import PeerSyncKit
import SwiftUI

/// iPhone and iPad Folders home, laid out like a file list: one row per synced
/// folder with its peers and progress, an info button for its actions, and the
/// device status and add actions in the top bar. From here you turn sync on,
/// share a folder from this device, join one from a share key or its QR code,
/// browse a folder's files, and pause, rescan or disconnect folders. Sync runs
/// only while the app is open (DEC-0014); folders always live under the managed
/// root (DEC-0025, DEC-0029). Pairing is not offered.
struct IOSSyncFoldersView: View {
    @StateObject private var viewModel: SyncViewModel
    private let controller: any SyncthingControlling
    @Binding private var addAction: SyncAddAction?
    @State private var keyEntryText: String?
    @State private var scansOnKeyEntry = false
    @State private var folderToDisconnect: SyncFolder?
    @State private var notice: String?
    @State private var noticeTitle = "Folder added"
    @State private var isCreatingShare = false
    @State private var shares: [ManagedShareRecord] = []
    @State private var shareToShow: ManagedShareRecord?
    @State private var openedFolder: SyncFolder?
    @State private var folderInfoID: UUID?
    @State private var isShowingDeviceStatus = false
    /// Pops nested folder views back to a chosen level of the path.
    @StateObject private var browserNavigator = FolderBrowserNavigator()
    /// Per-file download progress, observed only by the views that draw it (DEC-0044).
    @StateObject private var transfers = TransferProgressModel()
    @State private var isShowingDownloads = false
    @Environment(\.privateModeLock) private var privateModeLock
    @State private var folderToMakePrivate: SyncFolder?
    @State private var folderToClear: SyncFolder?
    @State private var groupFilter: SyncFolderGroupFilter = .all
    @State private var isEditingGroups = false
    @State private var exportRequest: FolderExportRequest?
    @State private var openedExport: FolderFileRequest?
    @State private var isChoosingExport = false
    @AppStorage(CollapsedFolderGroups.groupingKey) private var isGrouped = true
    @AppStorage(CollapsedFolderGroups.storageKey) private var collapsedGroups = CollapsedFolderGroups()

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
        dialogs(sheets(listContent))
            .modifier(FolderFileSheets(
                viewModel: viewModel, controller: controller,
                export: $exportRequest, opened: $openedExport, isChoosingFile: $isChoosingExport
            ))
    }

    private var listContent: some View {
        List {
            if let banner = syncBanner {
                banner
            }
            if let summary = DownloadsSummary(snapshot: viewModel.snapshot) {
                DownloadsSummaryRow(summary: summary, model: transfers) { isShowingDownloads = true }
            }
            if showsHeadings {
                ForEach(sections) { section in
                    Section {
                        if !collapsedGroups.contains(section.id) {
                            ForEach(section.rows) { folderRow($0.folder) }
                        }
                    } header: {
                        FolderGroupHeading(section: section, isCollapsed: collapsedGroups.contains(section.id)) {
                            withAnimation { collapsedGroups.toggle(section.id) }
                        } onExport: {
                            exportRequest = FolderExportRequest(group: section.group, snapshot: viewModel.snapshot)
                        }
                        .padding(.vertical, 4)
                    }
                }
            } else {
                // `syncedRows` is already in name order.
                let shown = Set(sections.flatMap(\.rows).map(\.id))
                ForEach(syncedRows.filter { shown.contains($0.id) }) { folderRow($0.folder) }
            }
            if !viewModel.snapshot.pendingShareOperations.isEmpty {
                Section {
                    ForEach(viewModel.snapshot.pendingShareOperations) { operation in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(operation.folderName)
                            Text(operation.state.label)
                                .font(.caption)
                                .foregroundStyle(operation.state.isFailed ? .red : .secondary)
                        }
                    }
                } header: {
                    Text("Waiting for sync to start")
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if syncedRows.isEmpty, viewModel.snapshot.pendingShareOperations.isEmpty, syncBanner == nil {
                ContentUnavailableView {
                    Label("No Folders Yet", systemImage: "folder")
                } description: {
                    Text("Share a folder from this device, or enter a key from any device running Mississipeer. Folders are stored in Mississipeer's folder in the Files app.")
                } actions: {
                    addMenu { Text("Add a Folder") }
                        .buttonStyle(.borderedProminent)
                }
            } else if !syncedRows.isEmpty, sections.isEmpty {
                ContentUnavailableView {
                    Label("No Folders in \(groupFilter.title(in: viewModel.snapshot.folderGroups))", systemImage: "folder")
                } actions: {
                    Button("Show All Groups") { groupFilter = .all }
                }
            }
        }
        .navigationTitle("Folders")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openedFolder) { folder in
            if let root = folder.localURL {
                IOSFolderBrowserView(
                    folderID: folder.id,
                    title: folder.name,
                    root: root,
                    directory: root,
                    relativeDirectory: "",
                    depth: 1,
                    viewModel: viewModel,
                    controller: controller,
                    navigator: browserNavigator,
                    transfers: transfers
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    isShowingDeviceStatus = true
                } label: {
                    Label("This Device", systemImage: deviceStatusSymbol)
                }
                .accessibilityValue(deviceStatusLabel)
            }
            ToolbarItem(placement: .topBarLeading) {
                PeerTransportBadge(transports: viewModel.snapshot.connectionTransports)
                    .foregroundStyle(.secondary)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    FolderGroupFilterItems(
                        groups: viewModel.snapshot.folderGroups,
                        filter: $groupFilter,
                        isGrouped: $isGrouped,
                        onExport: { exportRequest = FolderExportRequest(filter: groupFilter, snapshot: viewModel.snapshot) },
                        onEdit: { isEditingGroups = true }
                    )
                } label: {
                    Label("Color Groups", systemImage: isFilteringGroups
                          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityValue(groupFilter.title(in: viewModel.snapshot.folderGroups))
            }
            ToolbarItem(placement: .topBarTrailing) {
                addMenu { Label("Add", systemImage: "plus") }
            }
        }
        .task {
            await viewModel.load()
            shares = await controller.listShares()
            consumeAddAction()
        }
        .onChange(of: addAction) { _, _ in consumeAddAction() }
        // Shares change only with the folders, so they are not re-read on each
        // snapshot: during a download that was several reads of the
        // configuration file a second, each redrawing the whole list.
        .onChange(of: viewModel.snapshot.folders.map(\.id)) { _, _ in
            Task {
                let latest = await controller.listShares()
                if latest != shares { shares = latest }
            }
        }
        .onChange(of: viewModel.snapshot.pendingShareOperations.count) { _, _ in
            Task {
                let latest = await controller.listShares()
                if latest != shares { shares = latest }
            }
        }
        .task(id: DownloadsSummary.folders(in: viewModel.snapshot).isEmpty) {
            guard !DownloadsSummary.folders(in: viewModel.snapshot).isEmpty else {
                transfers.clear()
                return
            }
            await transfers.run(controller: controller) {
                let snapshot = viewModel.snapshot
                return (Set(snapshot.folders.map(\.id)), DownloadsSummary(snapshot: snapshot)?.remainingBytes ?? 0)
            }
        }
        .sheet(isPresented: $isShowingDownloads) {
            DownloadsListView(viewModel: viewModel, model: transfers)
        }
        .onChange(of: browserNavigator.target) { _, target in
            // Jumping to "Folders" from a folder's path closes the browser.
            if target == 0 {
                openedFolder = nil
                browserNavigator.target = nil
            }
        }
    }

    private func sheets<Content: View>(_ content: Content) -> some View {
        content
        .sheet(isPresented: $isShowingDeviceStatus) {
            IOSDeviceStatusView(viewModel: viewModel)
        }
        .sheet(item: Binding(
            get: { folderInfoID.flatMap { id in viewModel.snapshot.folders.first { $0.id == id } } },
            set: { folderInfoID = $0?.id }
        )) { folder in
            IOSFolderInfoView(
                folder: folder,
                viewModel: viewModel,
                share: share(for: folder),
                downloadRate: viewModel.snapshot.estimateBytesPerSecond,
                onDownloadEverything: { Task { await viewModel.downloadEverything(folder) } },
                onTurnOnSelective: { Task { await viewModel.turnOnSelectiveSync(folder) } },
                onRemoveAllDownloads: {
                    folderInfoID = nil
                    folderToClear = folder
                },
                onTogglePause: { Task { await viewModel.setPaused(!folder.isPaused, for: folder) } },
                groups: viewModel.snapshot.folderGroups,
                onChooseGroup: { groupID in Task { await viewModel.setGroup(groupID, for: folder) } },
                canMakePrivate: privateModeLock != nil,
                onTogglePrivate: {
                    folderInfoID = nil
                    togglePrivate(folder)
                },
                onRescan: { Task { await viewModel.rescan(folder) } },
                onShare: { share in
                    folderInfoID = nil
                    shareToShow = share
                },
                onDisconnect: {
                    folderInfoID = nil
                    folderToDisconnect = folder
                }
            )
        }
        .sheet(isPresented: $isCreatingShare) {
            IOSCreateShareView { name, source in
                isCreatingShare = false
                Task { await createShare(named: name, copying: source) }
            }
        }
        .sheet(isPresented: $isEditingGroups) {
            FolderGroupsEditor(groups: viewModel.snapshot.folderGroups) { groups in
                Task { await viewModel.setGroups(groups) }
            }
        }
        .sheet(item: $shareToShow) { share in
            IOSShareFolderView(share: share, controller: controller)
        }
        .sheet(isPresented: Binding(
            get: { keyEntryText != nil }, set: { if !$0 { keyEntryText = nil } }
        )) {
            IOSShareKeyEntryView(controller: controller, initialText: keyEntryText ?? "", startsScanning: scansOnKeyEntry) { invite in
                keyEntryText = nil
                Task { await join(invite) }
            }
        }
    }

    private func dialogs<Content: View>(_ content: Content) -> some View {
        content
        .confirmationDialog("Disconnect this folder from this device?", isPresented: Binding(
            get: { folderToDisconnect != nil }, set: { if !$0 { folderToDisconnect = nil } }
        ), titleVisibility: .visible) {
            Button("Disconnect Folder", role: .destructive) {
                guard let folder = folderToDisconnect else { return }
                folderToDisconnect = nil
                Task { await viewModel.stop(folder) }
            }
            Button("Cancel", role: .cancel) { folderToDisconnect = nil }
        } message: {
            Text(folderToDisconnect?.isPrivate == true
                 ? "The folder stops syncing and is no longer private: its files move back to Mississipeer's folder in the Files app. Nothing is deleted on your other devices. A folder you shared from here stops being available to the devices that joined it."
                 : "The folder stops syncing. Files already on this device stay in the Files app, and nothing is deleted on your other devices. A folder you shared from here stops being available to the devices that joined it.")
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
            Text("It keeps syncing, but it is hidden from Folders and Media until you tap the lock and use Face ID, Touch ID or your passcode. Its files leave Mississipeer's folder in the Files app, so the Files app and other apps can't browse them. Private hides the folder; it does not encrypt it.")
        }
        .alert("Sync needs attention", isPresented: Binding(
            get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "Unknown error")
        }
        .alert(noticeTitle, isPresented: Binding(
            get: { notice != nil }, set: { if !$0 { notice = nil } }
        )) {
            Button("OK") { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private var syncedRows: [UnifiedSyncFolderRow] {
        viewModel.unifiedRows.filter { !$0.isLocalOnly && !$0.isRemoteOnly }
    }

    private var sections: [SyncFolderSection] {
        SyncFolderSection.sections(syncedRows, groups: viewModel.snapshot.folderGroups, filter: groupFilter)
    }

    /// Until a folder is put in a group there is nothing to head.
    private var showsHeadings: Bool { isGrouped && sections.contains { $0.group != nil } }

    private var isFilteringGroups: Bool { groupFilter.resolved(in: viewModel.snapshot.folderGroups) != .all }

    private func group(of folder: SyncFolder) -> SyncFolderGroup? {
        viewModel.snapshot.folderGroups.first { $0.id == folder.groupID }
    }

    private func groupMenu(for folder: SyncFolder) -> FolderGroupMenu {
        FolderGroupMenu(
            folder: folder,
            groups: viewModel.snapshot.folderGroups,
            onChoose: { groupID in Task { await viewModel.setGroup(groupID, for: folder) } },
            onEdit: { isEditingGroups = true }
        )
    }

    /// The top-bar + menu: every way to add a folder on iPhone and iPad.
    private func addMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            Button {
                isCreatingShare = true
            } label: {
                SwiftUI.Label("Share a Folder", systemImage: "folder.badge.plus")
            }
            Button {
                scansOnKeyEntry = true
                keyEntryText = ""
            } label: {
                SwiftUI.Label("Scan a QR Code", systemImage: "qrcode.viewfinder")
            }
            Button {
                scansOnKeyEntry = false
                keyEntryText = ""
            } label: {
                SwiftUI.Label("Enter a Key or Link", systemImage: "key.fill")
            }
            Button {
                isChoosingExport = true
            } label: {
                SwiftUI.Label("Import an Export File", systemImage: "square.and.arrow.down")
            }
        } label: {
            label()
        }
        .disabled(viewModel.isWorking)
    }

    /// Shown above the folders only when sync is not running, since nothing in
    /// the list can move until it is.
    private var syncBanner: AnyView? {
        let snapshot = viewModel.snapshot
        if !snapshot.backgroundSyncEnabled {
            return AnyView(
                HStack {
                    SwiftUI.Label("Sync is off", systemImage: "pause.circle")
                    Spacer()
                    Button("Turn On") { Task { await viewModel.setSyncEnabled(true) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.isWorking)
                }
            )
        }
        if snapshot.serviceState != .running {
            return AnyView(
                VStack(alignment: .leading, spacing: 2) {
                    SwiftUI.Label(snapshot.serviceState.label, systemImage: "arrow.triangle.2.circlepath")
                    if let message = snapshot.errorMessage {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            )
        }
        return nil
    }

    private var deviceStatusSymbol: String {
        let snapshot = viewModel.snapshot
        if !snapshot.backgroundSyncEnabled { return "pause.circle" }
        if snapshot.serviceState != .running { return "arrow.triangle.2.circlepath" }
        return IOSDeviceStatusView.symbol(for: snapshot.overallStatus)
    }

    private var deviceStatusLabel: String {
        let snapshot = viewModel.snapshot
        if !snapshot.backgroundSyncEnabled { return "Sync is off" }
        if snapshot.serviceState != .running { return snapshot.serviceState.label }
        return snapshot.overallStatus.label
    }

    private func folderRow(_ folder: SyncFolder) -> some View {
        HStack(spacing: 14) {
            FolderRowIcon(isReadOnly: folder.mode == .receiveOnly, isPaused: folder.isPaused, tint: group(of: folder)?.color ?? .secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(folder.name)
                        .font(.title3)
                        .lineLimit(1)
                    if folder.isPrivate { PrivateFolderBadge() }
                    if folder.isSelective { SelectiveFolderBadge() }
                }
                folderSubtitle(folder)
                if let wait = folder.sourceWait {
                    Text(wait.message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button {
                folderInfoID = folder.id
            } label: {
                Image(systemName: "info.circle")
                    .font(.title2.weight(.light))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Folder Info")
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .listRowBackground(FolderActivityFill(activity: folder.isPaused ? .idle : folder.activity))
        .onTapGesture {
            guard folder.localURL != nil else { return }
            openedFolder = folder
        }
        .accessibilityAddTraits(.isButton)
        .swipeActions(edge: .trailing) {
            Button("Disconnect", role: .destructive) { folderToDisconnect = folder }
            Button(folder.isPaused ? "Resume" : "Pause") {
                Task { await viewModel.setPaused(!folder.isPaused, for: folder) }
            }
            .tint(.orange)
        }
        .contextMenu {
            Button(folder.isPaused ? "Resume" : "Pause") {
                Task { await viewModel.setPaused(!folder.isPaused, for: folder) }
            }
            Button("Check for Changes") { Task { await viewModel.rescan(folder) } }
            if let share = share(for: folder) {
                Button(share.isRecipient ? "Share Details" : "Share…") { shareToShow = share }
            }
            groupMenu(for: folder)
            if !SyncViewModel.downloadedPaths(in: folder).isEmpty {
                Button("Remove All Downloads…") { folderToClear = folder }
            }
            if privateModeLock != nil {
                Button(folder.isPrivate ? "Remove from Private" : "Make Private…") { togglePrivate(folder) }
            }
            Button("Disconnect…", role: .destructive) { folderToDisconnect = folder }
        }
    }

    /// Making a folder private asks first, because it then disappears until
    /// private mode is unlocked. Removing it from private needs no question:
    /// it is visible only while unlocked.
    private func togglePrivate(_ folder: SyncFolder) {
        if folder.isPrivate {
            Task { await viewModel.setPrivate(false, for: folder, canAuthenticate: true) }
        } else {
            folderToMakePrivate = folder
        }
    }

    /// "✓ Peers: 2 (↓42%)", "No peers", or the folder's state when it is not
    /// simply up to date.
    private func folderSubtitle(_ folder: SyncFolder) -> some View {
        HStack(spacing: 4) {
            switch folder.health {
            case .healthy, .syncing:
                if folder.peerCounts.total > 0, folder.health == .healthy, !folder.isUpToDateWithoutDevices {
                    Image(systemName: "checkmark").font(.caption2.weight(.semibold))
                }
                Text(FolderRowText.peers(folder.peerCounts))
                PeerTransportBadge(transports: folder.peerCounts.transports)
                if folder.isUpToDateWithoutDevices { Text("· no device online").lineLimit(1) }
                if !folder.isPaused, folder.activity.isActive {
                    Text("· \(folder.activity.label)")
                        .monospacedDigit()
                        .lineLimit(1)
                } else if !folder.isPaused, folder.progress < 0.999 {
                    Text("(\(FolderRowText.progressArrow(folder.mode))\(Int((folder.progress * 100).rounded(.down)))%)")
                        .monospacedDigit()
                }
                if !folder.isPaused, let time = TransferEstimate.text(
                    remainingBytes: folder.needBytes,
                    bytesPerSecond: viewModel.snapshot.estimateBytesPerSecond
                ) {
                    Text("· \(time)").lineLimit(1)
                }
            case .paused:
                Image(systemName: "pause.fill").font(.caption2)
                Text("Paused")
            default:
                Text(folder.health.label).lineLimit(1)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func share(for folder: SyncFolder) -> ManagedShareRecord? {
        shares.first { $0.folderRecordID == folder.id }
    }

    private func consumeAddAction() {
        guard let action = addAction else { return }
        addAction = nil
        if case let .enterKey(text) = action { keyEntryText = text }
    }

    private func join(_ invite: ShareInvite) async {
        switch await viewModel.joinIntoManagedFolder(invite) {
        case .joined:
            noticeTitle = "Folder added"
            notice = "Open \(invite.folderName) to see its files, and tap the ones you want on this device. Files transfer while Mississipeer is open here and on \(invite.sourceName). Open it on \(invite.sourceName) to finish joining."
        case .queued:
            noticeTitle = "Folder added"
            notice = "\(invite.folderName) will be added as soon as sync has started."
        case .failed:
            break
        }
    }

    private func createShare(named name: String, copying source: URL?) async {
        switch await viewModel.createManagedShare(named: name, copying: source) {
        case let .created(share):
            shares = await controller.listShares()
            shareToShow = share
        case .queued:
            noticeTitle = "Folder created"
            notice = "\(name) will be shared as soon as sync has started."
        case .failed:
            break
        }
    }
}

/// An outlined folder; a read-only folder carries a crossed-out pencil.
struct FolderRowIcon: View {
    var isReadOnly = false
    var isPaused = false
    var tint = Color.secondary

    var body: some View {
        Image(systemName: "folder")
            .font(.system(size: 34, weight: .light))
            .foregroundStyle(tint)
            .frame(width: 46, height: 40)
            .overlay(alignment: .bottomLeading) {
                if isPaused {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.orange)
                        .background(Circle().fill(Color(uiColor: .systemBackground)))
                        .offset(x: 2, y: -2)
                } else if isReadOnly {
                    Image(systemName: "pencil.slash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.red)
                        .offset(x: 5, y: -5)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The device's sync status, opened from the top-left of Folders.
private struct IOSDeviceStatusView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: SyncViewModel

    var body: some View {
        NavigationStack {
            List {
                let snapshot = viewModel.snapshot
                Section {
                    if !snapshot.backgroundSyncEnabled {
                        Label("Sync is off", systemImage: "pause.circle")
                        Button("Turn On Sync") { Task { await viewModel.setSyncEnabled(true) } }
                            .disabled(viewModel.isWorking)
                    } else if snapshot.serviceState == .running {
                        Label(snapshot.overallStatus.label, systemImage: Self.symbol(for: snapshot.overallStatus))
                        if case let .failed(message) = snapshot.overallStatus {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Label(snapshot.serviceState.label, systemImage: "arrow.triangle.2.circlepath")
                        if let message = snapshot.errorMessage {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Syncs while Mississipeer is open. When you leave the app, sync stops until you come back.")
                }
            }
            .navigationTitle("This Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    static func symbol(for status: SyncStatus) -> String {
        switch status {
        case .ready: "checkmark.circle"
        case .syncing: "arrow.triangle.2.circlepath"
        case .waitingForDevice: "desktopcomputer"
        case .offline: "wifi.slash"
        case .failed: "exclamationmark.triangle"
        }
    }
}

/// A folder's details and actions, opened from its row's info button.
private struct IOSFolderInfoView: View {
    @Environment(\.dismiss) private var dismiss
    let folder: SyncFolder
    let viewModel: SyncViewModel
    let share: ManagedShareRecord?
    let downloadRate: Double?
    let onDownloadEverything: () -> Void
    let onTurnOnSelective: () -> Void
    let onRemoveAllDownloads: () -> Void
    let onTogglePause: () -> Void
    let groups: [SyncFolderGroup]
    let onChooseGroup: (UUID?) -> Void
    let canMakePrivate: Bool
    let onTogglePrivate: () -> Void
    let onRescan: () -> Void
    let onShare: (ManagedShareRecord) -> Void
    let onDisconnect: () -> Void
    @State private var isConfirmingDownloadEverything = false
    @State private var isConfirmingSelective = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Status", value: folder.health.label)
                    if let time = TransferEstimate.text(remainingBytes: folder.needBytes, bytesPerSecond: downloadRate) {
                        LabeledContent("Time Left", value: time)
                    }
                    if !folder.isPaused, folder.progress < 0.999 {
                        ProgressView(value: folder.progress)
                    }
                    if let wait = folder.sourceWait {
                        Text(wait.message).font(.caption).foregroundStyle(.orange)
                    }
                    LabeledContent("Access", value: folder.mode == .receiveOnly ? "Read Only" : "Read & Write")
                    if folder.peerCounts.total == 0 || folder.isRemoteOnly {
                        LabeledContent("Peers", value: folder.peerCounts.total == 0
                            ? "None"
                            : "\(folder.peerCounts.online) of \(folder.peerCounts.total) online")
                    } else {
                        NavigationLink {
                            FolderPeerListView(viewModel: viewModel, folderID: folder.id)
                        } label: {
                            LabeledContent("Peers", value: "\(folder.peerCounts.online) of \(folder.peerCounts.total) online")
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
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: folder.totalBytes, countStyle: .file))
                    LabeledContent("Files", value: folder.totalItems.formatted())
                    if let share, !share.isRecipient {
                        let devices = share.enrollments.filter { $0.state == .active }.count
                        LabeledContent("Shared from here", value: devices == 1 ? "1 device" : "\(devices) devices")
                    }
                }
                if folder.isSelective || SyncViewModel.canTurnOnSelectiveSync(folder) {
                    Section {
                        Toggle("Selective Sync", isOn: Binding(
                            get: { folder.isSelective },
                            set: { if $0 { isConfirmingSelective = true } else { isConfirmingDownloadEverything = true } }
                        ))
                        if !SyncViewModel.downloadedPaths(in: folder).isEmpty {
                            Button(role: .destructive) {
                                onRemoveAllDownloads()
                            } label: {
                                Label("Remove All Downloads…", systemImage: "icloud.and.arrow.up")
                            }
                        }
                    } footer: {
                        Text(!folder.isSelective
                             ? "Everything in this folder downloads. Turn on to remove files from this device and keep them online only."
                             : folder.selectedPaths.contains(SelectiveIgnorePatterns.wholeFolder)
                             ? "Swipe left on an item to remove its download and free the space. New files keep downloading. Turn off to download everything."
                             : "Only files you choose download. Open the folder and tap a file to download it. Remove All Downloads frees the space and keeps everything online only. Turn off to download everything.")
                    }
                }
                Section {
                    if let share {
                        Button {
                            onShare(share)
                        } label: {
                            Label(share.isRecipient ? "Share Details" : "Share…", systemImage: share.isRecipient ? "info.circle" : "square.and.arrow.up")
                        }
                    }
                    Button {
                        onTogglePause()
                    } label: {
                        Label(folder.isPaused ? "Resume" : "Pause", systemImage: folder.isPaused ? "play.circle" : "pause.circle")
                    }
                    Button {
                        onRescan()
                    } label: {
                        Label("Check for Changes", systemImage: "arrow.clockwise")
                    }
                    Picker(selection: Binding(
                        get: { groups.contains { $0.id == folder.groupID } ? folder.groupID : nil },
                        set: onChooseGroup
                    )) {
                        Text("No Group").tag(UUID?.none)
                        ForEach(groups) { group in
                            Label { Text(group.name) } icon: { group.menuSwatch }.tag(Optional(group.id))
                        }
                    } label: {
                        Label("Color Group", systemImage: "paintpalette")
                    }
                }
                if canMakePrivate {
                    Section {
                        Button {
                            onTogglePrivate()
                        } label: {
                            Label(folder.isPrivate ? "Remove from Private" : "Make Private…",
                                  systemImage: folder.isPrivate ? "lock.open" : "lock")
                        }
                    } footer: {
                        Text(folder.isPrivate
                             ? "Hidden from Folders, Media and the Files app while Private is locked."
                             : "Hide this folder from Folders, Media and the Files app until you unlock Private.")
                    }
                }
                Section {
                    Button(role: .destructive) {
                        onDisconnect()
                    } label: {
                        Label("Disconnect…", systemImage: "xmark.circle")
                    }
                }
            }
            .navigationTitle(folder.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Turn on selective sync for this folder?", isPresented: $isConfirmingSelective, titleVisibility: .visible) {
                Button("Turn On Selective Sync") { onTurnOnSelective() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(SyncViewModel.turnOnSelectiveMessage(folder))
            }
            .confirmationDialog("Download everything in this folder?", isPresented: $isConfirmingDownloadEverything, titleVisibility: .visible) {
                Button("Download Everything") { onDownloadEverything() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(downloadEverythingMessage)
            }
        }
    }

    private var downloadEverythingMessage: String {
        let size = ByteCountFormatter.string(fromByteCount: folder.totalBytes, countStyle: .file)
        var text = "All \(size) downloads to this device and stays in sync."
        if let time = TransferEstimate.text(remainingBytes: folder.totalBytes, bytesPerSecond: downloadRate) {
            text += " At the current speed that takes \(time)."
        }
        return text + " You can turn selective sync back on later."
    }
}

private struct IOSShareKeyEntryView: View {
    @Environment(\.dismiss) private var dismiss
    private let controller: any SyncthingControlling
    private let onJoin: (ShareInvite) -> Void
    @State private var text: String
    @State private var invite: ShareInvite?
    @State private var errorMessage: String?
    @State private var isShowingScanner: Bool
    /// The scanned text being checked, so the change it causes keeps the result.
    @State private var checkedText: String?

    init(controller: any SyncthingControlling, initialText: String, startsScanning: Bool, onJoin: @escaping (ShareInvite) -> Void) {
        self.controller = controller
        self.onJoin = onJoin
        _text = State(initialValue: initialText)
        _isShowingScanner = State(initialValue: startsScanning)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("mississipeer://share/…", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { text = first }
                    }
                    Button {
                        isShowingScanner = true
                    } label: {
                        Label("Scan a QR Code", systemImage: "qrcode.viewfinder")
                    }
                } footer: {
                    Text("Mississipeer checks the key's signature before adding anything.")
                }
                if let invite {
                    Section("Shared folder") {
                        LabeledContent("Folder", value: invite.folderName)
                        LabeledContent("From", value: invite.sourceName)
                        LabeledContent("Access", value: invite.permission.label)
                        Text(invite.permission == .readOnly
                             ? "Changes from the source arrive here. Edits on this device are not sent back."
                             : "Changes travel both ways, including deletions.")
                            .font(.caption)
                            .foregroundStyle(invite.permission == .readOnly ? Color.secondary : Color.orange)
                        Text("Selective sync is on: you see every file, and only the ones you choose download. You can download everything later.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Enter a Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let invite {
                        Button("Join") { onJoin(invite) }
                    } else {
                        Button("Check Key", action: validate)
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onChange(of: text) { _, value in
                guard value != checkedText else { return }
                invite = nil
                errorMessage = nil
            }
            .sheet(isPresented: $isShowingScanner) {
                ShareKeyScannerSheet(onCode: { code in
                    isShowingScanner = false
                    checkedText = code
                    text = code
                    validate()
                }, onFailure: { message in
                    isShowingScanner = false
                    errorMessage = message
                }, onCancel: { isShowingScanner = false })
            }
            .onAppear {
                if !text.isEmpty { validate() }
            }
        }
    }

    private func validate() {
        do {
            invite = try controller.validateShareInvite(text.trimmingCharacters(in: .whitespacesAndNewlines))
            errorMessage = nil
        } catch {
            invite = nil
            errorMessage = error.localizedDescription
        }
    }
}
#endif
