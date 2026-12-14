import SwiftUI

struct PlaylistEditorView: View {
    let mediaItems: [MediaItem]
    let playlist: Playlist?
    let draftID: UUID
    let draftCreatedAt: Date
    let onSave: (UUID, Date, String, [PlaylistItem]) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var items: [PlaylistItem]
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var isAddingMedia = false
    @State private var confirmsDiscard = false
    private let originalName: String
    private let originalEntryIDs: [UUID]

    init(
        playlist: Playlist?,
        draftID: UUID,
        draftCreatedAt: Date,
        mediaItems: [MediaItem],
        onSave: @escaping (UUID, Date, String, [PlaylistItem]) async -> Bool
    ) {
        self.playlist = playlist
        self.draftID = draftID
        self.draftCreatedAt = draftCreatedAt
        self.mediaItems = mediaItems
        self.onSave = onSave
        let sortedItems = playlist?.items.sorted { $0.position < $1.position } ?? []
        originalName = playlist?.name ?? ""
        originalEntryIDs = sortedItems.map(\.id)
        _name = State(initialValue: originalName)
        _items = State(initialValue: sortedItems)
    }

    private var hasUnsavedChanges: Bool {
        name != originalName || items.map(\.id) != originalEntryIDs
    }

    var body: some View {
        NavigationStack {
            Form {
                if let saveError {
                    Section {
                        Label(saveError, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel(saveError)
                    }
                }
                TextField("Playlist name", text: $name)
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    #endif
                Section {
                    if items.isEmpty {
                        Text("Add music, video, or other media to this playlist.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(items) { entry in
                        playlistEntry(entry)
                    }
                    Button { isAddingMedia = true } label: {
                        Label("Add Media", systemImage: "plus.circle")
                    }
                    .disabled(selectableMediaItems.isEmpty)
                } header: {
                    Text("Items · \(items.count)")
                } footer: {
                    Text("Entries stay on this device. An unavailable item remains in the playlist until you remove it.")
                }
            }
            .navigationTitle(playlist == nil ? "New Playlist" : "Edit Playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasUnsavedChanges { confirmsDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("Discard changes to this playlist?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        isSaving = true
                        Task {
                            let succeeded = await onSave(draftID, draftCreatedAt, name, items)
                            isSaving = false
                            if succeeded {
                                dismiss()
                            } else {
                                saveError = "The playlist could not be saved or reloaded on this device. Try again."
                            }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
        }
        .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
        .sheet(isPresented: $isAddingMedia) {
            PlaylistMediaPicker(items: selectableMediaItems) { item in
                items.append(PlaylistItem(
                    id: UUID(),
                    mediaItemID: item.id,
                    position: items.count,
                    addedAt: Date()
                ))
            }
        }
        #if os(macOS)
        .frame(minWidth: 340, minHeight: 420)
        #endif
    }

    private func playlistEntry(_ entry: PlaylistItem) -> some View {
        let item = mediaItems.first { $0.id == entry.mediaItemID }
        return HStack(spacing: 10) {
            Image(systemName: item?.playbackKind.mediaKind.symbolName ?? "questionmark.circle")
                .foregroundStyle(item == nil ? .secondary : AppTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(item?.title ?? "Unavailable media")
                    .lineLimit(1)
                if item == nil {
                    Text("This item is not in the current library view.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button { move(entry.id, offset: -1) } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(index(of: entry.id) == 0)
            .accessibilityLabel("Move up")
            Button { move(entry.id, offset: 1) } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(index(of: entry.id) >= items.count - 1)
            .accessibilityLabel("Move down")
            Button(role: .destructive) { items.removeAll { $0.id == entry.id } } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove from playlist")
        }
    }

    private var selectableMediaItems: [MediaItem] {
        mediaItems.filter { item in
            guard item.source != .demo else { return false }
            if item.isAvailableLocally { return true }
            guard let url = item.remoteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
            return url.host?.hasSuffix(".invalid") == false
        }
    }

    private func index(of id: UUID) -> Int {
        items.firstIndex(where: { $0.id == id }) ?? items.endIndex
    }

    private func move(_ id: UUID, offset: Int) {
        guard let source = items.firstIndex(where: { $0.id == id }) else { return }
        let destination = source + offset
        guard items.indices.contains(destination) else { return }
        let entry = items.remove(at: source)
        items.insert(entry, at: destination)
    }
}

/// A searchable list replaces a flat menu, which becomes unusable on a phone
/// once a library holds more than a screenful of media.
private struct PlaylistMediaPicker: View {
    let items: [MediaItem]
    let onAdd: (MediaItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var addedCounts: [UUID: Int] = [:]

    private var filteredItems: [MediaItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter { item in
            [item.title, item.artist, item.albumTitle, item.fileName, item.relativePath]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            List(filteredItems) { item in
                Button {
                    onAdd(item)
                    addedCounts[item.id, default: 0] += 1
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.playbackKind.mediaKind.symbolName)
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).lineLimit(2)
                            if let detail = [item.artist, item.albumTitle].compactMap({ $0 }).first {
                                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        if let count = addedCounts[item.id] {
                            Label(count > 1 ? "Added ×\(count)" : "Added", systemImage: "checkmark.circle.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Adds this item to the end of the playlist")
            }
            .overlay {
                if filteredItems.isEmpty {
                    Text("No matching media").foregroundStyle(.secondary)
                }
            }
            .searchable(text: $searchText, prompt: "Search titles, artists, albums, or files")
            .navigationTitle("Add Media")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 460)
        #endif
    }
}
