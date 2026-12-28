#if os(macOS)
import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Shows both versions of each file next to each other (DEC-0055).
struct FolderConflictsView: View {
    let folder: SyncFolder
    /// Name of a device by the short ID in the copy's name.
    let deviceName: (String) -> String?
    /// Called after files moved, so the folder is checked again.
    let onChanged: () -> Void
    let onClose: () -> Void

    @State private var conflicts: [FolderConflict]?
    @State private var selectedID: String?
    @State private var identical = Set<String>()
    @State private var errorMessage: String?
    @State private var isConfirmingAll = false
    @State private var isWorking = false

    private var selected: FolderConflict? { conflicts?.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Two versions in \(folder.name)").font(.title2.bold())
                    Text("A file was changed on two devices before they synced. The version you don't keep goes to the Trash.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            if let conflicts {
                if conflicts.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle").font(.system(size: 36)).foregroundStyle(.green)
                        Text("No files with two versions").font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HSplitView {
                        list(conflicts).frame(minWidth: 220, idealWidth: 260, maxWidth: 380)
                        detail.frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                ProgressView("Looking for files…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let conflicts, !conflicts.isEmpty {
                Divider()
                bottomBar(conflicts)
            }
        }
        .frame(minWidth: 860, idealWidth: 980, minHeight: 520, idealHeight: 620)
        .task { await load() }
        .alert("The version was not changed", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
        .confirmationDialog("Keep the current version of every file?", isPresented: $isConfirmingAll, titleVisibility: .visible) {
            Button("Keep Current for All") { resolveAll(remaining.filter { $0.current != nil }) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The other versions go to the Trash on this Mac, and are removed from your other devices.")
        }
    }

    private var remaining: [FolderConflict] { conflicts ?? [] }

    private func list(_ conflicts: [FolderConflict]) -> some View {
        List(conflicts, selection: $selectedID) { conflict in
            VStack(alignment: .leading, spacing: 2) {
                Text((conflict.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(identical.contains(conflict.id) ? "Identical" : (conflict.path as NSString).deletingLastPathComponent)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .tag(conflict.id)
            .help(conflict.path)
        }
    }

    @ViewBuilder private var detail: some View {
        if let conflict = selected {
            FolderConflictDetail(
                conflict: conflict,
                isIdentical: identical.contains(conflict.id),
                copyDevice: deviceName(conflict.copyDeviceID),
                onKeepCurrent: { resolve(conflict) { try FolderConflicts.keepCurrent($0) } },
                onKeepCopy: { resolve(conflict) { try FolderConflicts.keepCopy($0) } },
                onKeepBoth: { resolve(conflict) { try FolderConflicts.keepBoth($0) } }
            )
            .id(conflict.id)
            .disabled(isWorking)
        } else {
            Text("Choose a file").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bottomBar(_ conflicts: [FolderConflict]) -> some View {
        HStack {
            Text(conflicts.count == 1 ? "1 file" : "\(conflicts.count) files").foregroundStyle(.secondary)
            if folder.mode == .receiveOnly {
                Text("This folder only receives, so what you choose here stays on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isWorking { ProgressView().controlSize(.small) }
            if !identical.isEmpty {
                Button("Remove \(identical.count) Identical \(identical.count == 1 ? "Copy" : "Copies")") {
                    resolveAll(conflicts.filter { identical.contains($0.id) })
                }
                .help("Both versions of these files have the same content")
            }
            Button("Keep Current for All…") { isConfirmingAll = true }
        }
        .disabled(isWorking)
        .padding(12)
    }

    private func load(preferring index: Int = 0) async {
        guard let root = folder.localURL else { conflicts = []; return }
        let (found, same) = await Task.detached(priority: .userInitiated) {
            let found = FolderConflicts.find(in: root)
            return (found, Set(found.filter(FolderConflicts.areIdentical).map(\.id)))
        }.value
        conflicts = found
        identical = same
        if selected == nil { selectedID = found.isEmpty ? nil : found[min(index, found.count - 1)].id }
    }

    private func resolve(_ conflict: FolderConflict, _ action: @escaping @Sendable (FolderConflict) throws -> Void) {
        run([conflict], action)
    }

    private func resolveAll(_ conflicts: [FolderConflict]) {
        run(conflicts) { try FolderConflicts.keepCurrent($0) }
    }

    private func run(_ conflicts: [FolderConflict], _ action: @escaping @Sendable (FolderConflict) throws -> Void) {
        let index = remaining.firstIndex { $0.id == conflicts.first?.id } ?? 0
        isWorking = true
        Task {
            let failures = await Task.detached(priority: .userInitiated) {
                conflicts.compactMap { conflict -> String? in
                    do { try action(conflict); return nil } catch { return error.localizedDescription }
                }
            }.value
            if let first = failures.first {
                errorMessage = failures.count == 1 ? first : "\(failures.count) of \(conflicts.count) files were left alone. \(first)"
            }
            await load(preferring: index)
            isWorking = false
            if failures.count < conflicts.count { onChanged() }
        }
    }
}

private struct FolderConflictDetail: View {
    let conflict: FolderConflict
    let isIdentical: Bool
    let copyDevice: String?
    let onKeepCurrent: () -> Void
    let onKeepCopy: () -> Void
    let onKeepBoth: () -> Void
    @State private var text: TextComparison?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(conflict.path).font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("Keep Both", action: onKeepBoth).help("Give the other version a name of its own")
            }
            if isIdentical {
                Label("Both versions have the same content.", systemImage: "equal.circle").foregroundStyle(.secondary)
            } else if let text {
                Label(text.differentLines == 1 ? "1 line differs" : "\(text.differentLines) lines differ", systemImage: "text.magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 12) {
                side(title: "Current version", version: conflict.current, lines: text?.current, tint: .red,
                     keepTitle: conflict.current == nil ? "Keep It Deleted" : "Keep This One", action: onKeepCurrent)
                side(title: copyDevice.map { "Other version, from \($0)" } ?? "Other version", version: conflict.copy,
                     lines: text?.copy, tint: .green, keepTitle: "Keep This One", action: onKeepCopy)
            }
        }
        .padding(16)
        .task {
            let conflict = conflict
            text = await Task.detached(priority: .userInitiated) { TextComparison.make(conflict) }.value
        }
    }

    private func side(
        title: String, version: FolderConflict.Version?, lines: [TextComparison.Line]?, tint: Color,
        keepTitle: String, action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.bold()).lineLimit(1)
            if let version {
                HStack(spacing: 6) {
                    Text(version.modified.formatted(date: .abbreviated, time: .shortened))
                    if isNewer(version) {
                        Text("Newer").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(AppTheme.accent.opacity(0.2), in: Capsule())
                    }
                }
                Text(ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file)).foregroundStyle(.secondary)
            } else {
                Text("This file was deleted.").foregroundStyle(.secondary)
            }
            Group {
                if let lines {
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(lines.indices, id: \.self) { index in
                                HStack(spacing: 8) {
                                    Text(lines[index].number.map(String.init) ?? "")
                                        .foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                                    Text(lines[index].text.isEmpty ? " " : lines[index].text)
                                }
                                    .font(.system(size: 11, design: .monospaced))
                                    .fixedSize()
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(lines[index].isDifferent ? tint.opacity(0.18) : .clear)
                            }
                        }
                    }
                } else if let version {
                    FileThumbnail(url: version.url)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(keepTitle, action: action).buttonStyle(.borderedProminent)
                if let version {
                    Button("Open") { NSWorkspace.shared.open(version.url) }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([version.url]) } label: { Image(systemName: "folder") }
                        .help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func isNewer(_ version: FolderConflict.Version) -> Bool {
        guard let current = conflict.current, current.modified != conflict.copy.modified else { return false }
        return version.modified == max(current.modified, conflict.copy.modified)
    }
}

/// What Finder would show for the file.
private struct FileThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable().scaledToFit().padding(12)
            .frame(maxWidth: 360, maxHeight: 360)
            .accessibilityHidden(true)
            .task {
                let request = QLThumbnailGenerator.Request(
                    fileAt: url, size: CGSize(width: 360, height: 360), scale: 2, representationTypes: .thumbnail
                )
                image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
            }
    }
}
#endif
