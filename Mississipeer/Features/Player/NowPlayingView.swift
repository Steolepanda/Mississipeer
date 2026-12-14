import QuickLook
import SwiftUI

struct NowPlayingView: View {
    @ObservedObject var viewModel: PlayerViewModel
    var onBrowse: () -> Void = {}
    var onAddLibrary: () -> Void = {}
    @State private var showsQueue = false
    @State private var expandedPlaylistID: UUID?
    @State private var playlistEditorRequest: PlaylistEditorRequest?
    @State private var quickLookURL: URL?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let item = viewModel.selectedItem {
                    Text(item.title).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                    if item.playbackKind == .audio {
                        MusicPlayerView(item: item, artwork: viewModel.service.artwork)
                    } else if item.playbackKind == .video {
                        VideoPlayerView(service: viewModel.service, item: item)
                    } else if item.playbackKind == .image, let url = viewModel.service.documentURL {
                        ImageSlideshowView(
                            url: url,
                            title: item.title,
                            canNavigate: viewModel.canNavigateImages,
                            onPrevious: { Task { await viewModel.previousImage() } },
                            onNext: { Task { await viewModel.nextImage() } }
                        )
                    } else if let url = viewModel.service.documentURL {
                        #if os(iOS)
                        DocumentLaunchCard(title: item.title) { quickLookURL = url }
                        #else
                        DocumentPreviewView(url: url).frame(minHeight: 440)
                        #endif
                    } else if viewModel.service.playbackError == nil {
                        ProgressView("Opening file…")
                    }
                    if !item.playbackKind.isTimeBased, viewModel.activePlaylistID != nil {
                        HStack {
                            Button { Task { _ = await viewModel.previous() } } label: {
                                Label("Previous playlist item", systemImage: "backward.end.fill")
                            }
                            Button { Task { _ = await viewModel.next() } } label: {
                                Label("Next playlist item", systemImage: "forward.end.fill")
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    if item.playbackKind.isTimeBased {
                        playbackControls
                        capabilityBar
                    }
                    if let error = viewModel.service.playbackError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "play.rectangle").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text(viewModel.mediaItems.isEmpty ? "Add Your First Folder" : "Choose Something to Open").font(.title2.bold())
                        Text("Browse media from your synced folders. Your playback position is saved on this device.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(viewModel.mediaItems.isEmpty ? "Add a Folder" : "Browse Library",
                               action: viewModel.mediaItems.isEmpty ? onAddLibrary : onBrowse)
                            .buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity, minHeight: 340)
                }
                playlistsSection
            }
            .frame(maxWidth: 920).padding(24).frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .quickLookPreview($quickLookURL)
        .onChange(of: viewModel.service.documentURL) { _, url in
            // A selected document opens full screen, like Files; the card
            // left in the player reopens it after Quick Look is dismissed.
            guard let url, let item = viewModel.selectedItem,
                  !item.playbackKind.isTimeBased, item.playbackKind != .image else { return }
            quickLookURL = url
        }
        #endif
        .task { await viewModel.prepareIfNeeded() }
        .onDisappear { Task { await viewModel.persistProgress() } }
        .sheet(isPresented: $showsQueue) {
            VStack(spacing: 12) {
                HStack { Text("Playback Queue").font(.title2.bold()); Spacer(); Button("Done") { showsQueue = false } }
                List(viewModel.queuedItems) { item in
                    Button {
                        Task { await viewModel.select(item); showsQueue = false }
                    } label: {
                        HStack {
                            Label(item.title, systemImage: item.playbackKind.mediaKind.symbolName)
                            Spacer()
                            if item.id == viewModel.selectedItem?.id { Image(systemName: "speaker.wave.2") }
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(20).frame(minWidth: 300, minHeight: 360)
        }
        .sheet(item: $playlistEditorRequest) { request in
            PlaylistEditorView(playlist: request.playlist, draftID: request.id,
                               draftCreatedAt: request.createdAt, mediaItems: viewModel.mediaItems) {
                draftID, createdAt, name, items in
                await viewModel.savePlaylist(named: name, items: items, replacing: request.playlist,
                                             draftID: draftID, draftCreatedAt: createdAt)
            }
        }
    }

    private var playbackControls: some View {
        VStack(spacing: 16) {
            Slider(value: $viewModel.position, in: 0...max(viewModel.state.duration, 1),
                   onEditingChanged: viewModel.editingSeek)
                .accessibilityLabel("Playback position")
                .accessibilityValue(MediaFormatting.duration(viewModel.position))
            HStack {
                Text(MediaFormatting.duration(viewModel.position))
                Spacer()
                Text("−\(MediaFormatting.duration(max(0, viewModel.state.duration - viewModel.position)))")
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            ViewThatFits {
                transport(spacing: 24)
                transport(spacing: 10)
            }
        }.mediaPanel()
    }

    private func transport(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button { viewModel.toggleShuffle() } label: {
                Image(systemName: "shuffle").foregroundStyle(viewModel.isShuffleEnabled ? AppTheme.accent : .primary)
            }.accessibilityLabel(viewModel.isShuffleEnabled ? "Turn shuffle off" : "Turn shuffle on")
            Button { Task { await viewModel.previous() } } label: { Image(systemName: "backward.end.fill") }
                .accessibilityLabel("Previous item")
            Button { viewModel.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                .accessibilityLabel("Back 15 seconds")
            Button { viewModel.togglePlayback() } label: {
                Image(systemName: viewModel.state.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 48))
            }.accessibilityLabel(viewModel.state.isPlaying ? "Pause" : "Play")
            Button { viewModel.skip(by: 30) } label: { Image(systemName: "goforward.30") }
                .accessibilityLabel("Forward 30 seconds")
            Button { Task { await viewModel.next() } } label: { Image(systemName: "forward.end.fill") }
                .accessibilityLabel("Next item")
            Button { viewModel.cycleRepeat() } label: {
                Image(systemName: viewModel.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(viewModel.repeatMode == .off ? Color.primary : AppTheme.accent)
            }.accessibilityLabel("Repeat: \(viewModel.repeatMode.rawValue). Change repeat mode")
        }.font(.title3).buttonStyle(.plain).disabled(!viewModel.service.hasPlayableItem)
    }

    private var capabilityBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { capabilityControls }
            VStack(alignment: .leading, spacing: 12) { capabilityControls }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private var capabilityControls: some View {
        Menu {
            ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                Button("\(rate, specifier: "%g")×") { viewModel.setRate(Float(rate)) }
            }
        } label: { Label("\(viewModel.playbackRate, specifier: "%g")×", systemImage: "speedometer") }
        .accessibilityLabel("Playback speed")
        HStack(spacing: 4) {
            AirPlayRouteView(player: viewModel.service.player).frame(width: 40, height: 40)
            Text("AirPlay").font(.caption)
        }
        Menu {
            if viewModel.service.subtitleOptions.isEmpty { Text("No subtitles in this file") }
            if viewModel.service.canDisableSubtitles {
                Button { viewModel.service.selectSubtitle(nil) } label: {
                    Label("Off", systemImage: viewModel.service.subtitlesDisabled ? "checkmark" : "circle")
                }
            }
            ForEach(viewModel.service.subtitleOptions) { option in
                Button { viewModel.service.selectSubtitle(option.id) } label: {
                    Label(option.title, systemImage: option.isSelected ? "checkmark" : "circle")
                }
            }
        } label: { Label("Subtitles", systemImage: "captions.bubble") }
        Menu {
            if viewModel.service.audioOptions.isEmpty { Text("No alternate audio tracks in this file") }
            ForEach(viewModel.service.audioOptions) { option in
                Button { viewModel.service.selectAudio(option.id) } label: {
                    Label(option.title, systemImage: option.isSelected ? "checkmark" : "circle")
                }
            }
        } label: { Label("Audio", systemImage: "waveform") }
        Button { showsQueue = true } label: { Label("Queue", systemImage: "list.bullet") }
        if viewModel.selectedItem?.playbackKind == .audio {
            audiobookControls
        }
    }

    @ViewBuilder private var audiobookControls: some View {
        if !viewModel.service.chapters.isEmpty {
            Button { _ = viewModel.service.previousChapter() } label: {
                Label("Previous Chapter", systemImage: "backward.end")
            }
            .disabled(!canGoToPreviousChapter)
            Menu {
                ForEach(viewModel.service.chapters) { chapter in
                    Button {
                        viewModel.service.seekToChapter(chapter.index)
                    } label: {
                        Label(chapter.title, systemImage: chapter.index == viewModel.service.currentChapterIndex ? "checkmark" : "circle")
                    }
                }
            } label: {
                Label(currentChapterTitle, systemImage: "text.book.closed")
            }
            Button { _ = viewModel.service.nextChapter() } label: {
                Label("Next Chapter", systemImage: "forward.end")
            }
            .disabled(viewModel.service.currentChapterIndex.map {
                $0 >= viewModel.service.chapters.count - 1
            } ?? true)
        }
        Menu {
            ForEach(SleepTimerDuration.allCases) { duration in
                Button {
                    viewModel.service.startSleepTimer(duration)
                } label: {
                    Label(duration.label, systemImage: viewModel.service.sleepTimerDuration == duration ? "checkmark" : "timer")
                }
            }
            if viewModel.service.sleepTimerDuration != nil {
                Button("Cancel Sleep Timer", role: .destructive) {
                    viewModel.service.cancelSleepTimer()
                }
            }
        } label: {
            Label(sleepTimerTitle, systemImage: "moon.zzz")
        }
        .accessibilityLabel(sleepTimerTitle)
    }

    private var currentChapterTitle: String {
        guard let index = viewModel.service.currentChapterIndex,
              viewModel.service.chapters.indices.contains(index) else { return "Chapters" }
        return viewModel.service.chapters[index].title
    }

    private var canGoToPreviousChapter: Bool {
        guard let index = viewModel.service.currentChapterIndex,
              viewModel.service.chapters.indices.contains(index) else { return false }
        return index > 0 || viewModel.position - viewModel.service.chapters[index].start > 3
    }

    private var sleepTimerTitle: String {
        if let duration = viewModel.service.sleepTimerDuration {
            return "Sleep: \(duration.rawValue) min"
        }
        return "Sleep Timer"
    }

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Playlists").font(.title2.bold())
                Spacer()
                Button { playlistEditorRequest = PlaylistEditorRequest(playlist: nil) } label: {
                    Label("New Playlist", systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
            if let error = viewModel.playlistError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if viewModel.playlists.isEmpty {
                Text("Create a playlist for audio, video, images, and documents. Playlists stay on this device.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(viewModel.playlists) { playlist in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button {
                            expandedPlaylistID = expandedPlaylistID == playlist.id ? nil : playlist.id
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.name).font(.headline)
                                Text("\(playlist.items.count) items")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Button {
                            Task { await viewModel.playPlaylist(playlist.id) }
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Play \(playlist.name)")
                        Menu {
                            Button("Play") { Task { await viewModel.playPlaylist(playlist.id) } }
                            Button("Edit") { playlistEditorRequest = PlaylistEditorRequest(playlist: playlist) }
                            Button("Delete", role: .destructive) { Task { await viewModel.deletePlaylist(playlist.id) } }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("More actions for \(playlist.name)")
                    }
                    if expandedPlaylistID == playlist.id {
                        ForEach(playlist.items.sorted { $0.position < $1.position }) { entry in
                            let item = viewModel.mediaItem(for: entry)
                            Button {
                                Task { await viewModel.selectPlaylistEntry(playlistID: playlist.id, entryID: entry.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item?.playbackKind.mediaKind.symbolName ?? "questionmark.circle")
                                    Text(item?.title ?? "Unavailable media")
                                    Spacer()
                                    if viewModel.activePlaylistID == playlist.id && viewModel.activePlaylistItemID == entry.id {
                                        Image(systemName: "speaker.wave.2.fill")
                                    }
                                }
                                .font(.callout)
                                .foregroundStyle(item == nil ? .secondary : .primary)
                                .padding(.leading, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!viewModel.isPlaylistEntrySelectable(entry))
                            .accessibilityHint(item == nil ? "This media is not available in the current library." : "")
                        }
                    }
                }
                .mediaPanel()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct PlaylistEditorRequest: Identifiable {
        let id = UUID()
        let createdAt = Date()
        let playlist: Playlist?

        init(playlist: Playlist?) { self.playlist = playlist }
    }
}

struct MiniPlayerView: View {
    @ObservedObject var viewModel: PlayerViewModel
    let onOpen: () -> Void
    var body: some View {
        if let item = viewModel.selectedItem, item.playbackKind.isTimeBased {
            HStack(spacing: 16) {
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.headline).lineLimit(1)
                        Text(MediaFormatting.duration(viewModel.position)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityLabel("Open player for \(item.title)")
                Button { viewModel.togglePlayback() } label: {
                    Image(systemName: viewModel.state.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                }.buttonStyle(.plain).accessibilityLabel(viewModel.state.isPlaying ? "Pause" : "Play")
                Button { Task { await viewModel.next() } } label: { Image(systemName: "forward.end.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Next item")
            }.padding(14).background(.regularMaterial)
        }
    }
}
