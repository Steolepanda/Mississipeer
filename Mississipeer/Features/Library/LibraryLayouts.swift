import SwiftUI

/// How Media lays out its items (DEC-0035). Each type filter remembers its own
/// layout on this device: photos and video read best as a grid, music as Cover Flow.
enum LibraryLayout: String, CaseIterable, Identifiable, Codable {
    case list
    case grid
    case coverFlow

    var id: Self { self }

    var label: String {
        switch self {
        case .list: "List"
        case .grid: "Grid"
        case .coverFlow: "Cover Flow"
        }
    }

    var symbolName: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        case .coverFlow: "rectangle.stack"
        }
    }

    static func defaultLayout(for filter: LibraryFilter) -> LibraryLayout {
        switch filter {
        case .music: .coverFlow
        case .movies, .images: .grid
        case .all, .pdfs, .models, .documents: .list
        }
    }

    /// The stored choice for `filter`, from a JSON map of filter to layout.
    static func layout(for filter: LibraryFilter, in stored: String) -> LibraryLayout {
        decode(stored)[filter.rawValue].flatMap(LibraryLayout.init(rawValue:)) ?? defaultLayout(for: filter)
    }

    static func storing(_ layout: LibraryLayout, for filter: LibraryFilter, in stored: String) -> String {
        var map = decode(stored)
        map[filter.rawValue] = layout.rawValue
        guard let data = try? JSONEncoder().encode(map), let text = String(data: data, encoding: .utf8) else { return stored }
        return text
    }

    private static func decode(_ stored: String) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8))) ?? [:]
    }
}

/// A square of artwork: the QuickLook thumbnail when the file is here, the
/// kind's symbol otherwise.
struct MediaArtworkView: View {
    let item: MediaItem
    let loader: MediaThumbnailLoader
    var pixelSize = 360
    var cornerRadius: CGFloat = 8
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            // Opaque, so covers stacked in Cover Flow never show through.
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.background)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AppTheme.accent.opacity(0.14))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: item.playbackKind.mediaKind.symbolName)
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(AppTheme.accent)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if !item.isAvailableLocally {
                Image(systemName: "icloud")
                    .font(.caption.weight(.semibold))
                    .padding(5)
                    .background(.thinMaterial, in: Circle())
                    .padding(6)
                    .accessibilityLabel("Online only")
            }
        }
        .task(id: MediaThumbnailLoader.key(for: item, pixelSize: pixelSize)) {
            image = await loader.thumbnail(for: item, pixelSize: pixelSize)
        }
    }
}

/// Square tiles under each folder's heading, sized to the window.
struct MediaGridView: View {
    let groups: [MediaFolderGroup]
    let loader: MediaThumbnailLoader
    let onPlay: (MediaItem) -> Void

