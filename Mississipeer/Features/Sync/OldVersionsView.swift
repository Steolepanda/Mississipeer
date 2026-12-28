#if os(macOS)
import AppKit
import SwiftUI

/// Files other devices replaced or deleted in one folder, with Restore (DEC-0056).
struct OldVersionsView: View {
    let folder: SyncFolder
    let onChanged: () -> Void
    let onClose: () -> Void

    @AppStorage(OldVersionsSetting.defaultsKey) private var keepDays = OldVersionsSetting.defaultDays
    @State private var versions: [OldVersion]?
    @State private var searchText = ""
    @State private var selection = Set<String>()
    @State private var message: String?
    @State private var isConfirmingTrash = false

    private var shown: [OldVersion] {
        (versions ?? []).filter { searchText.isEmpty || $0.path.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Old versions in \(folder.name)").font(.title2.bold())
                    Text(caption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
            .padding(20)
            TextField("Search", text: $searchText).textFieldStyle(.roundedBorder).padding(.horizontal, 20).padding(.bottom, 10)
            Divider()
            if versions == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                Text(searchText.isEmpty ? "Nothing was replaced or deleted by another device yet." : "No files match.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(shown, selection: $selection) {
                    TableColumn("Name") { version in Text(version.path).lineLimit(1).truncationMode(.middle).help(version.path) }
                    TableColumn("What happened") { version in Text(version.isReplaced ? "Replaced" : "Deleted") }.width(100)
                    TableColumn("When") { version in Text(version.putAwayAt.formatted(date: .abbreviated, time: .shortened)) }.width(150)
                    TableColumn("Size") { version in
                        Text(ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file))
                    }.width(80)
                }
            }
            Divider()
            HStack {
                Text(ByteCountFormatter.string(fromByteCount: (versions ?? []).reduce(0) { $0 + $1.size }, countStyle: .file) + " kept")
                    .foregroundStyle(.secondary)
                if let message { Text(message).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Move All to Trash…") { isConfirmingTrash = true }.disabled(versions?.isEmpty != false)
                Button("Restore", action: restore).buttonStyle(.borderedProminent).disabled(selection.isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 700, minHeight: 440)
        .task { await load() }
        .confirmationDialog("Move all old versions in this folder to the Trash?", isPresented: $isConfirmingTrash, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive, action: trashAll)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your current files stay as they are. Empty the Trash to free the space.") }
    }

    private var caption: String {
        let time = keepDays == 0 ? "Old versions are not being kept now; turn this on in Settings."
            : "Files are kept here \(OldVersionsSetting.label(keepDays).lowercased()) after another device replaces or deletes them."
        return time + " A restored file syncs to your other devices again."
    }

    private func load() async {
        guard let root = folder.localURL else { versions = []; return }
        versions = await Task.detached(priority: .userInitiated) { OldVersions.list(in: root) }.value
        selection.formIntersection(Set((versions ?? []).map(\.id)))
    }

    private func restore() {
        guard let root = folder.localURL else { return }
        let chosen = (versions ?? []).filter { selection.contains($0.id) }
        Task {
            let restored = await Task.detached(priority: .userInitiated) {
                chosen.compactMap { try? OldVersions.restore($0, in: root) }
            }.value
            message = restored.count == chosen.count
                ? (restored.count == 1 ? "Restored \(restored[0].lastPathComponent)" : "Restored \(restored.count) files")
                : "\(chosen.count - restored.count) of \(chosen.count) could not be restored"
            await load()
            if !restored.isEmpty { onChanged() }
        }
    }

    private func trashAll() {
        guard let root = folder.localURL else { return }
        Task {
            let moved = await Task.detached(priority: .userInitiated) {
                (try? FileManager.default.trashItem(at: OldVersions.directory(in: root), resultingItemURL: nil)) != nil
            }.value
            message = moved ? "Moved to the Trash" : "They could not be moved to the Trash"
            await load()
        }
    }
}

struct OldVersionsSettingsRow: View {
    let controller: any SyncthingControlling
    @AppStorage(OldVersionsSetting.defaultsKey) private var days = OldVersionsSetting.defaultDays

    var body: some View {
        Picker("Keep files that other devices replace or delete", selection: Binding(
            get: { days }, set: { days = $0; Task { await controller.oldVersionsSettingChanged() } }
        )) {
            ForEach(OldVersionsSetting.choices, id: \.self) { Text(OldVersionsSetting.label($0)).tag($0) }
        }
        Text("Kept in a hidden folder inside each synced folder on this Mac, so they use disk space. To get one back, choose Old Versions… from a folder's menu in Folders.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
#endif
