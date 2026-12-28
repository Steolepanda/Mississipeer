import SwiftUI

#if os(macOS)
import AppKit
import QuickLookUI
import UniformTypeIdentifiers
#endif

/// The root shell owns entry points that can arrive from outside the app
/// (Finder drops and mississipeer://share links). Folders consumes the same
/// action binding as the + panel, so every path lands in Folders before
/// presenting its flow.
enum SyncAddAction: Identifiable, Equatable {
    case addFolder(URL?)
    /// Folders dropped on the window (DEC-0048).
    case addFolders([URL])
    case enterKey(String)
    /// An export file, or nil to choose one (DEC-0051).
    case importFolders(URL?)
    #if os(macOS)
    /// Not adding, but arriving the same way: from a notification or the menu bar.
    case showRecentChanges
    case showFolder(UUID, conflicts: Bool)
    #endif

    var id: String {
        switch self {
        case .addFolder(let URL): "add-folder:\(URL?.absoluteString ?? "picker")"
        case .addFolders(let URLs): "add-folders:\(URLs.map(\.absoluteString).joined(separator: ","))"
        case .enterKey(let text): "enter-key:\(text)"
        case .importFolders(let URL): "import:\(URL?.absoluteString ?? "picker")"
        #if os(macOS)
        case .showRecentChanges: "recent-changes"
        case let .showFolder(id, conflicts): "show:\(id):\(conflicts)"
        #endif
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var container: AppContainer
    @State private var selectedSection: AppSection = .folders
    @State private var selectedMediaTab: MediaTab = .library
    @State private var syncAddAction: SyncAddAction?
    @State private var pairingRequested = false
    @AppStorage("phase2SyncOnboardingCompleted") private var syncOnboardingCompleted = false
    #if os(macOS)
    @State private var isShowingAddPanel = false
    @State private var isFolderDropTargeted = false
    @State private var dropError: String?
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        shell
            // Also while the introduction shows: a new Mac may be set up by
            // opening an export file.
            .onOpenURL(perform: open)
            #if os(macOS)
            .focusedSceneValue(\.mainWindowCommand, perform)
            .onAppear {
                guard let command = container.commandForNextWindow else { return }
                container.commandForNextWindow = nil
                perform(command)
            }
            #endif
    }

    #if os(macOS)
    /// Does nothing during the introduction, which has no sections, or while a
    /// sheet is open, because leaving the section would discard what is in it.
    private func perform(_ command: MainWindowCommand) {
        guard syncOnboardingCompleted, NSApp.keyWindow?.sheetParent == nil else { return }
        switch command {
        case let .show(section): selectedSection = section
        case .addFolder: addFolder()
        case .enterKey: add(.enterKey(""))
        case .importFile: add(.importFolders(nil))
        case .pairDevice:
            selectedSection = .settings
            pairingRequested = true
        }
    }

    private func add(_ action: SyncAddAction) {
        selectedSection = .folders
        syncAddAction = action
    }

    private func show(_ link: MainWindowLink) {
        guard syncOnboardingCompleted, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        switch link {
        case .settings: selectedSection = .settings
        case .folders: selectedSection = .folders
        case .recentChanges: add(.showRecentChanges)
        case let .folder(id, conflicts): add(.showFolder(id, conflicts: conflicts))
        }
    }
    #endif

    private func open(_ URL: URL) {
        #if os(macOS)
        if let link = MainWindowLink(URL) { return show(link) }
        #endif
        if URL.isFileURL {
            guard URL.pathExtension.lowercased() == FolderExportFile.fileExtension else { return }
            syncAddAction = .importFolders(URL)
        } else {
            guard URL.scheme?.lowercased() == "mississipeer", URL.host?.lowercased() == "share" else { return }
            syncAddAction = .enterKey(URL.absoluteString)
        }
        selectedSection = .folders
        syncOnboardingCompleted = true
    }

    @ViewBuilder private var shell: some View {
        #if os(macOS)
        if syncOnboardingCompleted {
            navigation
        } else {
            OnboardingView { action in
                syncOnboardingCompleted = true
                selectedSection = .folders
                switch action {
                case .addFolder: syncAddAction = .addFolder(nil)
                case .joinLibrary: syncAddAction = .enterKey("")
                case .skip: break
                }
            }
        }
        #else
        navigation
        #endif
    }

    private var navigation: some View {
        Group {
        #if os(macOS)
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 10) {
                addButton
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                List(AppSection.visibleCases, selection: $selectedSection) { section in
                    Label(section.rawValue, systemImage: section.symbolName)
                        .tag(section)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 168, ideal: 190, max: 220)
        } detail: {
            destination(for: selectedSection)
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isFolderDropTargeted) { providers in
            handleFolderDrop(providers)
        }
        .overlay {
            if isFolderDropTargeted {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 4, dash: [10]))
                    .padding(12)
                    .overlay {
                        Label("Drop folders to sync them", systemImage: "folder.badge.plus")
                            .font(.title2.bold())
                            .padding(18)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .allowsHitTesting(false)
            }
        }
        #else
        if usesSidebar {
            // Full-width iPad: a sidebar like the Mac instead of a stretched
            // phone layout. Split View and Slide Over fall back to tabs.
            NavigationSplitView {
                List(AppSection.visibleCases, selection: Binding(
                    get: { Optional(selectedSection) },
                    set: { if let section = $0 { selectedSection = section } }
                )) { section in
                    Label(section.rawValue, systemImage: section.symbolName)
                        .tag(section)
                }
                .navigationTitle("Mississipeer")
            } detail: {
                PrivateModeNavigationStack(lock: container.privateMode) {
                    destination(for: selectedSection)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer(hiddenIn: selectedSection) }
            }
        } else {
            TabView(selection: $selectedSection) {
                ForEach(AppSection.visibleCases) { section in
                    PrivateModeNavigationStack(lock: container.privateMode) {
                        destination(for: section)
                    }
                    // Inset inside each tab so the mini-player sits above the
                    // tab bar rather than below it.
                    .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer(hiddenIn: section) }
                    // The inset hides the list from the tab bar, which then
                    // stayed see-through with rows showing under it.
                    .toolbarBackground(.visible, for: .tabBar)
                    .tabItem { Label(section.rawValue, systemImage: section.symbolName) }
                    .tag(section)
                }
            }
        }
        #endif
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer(hiddenIn: selectedSection) }
        #endif
        .task { await container.playerViewModel.prepare() }
        .onReceive(container.privateMode.didLock) { automatically in
            #if os(macOS)
            // The preview panel is a window of its own.
            if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared()?.orderOut(nil) }
            #endif
            guard automatically else { return }
            selectedMediaTab = .library
            selectedSection = .folders
        }
        #if os(macOS)
        .alert("Folder share", isPresented: Binding(
            get: { dropError != nil }, set: { if !$0 { dropError = nil } }
        )) {
            Button("OK") { dropError = nil }
        } message: {
            Text(dropError ?? "The folder could not be shared.")
        }
        #endif
    }

    #if os(iOS)
    /// Only an iPad gets the sidebar. A large iPhone turned sideways also
    /// reports a regular width, and switching layouts then threw away the
    /// screen being shown: Full Screen on a video turned the phone sideways and
    /// landed back on the folder list (DEC-0044).
    private var usesSidebar: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }
    #endif

    /// The player already fills the Now Playing tab, so the mini-player would
    /// only repeat it there.
    @ViewBuilder
    private func miniPlayer(hiddenIn section: AppSection) -> some View {
        if !(section == .media && selectedMediaTab == .nowPlaying) {
            MiniPlayerView(viewModel: container.playerViewModel) {
                selectedMediaTab = .nowPlaying
                selectedSection = .media
            }
        }
    }

    #if os(macOS)
    /// Resilio-style: one large + at the top of the sidebar opens a panel that
    /// explains each way to add something.
    private var addButton: some View {
        Button { isShowingAddPanel.toggle() } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(.white)
                .background(AppTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Add a folder, enter a key, or pair a device")
        .accessibilityLabel("Add")
        .popover(isPresented: $isShowingAddPanel, arrowEdge: .trailing) {
            AddPanel { choice in
                isShowingAddPanel = false
                switch choice {
                case .addFolder: addFolder()
                case .enterKey: add(.enterKey(""))
                case .importFile: add(.importFolders(nil))
                case .pairDevice:
                    selectedSection = .settings
                    pairingRequested = true
                }
            }
        }
    }
    #endif

    /// Folders and Media carry the private-mode lock (DEC-0033). Locking
    /// rebuilds them, which closes any folder browser or player screen that was
    /// showing a private folder.
    @ViewBuilder
    private func destination(for section: AppSection) -> some View {
        switch section {
        case .folders, .media:
            PrivateModeSectionHost(lock: container.privateMode) { sectionContent(for: section) }
        case .settings:
            #if os(macOS)
            // The Mac detail column has no stack of its own, so Settings brings
            // one: Manage Trusted Devices pushes onto it and gets a back button.
            // Keyed by section so leaving Settings and coming back starts at its root.
            NavigationStack { sectionContent(for: section) }
                .id(section)
            #else
            sectionContent(for: section)
            #endif
        }
    }

    @ViewBuilder
    private func sectionContent(for section: AppSection) -> some View {
        switch section {
        case .folders:
            FoldersView(
                engine: container.syncEngine,
                controller: container.syncthingController,
                indexer: container.libraryIndexer,
                addAction: $syncAddAction
            )
        case .media:
            MediaView(
                indexer: container.libraryIndexer,
                engine: container.syncEngine,
                playerViewModel: container.playerViewModel,
                selectedTab: $selectedMediaTab,
                onAddLibrary: addFolder,
                onPlay: play
            )
        case .settings:
            SettingsView(
                syncEngine: container.syncEngine,
                controller: container.syncthingController,
                gateway: container.mediaGateway,
                indexer: container.libraryIndexer,
                pairingRequested: $pairingRequested,
                onAddLibrary: addFolder,
                onSetup: { syncOnboardingCompleted = false }
            )
        }
    }

    private func play(_ item: MediaItem) {
        Task {
            await container.playerViewModel.prepare(toSelect: item)
            await container.playerViewModel.select(item)
            selectedMediaTab = .nowPlaying
            selectedSection = .media
        }
    }

    private func addFolder() {
        selectedSection = .folders
        syncAddAction = .addFolder(nil)
    }

    #if os(macOS)
    private func handleFolderDrop(_ providers: [NSItemProvider]) -> Bool {
        guard FolderDrop.hasFiles(providers) else { return false }
        Task { @MainActor in
            if let file = await FolderDrop.exportFile(from: providers) {
                selectedSection = .folders
                syncAddAction = .importFolders(file)
                return
            }
            let folders = await FolderDrop.folders(from: providers)
            guard !folders.isEmpty else {
                dropError = "Only folders can be synced. Drop a folder instead."
                return
            }
            selectedSection = .folders
            syncAddAction = .addFolders(folders)
        }
        return true
    }
    #endif
}