    private var columns: [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)]
        #else
        [GridItem(.adaptive(minimum: 104, maximum: 200), spacing: 12)]
        #endif
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.items) { item in tile(item) }
                } header: {
                    Label("\(group.library.name) / \(group.folder)", systemImage: "rectangle.stack")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                        .background(.bar)
                }
            }
        }
        .padding(.horizontal)
    }

    private func tile(_ item: MediaItem) -> some View {
        Button { onPlay(item) } label: {
            VStack(alignment: .leading, spacing: 5) {
                MediaArtworkView(item: item, loader: loader)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottom) { progressBar(item) }
                Text(item.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle = Self.subtitle(item) {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.source == .demo)
        .accessibilityLabel("\(item.title), \(item.playbackKind.label), \(item.availability.label)")
    }

    @ViewBuilder private func progressBar(_ item: MediaItem) -> some View {
        if item.playbackKind.isTimeBased, item.duration > 0, item.playbackPosition > 0 {
            GeometryReader { proxy in
                Capsule().fill(AppTheme.accent)
                    .frame(width: proxy.size.width * min(1, item.playbackPosition / item.duration), height: 3)
            }
            .frame(height: 3)
            .padding(6)
        }
    }

    static func subtitle(_ item: MediaItem) -> String? {
        let detail = [item.artist, item.albumTitle].compactMap { $0 }.joined(separator: " • ")
        if !detail.isEmpty { return detail }
        return item.playbackKind.isTimeBased ? MediaFormatting.duration(item.duration) : nil
    }
}

/// Cover Flow: the focused item faces you in the middle; the others turn away
/// to either side. Drag or swipe to flip through, click or tap a side cover to
/// bring it to the middle and the middle one to play it; arrow keys work on the
/// Mac. Covers are placed from their distance to the middle, so it needs
/// nothing newer than macOS 13.
struct CoverFlowView: View {
    let items: [MediaItem]
    let loader: MediaThumbnailLoader
    let onPlay: (MediaItem) -> Void
    /// The index in the middle; fractional while dragging.
    @State private var position: CGFloat = 0
    @GestureState private var dragOffset: CGFloat = 0

    #if os(macOS)
    private let coverSize: CGFloat = 260
    #else
    private let coverSize: CGFloat = 200
    #endif
    /// How far one drag step moves, and how many covers to each side are drawn.
    private var step: CGFloat { coverSize * 0.45 }
    private let visibleEachSide = 7

    private var current: CGFloat { position - dragOffset / step }
    private var focusedIndex: Int { Self.clampedIndex(Int(position.rounded()), count: items.count) }
    private var focused: MediaItem? { items.indices.contains(focusedIndex) ? items[focusedIndex] : nil }

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                ForEach(visibleIndices, id: \.self) { index in
                    cover(items[index], at: index)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: coverSize * 1.25)
            .contentShape(Rectangle())
            .gesture(drag)
            #if os(macOS)
            .focusable()
            .onMoveCommand { direction in
                if direction == .left { move(by: -1) } else if direction == .right { move(by: 1) }
            }
            #endif

            if let focused {
                VStack(spacing: 4) {
                    Text(focused.title).font(.headline).lineLimit(1)
                    if let subtitle = MediaGridView.subtitle(focused) {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HStack(spacing: 14) {
                        Button { move(by: -1) } label: { Image(systemName: "chevron.left") }
                            .disabled(focusedIndex == 0)
                            .accessibilityLabel("Previous")
                        Button { onPlay(focused) } label: {
                            Label(focused.playbackKind.isTimeBased ? "Play" : "Open", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(focused.source == .demo)
                        Button { move(by: 1) } label: { Image(systemName: "chevron.right") }
                            .disabled(focusedIndex >= items.count - 1)
                            .accessibilityLabel("Next")
                    }
                    .padding(.top, 4)
                    Text("\(focusedIndex + 1) of \(items.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical)
        .onValueChange(of: items.map(\.id)) { _ in
            position = CGFloat(Self.clampedIndex(Int(position.rounded()), count: items.count))
        }
    }

    private var visibleIndices: [Int] {
        guard !items.isEmpty else { return [] }
        let middle = Self.clampedIndex(Int(current.rounded()), count: items.count)
        let lower = max(0, middle - visibleEachSide)
        let upper = min(items.count - 1, middle + visibleEachSide)
        return Array(lower...upper)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($dragOffset) { value, state, _ in state = value.translation.width }
            .onEnded { value in
                let target = position - value.predictedEndTranslation.width / step
                withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                    position = CGFloat(Self.clampedIndex(Int(target.rounded()), count: items.count))
                }
            }
    }

    private func cover(_ item: MediaItem, at index: Int) -> some View {
        let distance = CGFloat(index) - current
        let side: CGFloat = distance < 0 ? -1 : 1
        let near = min(abs(distance), 1)
        let x = side * (near * coverSize * 0.62 + max(0, abs(distance) - 1) * coverSize * 0.24)
        let isFocused = index == focusedIndex
        return MediaArtworkView(item: item, loader: loader, pixelSize: 520, cornerRadius: 6)
            .frame(width: coverSize, height: coverSize)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 8)
            .rotation3DEffect(.degrees(Double(-55 * side * near)), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .scaleEffect(1 - 0.16 * near)
            .offset(x: x)
            .zIndex(-Double(abs(distance)))
            .onTapGesture {
                if isFocused {
                    onPlay(item)
                } else {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { position = CGFloat(index) }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
    }

    private func move(by steps: Int) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            position = CGFloat(Self.clampedIndex(focusedIndex + steps, count: items.count))
        }
    }

    static func clampedIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, index), count - 1)
    }
}

extension View {
    /// `onChange` without the iOS 17 deprecation warning, still running on macOS 13.
    @ViewBuilder
    func onValueChange<Value: Equatable>(of value: Value, perform action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value) { newValue in action(newValue) }
        }
    }
}

