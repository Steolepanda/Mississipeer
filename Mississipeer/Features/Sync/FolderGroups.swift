import SwiftUI

/// Which color groups the Folders list shows (DEC-0042).
enum SyncFolderGroupFilter: Hashable {
    case all
    case ungrouped
    case group(UUID)

    /// A filter on a group that has since been removed shows everything.
    func resolved(in groups: [SyncFolderGroup]) -> Self {
        if case let .group(id) = self, !groups.contains(where: { $0.id == id }) { return .all }
        return self
    }

    func title(in groups: [SyncFolderGroup]) -> String {
        switch self {
        case .all: "All Groups"
        case .ungrouped: "No Group"
        case let .group(id): groups.first { $0.id == id }?.name ?? "All Groups"
        }
    }
}

extension FolderExportRequest {
    /// What the group button's Export item covers.
    init?(filter: SyncFolderGroupFilter, snapshot: SyncSnapshot) {
        switch filter.resolved(in: snapshot.folderGroups) {
        case .all: self.init(name: "Folders", folders: snapshot.folders)
        case .ungrouped: self.init(group: nil, snapshot: snapshot)
        case let .group(id): self.init(group: snapshot.folderGroups.first { $0.id == id }, snapshot: snapshot)
        }
    }
}

/// One heading of the Folders list and the rows under it.
struct SyncFolderSection: Identifiable {
    /// Nil is "No Group", always last.
    var group: SyncFolderGroup?
    var rows: [UnifiedSyncFolderRow]

    var id: String { group?.id.uuidString ?? "none" }
    var title: String { group?.name ?? "No Group" }

    /// Rows under their groups in the owner's group order, keeping the order of
    /// `rows` inside each. Groups with nothing to show have no heading.
    static func sections(
        _ rows: [UnifiedSyncFolderRow],
        groups: [SyncFolderGroup],
        filter: SyncFolderGroupFilter = .all
    ) -> [SyncFolderSection] {
        let known = Set(groups.map(\.id))
        let byGroup = Dictionary(grouping: rows) { row in row.folder.groupID.flatMap { known.contains($0) ? $0 : nil } }
        let sections = groups.map { SyncFolderSection(group: $0, rows: byGroup[$0.id] ?? []) }
            + [SyncFolderSection(group: nil, rows: byGroup[nil] ?? [])]
        let filter = filter.resolved(in: groups)
        return sections.filter { section in
            guard !section.rows.isEmpty else { return false }
            switch filter {
            case .all: return true
            case .ungrouped: return section.group == nil
            case let .group(id): return section.group?.id == id
            }
        }
    }
}

/// The headings folded shut on this device, kept as one preference string.
struct CollapsedFolderGroups: RawRepresentable {
    static let storageKey = "collapsedFolderGroups"
    static let groupingKey = "groupsFoldersByColor"

    private var ids: Set<String> = []

    init() {}
    init(rawValue: String) { ids = Set(rawValue.split(separator: ",").map(String.init)) }
    var rawValue: String { ids.sorted().joined(separator: ",") }

    func contains(_ id: String) -> Bool { ids.contains(id) }
    mutating func toggle(_ id: String) { if ids.remove(id) == nil { ids.insert(id) } }
}

