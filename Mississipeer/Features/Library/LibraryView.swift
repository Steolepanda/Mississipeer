import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var container: AppContainer
    @StateObject private var viewModel: LibraryViewModel
    @State private var previewState = MediaPreviewState()
    /// Each type filter's layout on this device (DEC-0035).
    @AppStorage("libraryLayoutsByFilter") private var storedLayouts = ""
    private let onAddLibrary: () -> Void
    let onPlay: (MediaItem) -> Void

    init(indexer: any MediaLibraryIndexing, engine: (any SyncEngineProtocol)? = nil,
         onAddLibrary: @escaping () -> Void = {}, onPlay: @escaping (MediaItem) -> Void) {
        _viewModel = StateObject(wrappedValue: LibraryViewModel(indexer: indexer, engine: engine))
        self.onAddLibrary = onAddLibrary
        self.onPlay = onPlay
    }

    private var layout: LibraryLayout {
        LibraryLayout.layout(for: viewModel.filter, in: storedLayouts)
    }

    private var layoutBinding: Binding<LibraryLayout> {
        Binding(
            get: { layout },
            set: { storedLayouts = LibraryLayout.storing($0, for: viewModel.filter, in: storedLayouts) }
        )
    }

    var body: some View {
        content
            .searchable(text: $viewModel.searchText, prompt: "Search titles, artists, albums, or folders")
            .toolbar {
                ToolbarItemGroup {
                    layoutPicker
                    previewMenu
                    Button { Task { await viewModel.rescanAll() } } label: {
                        Label("Rescan All", systemImage: "arrow.clockwise")
                    }
                }
            }
            .task { await viewModel.load() }
            .task {
                let stream = await container.mediaPreviews.updates()
                for await state in stream {
                    if Task.isCancelled { break }
                    previewState = state
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch layout {
        case .list:
            catalogue
        case .grid:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    filterBar
                    if viewModel.folderGroups.isEmpty {
                        emptyState
                    } else {
                        MediaGridView(groups: viewModel.folderGroups, loader: container.mediaThumbnails, onPlay: onPlay)
                    }
                }
                .padding(.vertical, 8)
            }
        case .coverFlow:
            VStack(spacing: 0) {
                filterBar
                Spacer(minLength: 0)
                if viewModel.filteredMedia.isEmpty {
                    emptyState
                } else {
                    CoverFlowView(items: viewModel.filteredMedia, loader: container.mediaThumbnails, onPlay: onPlay)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
        }
    }

    private var layoutPicker: some View {
        Picker("Layout", selection: layoutBinding) {
            ForEach(LibraryLayout.allCases) { option in
                Label(option.label, systemImage: option.symbolName).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .help("List, Grid or Cover Flow")
    }

    /// The list's filters as compact menus, for the grid and Cover Flow.
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Picker("Type", selection: $viewModel.filter) {
                    ForEach(LibraryFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Availability", selection: $viewModel.availability) {
                    ForEach(LibraryAvailabilityFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Sort", selection: $viewModel.sort) {
                    ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                }
                if viewModel.hasFilters { Button("Clear Filters") { viewModel.clearFilters() } }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .padding(.horizontal)
        }
    }

    private var catalogue: some View {
        List {
            Section {
                Picker("Type", selection: $viewModel.filter) {
                    ForEach(LibraryFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Availability", selection: $viewModel.availability) {
                    ForEach(LibraryAvailabilityFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Sort", selection: $viewModel.sort) {
                    ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                }
                if viewModel.hasFilters { Button("Clear Filters") { viewModel.clearFilters() } }
            }
            scanStates
            if !viewModel.continueItems.isEmpty {
                Section("Continue Watching or Listening") {
                    ForEach(Array(viewModel.continueItems.prefix(5))) { item in mediaRow(item) }
                }
            }
            ForEach(viewModel.folderGroups) { group in
                Section {
                    ForEach(group.items) { item in mediaRow(item) }
                } header: {
                    Label("\(group.library.name) / \(group.folder)", systemImage: "rectangle.stack")
                }
            }
            if viewModel.folderGroups.isEmpty { emptyState }
        }
    }

    private var previewMenu: some View {
        Menu {
            ForEach(viewModel.libraries.filter { $0.source != .demo }) { library in
                Toggle(library.name, isOn: Binding(
                    get: { previewState.enabledLibraryIDs.contains(library.id) },
                    set: { enabled in Task { await container.mediaPreviews.setEnabled(enabled, libraryID: library.id) } }
                ))
            }
            Divider()
            Text("Thumbnails and video previews are off by default for each folder.")
            if previewState.isGenerating { Text("Generating video previews…") }
            if let message = previewState.errorMessage { Text(message) }
            Button("Clear Video Preview Cache", role: .destructive) {
                Task { await container.mediaPreviews.clearCache() }
            }
        } label: {
            Label("Video Previews", systemImage: "photo.on.rectangle.angled")
        }
    }

    private func mediaRow(_ item: MediaItem) -> some View {
        VideoPreviewRow(item: item, cache: container.mediaPreviews, previewState: previewState) { frames in
            Button { onPlay(item) } label: {
                HStack(spacing: 12) {
                    if let frame = frames.first {
                        VideoPreviewImage(frame: frame)
                            .frame(width: 64, height: 40)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Image(systemName: item.playbackKind.mediaKind.symbolName)
                            .frame(width: 28)
                            .foregroundStyle(AppTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.headline).lineLimit(2)
                        let detail = [item.artist, item.albumTitle].compactMap { $0 }.joined(separator: " • ")
                        Text(detail.isEmpty ? item.fileName : detail)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            durationAndSize(for: item)
                            availabilityStatus(for: item)
                        }
                        VStack(alignment: .trailing, spacing: 4) {
                            durationAndSize(for: item)
                            availabilityStatus(for: item)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item.source == .demo)
            .opacity(item.source == .demo ? 0.72 : 1)
            .accessibilityHint(item.source == .demo ? "This example cannot be played. Add a local library to use real media." : "")
            .accessibilityLabel("\(item.title), \(item.playbackKind.label), \(item.availability.label)")
        }
    }

    private func durationAndSize(for item: MediaItem) -> some View {
        HStack(spacing: 8) {
            if item.playbackKind.isTimeBased { Text(MediaFormatting.duration(item.duration)).monospacedDigit() }
            Text(MediaFormatting.byteFormatter.string(fromByteCount: item.fileSize))
                .frame(minWidth: 75, alignment: .trailing)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func availabilityStatus(for item: MediaItem) -> some View {
        StatusChip(
            text: item.source == .demo ? "Unavailable example" : item.availability.label,
            symbol: item.source == .demo ? "exclamationmark.triangle.fill" : item.availability.symbolName,
            tint: availabilityTint(for: item)
        )
    }

    private func availabilityTint(for item: MediaItem) -> Color {
        if item.source == .demo { return .orange }
        switch item.availability {
        case .onThisDevice: return .mint
        case .availableFromTrustedDevices: return .cyan
        case .noSource: return .orange
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if viewModel.isLoading || viewModel.isScanning {
                ProgressView("Scanning Your Libraries…")
            } else {
                Image(systemName: viewModel.hasFilters ? "magnifyingglass" : "rectangle.stack.badge.plus").font(.largeTitle)
                Text(viewModel.hasFilters ? "No Matching Media" : viewModel.libraries.isEmpty ? "Add Your First Library" : "No Supported Media Found").font(.headline)
            }
            Text(viewModel.hasFilters ? "Try another type, availability, or search." : "Add a folder to sync its files and browse audio, video, images, PDFs, 3D models, and documents.")
                .font(.caption).foregroundStyle(.secondary)
            if viewModel.hasFilters { Button("Clear Filters") { viewModel.clearFilters() } }
            else if !viewModel.isLoading && !viewModel.isScanning {
                #if os(macOS)
                Button("Add a Folder", action: onAddLibrary).buttonStyle(.borderedProminent)
                #else
                Text("Library acquisition requires the planned iPhone/iPad sync engine.").font(.caption).foregroundStyle(.secondary)
                #endif
                if !viewModel.libraries.isEmpty { Button("Rescan Libraries") { Task { await viewModel.rescanAll() } } }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    @ViewBuilder private var scanStates: some View {
        if let error = viewModel.errorMessage {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                Button("Retry") { Task { await viewModel.load(); await viewModel.rescanAll() } }
            }
        }
        ForEach(viewModel.libraries) { library in
            if let status = viewModel.statuses[library.id], status != .idle {
                Section {
                    if status == .scanning { ProgressView("Scanning \(library.name)…") }
                    else {
                        Label("\(library.name): \(status.label)", systemImage: "exclamationmark.triangle.fill")
                        Text("Reconnect the drive or check folder access, then retry.").font(.caption).foregroundStyle(.secondary)
                        Button("Retry Scan") { Task { await viewModel.rescan(library) } }
                    }
                }
            }
        }
    }
}
