#if os(macOS)
import AppKit
import SwiftUI

/// Files that changed lately in all synced folders (DEC-0057).
struct RecentChangesView: View {
    static let refreshInterval: Duration = .seconds(2)

    @ObservedObject var viewModel: SyncViewModel
    let searchText: String
    let onShowOldVersions: (SyncFolder) -> Void
    @State private var changes: [SyncChange]?
    @State private var expanded = Set<String>()

    var body: some View {
        let folders = Dictionary(viewModel.snapshot.folders.map { ($0.syncthingFolderID, $0) }, uniquingKeysWith: { first, _ in first })
        // Filtered again here: a folder can become hidden between two reads.
        let shown = SyncChange.visible(changes ?? [], in: viewModel.snapshot).filter { change in
            searchText.isEmpty || change.path.localizedCaseInsensitiveContains(searchText)
                || folders[change.syncthingFolderID]?.name.localizedCaseInsensitiveContains(searchText) == true
        }
        Group {
            if changes == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text(searchText.isEmpty ? "No changes yet" : "No changes match this search").font(.headline)
                    if searchText.isEmpty {
                        Text("Files that arrive, change or are deleted while Mississipeer is open appear here.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(SyncChangeGroup.groups(shown)) { group in
                        if group.changes.count == 1 || !searchText.isEmpty {
                            ForEach(group.changes) { row($0, in: folders[$0.syncthingFolderID]) }
                        } else {
                            DisclosureGroup(isExpanded: Binding(
                                get: { expanded.contains(group.id) },
                                set: { if $0 { expanded.insert(group.id) } else { expanded.remove(group.id) } }
                            )) {
                                ForEach(group.changes) { row($0, in: folders[$0.syncthingFolderID]) }
                            } label: {
                                groupLabel(group, in: folders[group.changes[0].syncthingFolderID])
                            }
                        }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                let latest = await viewModel.recentChanges()
                if latest != changes { changes = latest }
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    private func groupLabel(_ group: SyncChangeGroup, in folder: SyncFolder?) -> some View {
        let change = group.changes[0]
        return line(
            symbol: SyncChangeSymbol.name(change), tint: SyncChangeSymbol.tint(change),
            title: "\(group.changes.count) files", detail: "\(folder?.name ?? "Folder") · \(change.summary)", at: change.at
        )
    }

    private func row(_ change: SyncChange, in folder: SyncFolder?) -> some View {
        let url = folder?.localURL?.appendingPathComponent(change.path)
        return line(
            symbol: SyncChangeSymbol.name(change), tint: SyncChangeSymbol.tint(change), title: change.name,
            detail: "\(folder?.name ?? "Folder") · \(change.summary)", at: change.at
        )
        .help(change.path)
        .contextMenu {
            if let url, change.kind == .updated {
                Button("Open") { NSWorkspace.shared.open(url) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if let folder, change.deviceName != nil {
                Button("Old Versions…") { onShowOldVersions(folder) }
            }
        }
    }

    private func line(symbol: String, tint: Color, title: String, detail: String, at date: Date) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(Calendar.current.isDateInToday(date)
                 ? date.formatted(date: .omitted, time: .shortened)
                 : date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 3)
    }
}

enum SyncChangeSymbol {
    static func name(_ change: SyncChange) -> String {
        if change.kind == .deleted { return "trash" }
        return change.deviceName == nil ? "pencil" : "arrow.down.circle"
    }
    static func tint(_ change: SyncChange) -> Color {
        if change.kind == .deleted { return .red }
        return change.deviceName == nil ? .secondary : .blue
    }
}
#endif