extension SyncFolderGroup {
    var color: Color {
        let value = UInt32(colorHex, radix: 16) ?? 0x8E8E93
        return Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    static func hex(from color: Color) -> String {
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0.56, 0.56, 0.58)
        #if os(macOS)
        if let converted = NSColor(color).usingColorSpace(.sRGB) {
            (red, green, blue) = (converted.redComponent, converted.greenComponent, converted.blueComponent)
        }
        #else
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        #endif
        // A wide-gamut color can fall outside sRGB.
        let bytes = [red, green, blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    /// Menus draw symbols in one color, so the swatch is a finished image.
    var menuSwatch: Image {
        #if os(macOS)
        let fill = NSColor(color)
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return Image(nsImage: image)
        #else
        let symbol = UIImage(systemName: "circle.fill")?.withTintColor(UIColor(color), renderingMode: .alwaysOriginal)
        return Image(uiImage: symbol ?? UIImage())
        #endif
    }
}

/// The "Color Group" submenu of a folder.
struct FolderGroupMenu: View {
    let folder: SyncFolder
    let groups: [SyncFolderGroup]
    let onChoose: (UUID?) -> Void
    let onEdit: () -> Void

    var body: some View {
        Menu("Color Group") {
            Picker("Color Group", selection: Binding(
                get: { groups.contains { $0.id == folder.groupID } ? folder.groupID : nil },
                set: onChoose
            )) {
                Text("No Group").tag(UUID?.none)
                ForEach(groups) { group in
                    Label { Text(group.name) } icon: { group.menuSwatch }.tag(Optional(group.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Edit Groups…", action: onEdit)
        }
    }
}

/// What the list's group button opens: filter, grouping on or off, and editing.
struct FolderGroupFilterItems: View {
    let groups: [SyncFolderGroup]
    @Binding var filter: SyncFolderGroupFilter
    @Binding var isGrouped: Bool
    /// Exports the group shown, or every folder (DEC-0051).
    let onExport: () -> Void
    let onEdit: () -> Void

    var body: some View {
        Picker("Show", selection: Binding(get: { filter.resolved(in: groups) }, set: { filter = $0 })) {
            Text("All Groups").tag(SyncFolderGroupFilter.all)
            ForEach(groups) { group in
                Label { Text(group.name) } icon: { group.menuSwatch }.tag(SyncFolderGroupFilter.group(group.id))
            }
            Text("No Group").tag(SyncFolderGroupFilter.ungrouped)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button(filter.resolved(in: groups) == .all ? "Export All Folders…" : "Export \(filter.title(in: groups))…", action: onExport)
        Divider()
        Toggle("Group by Color", isOn: $isGrouped)
        Button("Edit Groups…", action: onEdit)
    }
}

/// A heading of the grouped list; pressing it folds its folders away.
struct FolderGroupHeading: View {
    let section: SyncFolderSection
    let isCollapsed: Bool
    let onToggle: () -> Void
    let onExport: () -> Void

    private var attentionText: String {
        section.attentionCount == 1 ? "1 needs attention" : "\(section.attentionCount) need attention"
    }

    private var spokenText: String {
        var parts = [section.title, section.rows.count == 1 ? "1 folder" : "\(section.rows.count) folders"]
        if section.syncingCount > 0 { parts.append("\(section.syncingCount) syncing") }
        if section.attentionCount > 0 { parts.append(attentionText) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .foregroundStyle(.secondary)
                Circle()
                    .fill(section.group?.color ?? .clear)
                    .overlay { if section.group == nil { Circle().strokeBorder(.secondary) } }
                    .frame(width: 11, height: 11)
                Text(section.title).fontWeight(.semibold).lineLimit(1)
                Text(section.rows.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if section.syncingCount > 0 {
                    Label("\(section.syncingCount) syncing", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
                }
                if section.attentionCount > 0 {
                    Label(attentionText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Export \(section.title)…", action: onExport) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityAction(.default, onToggle)
        .accessibilityAction(named: "Export \(section.title)", onExport)
    }
}

/// Add, rename, recolor, reorder and remove groups. Nothing changes until Save.
struct FolderGroupsEditor: View {
    /// The saved groups, which another device can add to while this is open.
    let groups: [SyncFolderGroup]
    let onSave: ([SyncFolderGroup]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [SyncFolderGroup]
    @State private var shownIDs: Set<UUID>

    init(groups: [SyncFolderGroup], onSave: @escaping ([SyncFolderGroup]) -> Void) {
        self.groups = groups
        self.onSave = onSave
        _draft = State(initialValue: groups)
        _shownIDs = State(initialValue: Set(groups.map(\.id)))
    }

    private static let footer = "A folder has the same color on every device it is shared with. Removing a group keeps its folders; they move to No Group."

    private var trimmed: [SyncFolderGroup] {
        draft.map { group in
            var group = group
            group.name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return group
        }
    }

    private var canSave: Bool { trimmed.allSatisfy { !$0.name.isEmpty } }

    private func add() {
        draft.append(SyncFolderGroup(id: UUID(), name: "New Group", colorHex: SyncFolderGroup.unusedColorHex(among: draft)))
    }

    private func save() {
        // Never shown here, so not removed here either.
        onSave(trimmed + groups.filter { !shownIDs.contains($0.id) })
        dismiss()
    }

    private func colorBinding(_ group: Binding<SyncFolderGroup>) -> Binding<Color> {
        Binding(
            get: { group.wrappedValue.color },
            set: { group.wrappedValue.colorHex = SyncFolderGroup.hex(from: $0) }
        )
    }

    #if os(macOS)
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Color Groups").font(.title2.bold())
            List {
                ForEach($draft) { $group in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                        ColorPicker("Color of \(group.name)", selection: colorBinding($group), supportsOpacity: false)
                            .labelsHidden()
                        TextField("Name", text: $group.name)
                        Button {
                            draft.removeAll { $0.id == group.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(group.name)")
                        .accessibilityLabel("Remove \(group.name)")
                    }
                    .padding(.vertical, 3)
                }
                .onMove { draft.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(height: 290)
            Text(Self.footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add Group", action: add)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
    #else
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($draft) { $group in
                        HStack(spacing: 12) {
                            ColorPicker("Color of \(group.name)", selection: colorBinding($group), supportsOpacity: false)
                                .labelsHidden()
                            TextField("Name", text: $group.name)
                        }
                    }
                    .onMove { draft.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { draft.remove(atOffsets: $0) }
                    Button("Add Group", action: add)
                } footer: {
                    Text(Self.footer)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Color Groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!canSave) }
            }
        }
    }
    #endif
}