#if os(macOS)
private enum AddPanelChoice: CaseIterable, Identifiable {
    case addFolder, enterKey, importFile, pairDevice

    var id: Self { self }

    var title: String {
        switch self {
        case .addFolder: "Add a Folder"
        case .enterKey: "Enter a Key or Link"
        case .importFile: "Import an Export File"
        case .pairDevice: "Pair a Device"
        }
    }

    var detail: String {
        switch self {
        case .addFolder: "Sync a folder from this Mac with your devices. Its media appears in Media."
        case .enterKey: "Receive a folder someone shared with you."
        case .importFile: "Add a group of folders exported on another device, all at once."
        case .pairDevice: "Link another Mac with a pairing code so you can share folders with it."
        }
    }

    var symbolName: String {
        switch self {
        case .addFolder: "folder.fill.badge.plus"
        case .enterKey: "key.fill"
        case .importFile: "square.and.arrow.down"
        case .pairDevice: "qrcode"
        }
    }
}

private struct AddPanel: View {
    let onChoose: (AddPanelChoice) -> Void
    @State private var hovered: AddPanelChoice?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(AddPanelChoice.allCases) { choice in
                Button { onChoose(choice) } label: {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: choice.symbolName)
                            .font(.title2)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(choice.title).font(.headline)
                            Text(choice.detail)
                                .font(.subheadline)
                                .foregroundStyle(hovered == choice ? Color.white.opacity(0.9) : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .foregroundStyle(hovered == choice ? Color.white : Color.primary)
                    .background(hovered == choice ? AppTheme.accent : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? choice : (hovered == choice ? nil : hovered) }
                if choice == .importFile { Divider().padding(.horizontal, 18) }
            }
        }
        .padding(.vertical, 6)
        .frame(width: 380)
    }
}
#endif

