import ImageIO
import SwiftUI

struct VideoPreviewImage: View {
    let frame: VideoPreviewFrame

    var body: some View {
        if let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
        }
    }
}

struct VideoPreviewRow<Content: View>: View {
    let item: MediaItem
    let cache: MediaPreviewCache
    let previewState: MediaPreviewState
    @ViewBuilder let content: ([VideoPreviewFrame]) -> Content
    @State private var frames: [VideoPreviewFrame] = []
    @State private var showsPreview = false
    @State private var loadedEpoch: Int?

    private struct LoadID: Hashable {
        var key: String?
        var enabled: Bool
        var epoch: Int
    }

    private var isEnabled: Bool {
        item.source != .demo && item.playbackKind == .video
            && (item.libraryID.map { previewState.enabledLibraryIDs.contains($0) } ?? false)
    }

    var body: some View {
        interaction
            .contextMenu {
                if isEnabled { Button("Show Video Preview") { showsPreview = true } }
            }
            .popover(isPresented: $showsPreview, arrowEdge: .bottom) {
                preview
                    .task { await cache.requestPreview(for: item.id) }
                    #if os(iOS)
                    .presentationDetents([.medium, .large])
                    #endif
            }
            .task(id: LoadID(key: previewState.readyKeys[item.id], enabled: isEnabled, epoch: previewState.cacheEpoch)) {
                let cached = await cache.cachedFrames(for: item)
                guard !Task.isCancelled else { return }
                frames = isEnabled ? cached : []
                if !isEnabled || (loadedEpoch != nil && loadedEpoch != previewState.cacheEpoch) {
                    showsPreview = false
                }
                loadedEpoch = previewState.cacheEpoch
            }
    }

    @ViewBuilder private var interaction: some View {
        #if os(macOS)
        content(frames)
            .onHover { hovering in showsPreview = isEnabled && hovering }
        #else
        // Long press opens the context menu, whose Show Video Preview action
        // presents the frames. A second long-press recognizer would compete
        // with the menu and with taps and scrolling in the List.
        content(frames)
        #endif
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.title).font(.headline).lineLimit(2)
                Spacer()
                Button { showsPreview = false } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Close preview")
            }
            if frames.isEmpty {
                if previewState.isGenerating {
                    ProgressView("Generating preview…")
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Text("Video preview unavailable.").foregroundStyle(.secondary)
                    Button("Retry Preview") { Task { await cache.requestPreview(for: item.id) } }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 10) {
                    ForEach(frames, id: \.percent) { frame in
                        VStack(spacing: 4) {
                            VideoPreviewImage(frame: frame)
                                .frame(height: 72)
                                .frame(maxWidth: .infinity)
                                .background(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            Text("\(frame.percent)% · \(MediaFormatting.duration(frame.seconds))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(idealWidth: 400, maxWidth: 420)
    }
}