struct RootViewPreviews: PreviewProvider {
    static var previews: some View {
        RootView()
            .environmentObject(AppContainer(
                database: InMemoryAppDatabase(snapshot: SampleData.snapshot),
                syncEngine: MockSyncEngine(),
                syncthingController: MockSyncthingController(),
                libraryIndexer: MockMediaLibraryIndexer(),
                playbackStateStore: MockPlaybackStateStore(),
                deviceManager: MockDeviceManager()
            ))
    }
}

struct FoldersView: View {
    private let engine: any SyncEngineProtocol
    private let controller: any SyncthingControlling
    private let indexer: any MediaLibraryIndexing
    @Binding private var addAction: SyncAddAction?

    init(
        engine: any SyncEngineProtocol,
        controller: any SyncthingControlling,
        indexer: any MediaLibraryIndexing,
        addAction: Binding<SyncAddAction?>
    ) {
        self.engine = engine
        self.controller = controller
        self.indexer = indexer
        _addAction = addAction
    }

    var body: some View {
        Group {
            #if os(macOS)
            MacSyncFoldersView(engine: engine, controller: controller, indexer: indexer, addAction: $addAction)
            #else
            IOSSyncFoldersView(engine: engine, controller: controller, indexer: indexer, addAction: $addAction)
            #endif
        }
        .navigationTitle("Folders")
    }
}

struct MediaView: View {
    @Binding private var selectedTab: MediaTab
    @State private var macOnlyMessage: String?
    @ObservedObject private var playerViewModel: PlayerViewModel
    private let indexer: any MediaLibraryIndexing
    private let engine: any SyncEngineProtocol
    private let onAddLibrary: () -> Void
    private let onPlay: (MediaItem) -> Void

    init(
        indexer: any MediaLibraryIndexing,
        engine: any SyncEngineProtocol,
        playerViewModel: PlayerViewModel,
        selectedTab: Binding<MediaTab>,
        onAddLibrary: @escaping () -> Void,
        onPlay: @escaping (MediaItem) -> Void
    ) {
        self.indexer = indexer
        self.engine = engine
        self.playerViewModel = playerViewModel
        _selectedTab = selectedTab
        self.onAddLibrary = onAddLibrary
        self.onPlay = onPlay
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Media view", selection: $selectedTab) {
                ForEach(MediaTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.symbolName).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)

            switch selectedTab {
            case .library:
                LibraryView(indexer: indexer, engine: engine, onAddLibrary: addLibrary, onPlay: onPlay)
            case .nowPlaying:
                NowPlayingView(viewModel: playerViewModel, onBrowse: { selectedTab = .library }, onAddLibrary: addLibrary)
            }
        }
        .navigationTitle("Media")
        .alert("Add media from Folders", isPresented: Binding(
            get: { macOnlyMessage != nil }, set: { if !$0 { macOnlyMessage = nil } }
        )) {
            Button("OK") { macOnlyMessage = nil }
        } message: {
            Text(macOnlyMessage ?? "Enter a share key in Folders.")
        }
    }

    private func addLibrary() {
        #if os(macOS)
        onAddLibrary()
        #else
        macOnlyMessage = "On iPhone and iPad, media comes from your synced folders. Go to Folders to share a folder or enter a key."
        #endif
    }
}
