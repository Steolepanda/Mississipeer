#if os(macOS)
import SwiftUI

/// What was dropped on the window or chosen in the panel.
struct FolderImportRequestItem: Identifiable, Equatable {
    let id = UUID()
    var urls: [URL]
    /// The color heading the folders were dropped on.
    var groupID: UUID?
}

/// Adds several folders at once, into one color group (DEC-0048).
struct FolderImportView: View {
    let request: FolderImportRequestItem
    let synced: [URL]
    let groups: [SyncFolderGroup]
    let devices: [PairedDevice]
    let onAdd: (_ folders: [FolderAddition], _ newGroup: SyncFolderGroup?) async -> Void
    let onClose: () -> Void

    private enum GroupChoice: Hashable { case none, new, existing(UUID) }

    @State private var rows: [FolderImportCandidate]?
    @State private var excluded = Set<URL>()
    @State private var opensContainers = true
    @State private var groupChoice: GroupChoice
    @State private var groupName: String
    @State private var groupColor: String
    @State private var mode: SyncFolderMode = .sendOnly
    @State private var deviceIDs = Set<UUID>()
    @State private var skipsOutput = true
    @State private var isAdding = false

    init(
        request: FolderImportRequestItem, synced: [URL], groups: [SyncFolderGroup], devices: [PairedDevice],
        rows: [FolderImportCandidate]? = nil,
        onAdd: @escaping (_ folders: [FolderAddition], _ newGroup: SyncFolderGroup?) async -> Void, onClose: @escaping () -> Void
    ) {
        self.request = request
        self.synced = synced
        self.groups = groups
        self.devices = devices
        self.onAdd = onAdd
        self.onClose = onClose
        _rows = State(initialValue: rows)
        _groupChoice = State(initialValue: request.groupID.map(GroupChoice.existing) ?? .new)
        // Named after the place the folders come from.
        let source = request.urls.count == 1 ? request.urls.first : request.urls.first?.deletingLastPathComponent()
        _groupName = State(initialValue: source?.lastPathComponent ?? "New Group")
        _groupColor = State(initialValue: SyncFolderGroup.unusedColorHex(among: groups))
    }

    private var chosen: [FolderImportCandidate] {
        (rows ?? []).filter { $0.problem == nil && !excluded.contains($0.url) }
    }
    private var trimmedName: String { groupName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var overlaps: Bool { FolderImportScan.overlaps(chosen.map(\.url)) }
    private var canAdd: Bool {
        !chosen.isEmpty && !isAdding && !overlaps && (groupChoice != .new || !trimmedName.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add Folders").font(.title2.bold()).padding([.horizontal, .top], 24)
            Form {
                Section {
                    if let rows {
                        ForEach(rows) { row($0) }
                        if rows.isEmpty { Text("There are no folders to add.").foregroundStyle(.secondary) }
                    } else {
                        ProgressView("Looking at the folders").controlSize(.small)
                    }
                } header: {
                    Text(rows == nil ? "Folders" : "Folders (\(chosen.count) selected)")
                } footer: {
                    footer
                }
                groupSection
                Section {
                    Picker("Direction", selection: $mode) {
                        ForEach([SyncFolderMode.sendOnly, .sendReceive]) { Text($0.label).tag($0) }
                    }
                    if devices.isEmpty {
                        Text("Pair your other Mac in Settings first, and you can share all of these with it from here.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(devices) { device in
                        Toggle("Share with \(device.name)", isOn: Binding(
                            get: { deviceIDs.contains(device.id) },
                            set: { if $0 { deviceIDs.insert(device.id) } else { deviceIDs.remove(device.id) } }
                        ))
                    }
                    if chosen.contains(where: \.isProject) {
                        Toggle(isOn: $skipsOutput) {
                            Text("Skip build output in projects")
                            Text("Folders such as build, dist and test results. Any that hold a Git repository, app archives, audio or video still sync.")
                        }
                    }
                } footer: {
                    if mode == .sendReceive {
                        Text("Changes and deletions travel in both directions.")
                            .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if isAdding { ProgressView().controlSize(.small) }
                if overlaps { Text("One selected folder is inside another.").foregroundStyle(.orange) }
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction).disabled(isAdding)
                Button(chosen.count == 1 ? "Add 1 Folder" : "Add \(chosen.count) Folders", action: add)
                    .keyboardShortcut(.defaultAction).disabled(!canAdd)
            }
            .padding([.horizontal, .bottom], 24)
        }
        .frame(width: 580, height: 680)
        .interactiveDismissDisabled(isAdding)
        .task(id: opensContainers) { await look() }
    }

    private func look() async {
        guard rows == nil else { return }
        let (urls, synced, opens) = (request.urls, synced, opensContainers)
        rows = await Task.detached(priority: .userInitiated) {
            FolderImportScan.rows(for: urls, synced: synced, opensContainers: opens)
        }.value
    }

    /// Dropped places whose inner folders are listed instead of themselves.
    private var openedPlaces: Bool {
        guard let rows else { return false }
        let dropped = Set(request.urls.map(SyncPathValidator.canonical))
        return rows.contains { !dropped.contains($0.url) }
    }

    @ViewBuilder private var footer: some View {
        if rows != nil, openedPlaces || !opensContainers {
            VStack(alignment: .leading, spacing: 6) {
                Text(opensContainers
                     ? "Each project becomes its own folder, so an agent working in one does not stop the others. Files next to them are not included."
                     : "An agent working anywhere inside stops the whole folder from syncing.")
                    .multilineTextAlignment(.leading)
                Button(opensContainers ? "Keep as One Folder" : "Add Each Project Separately") {
                    rows = nil
                    excluded = []
                    opensContainers.toggle()
                }
                .buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ candidate: FolderImportCandidate) -> some View {
        Toggle(isOn: Binding(
            get: { candidate.problem == nil && !excluded.contains(candidate.url) },
            set: { if $0 { excluded.remove(candidate.url) } else { excluded.insert(candidate.url) } }
        )) {
            HStack(spacing: 8) {
                Image(systemName: candidate.isProject ? "hammer" : "folder").foregroundStyle(.secondary).frame(width: 18)
                    .accessibilityHidden(true)
                Text(candidate.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if !candidate.inner.isEmpty, candidate.problem == nil, opensContainers {
                    Button("Split into \(candidate.inner.count)") { split(candidate) }.buttonStyle(.link)
                        .help("Add each folder inside \(candidate.name) on its own")
                }
                Text(candidate.problem ?? (candidate.isProject ? "Project" : "")).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(candidate.problem != nil)
    }

    private func split(_ candidate: FolderImportCandidate) {
        let synced = synced
        Task {
            let inner = await Task.detached(priority: .userInitiated) {
                FolderImportScan.rows(for: candidate.inner, synced: synced, opensContainers: false)
            }.value
            guard let index = rows?.firstIndex(of: candidate) else { return }
            rows?.replaceSubrange(index...index, with: inner)
        }
    }

    private var groupSection: some View {
        Section("Color group") {
            Picker("Group", selection: $groupChoice) {
                Text("New Group").tag(GroupChoice.new)
                ForEach(groups) { group in
                    Label { Text(group.name) } icon: { group.menuSwatch }.tag(GroupChoice.existing(group.id))
                }
                Text("No Group").tag(GroupChoice.none)
            }
            if groupChoice == .new {
                TextField("Name", text: $groupName)
                GroupColorSwatches(colorHex: $groupColor)
            }
        }
    }

    private func add() {
        isAdding = true
        var newGroup: SyncFolderGroup?
        var groupID: UUID?
        switch groupChoice {
        case .none: break
        case let .existing(id): groupID = id
        case .new:
            newGroup = SyncFolderGroup(id: UUID(), name: String(trimmedName.prefix(100)), colorHex: groupColor)
            groupID = newGroup?.id
        }
        let folders = chosen.map {
            FolderAddition(url: $0.url, mode: mode, groupID: groupID, deviceIDs: Array(deviceIDs), skipsOutput: skipsOutput)
        }
        Task {
            await onAdd(folders, newGroup)
            onClose()
        }
    }
}

/// The ready-made colors as buttons, and any other color.
struct GroupColorSwatches: View {
    @Binding var colorHex: String

    var body: some View {
        LabeledContent("Color") {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 6), count: 8), alignment: .trailing, spacing: 6) {
                ForEach(SyncFolderGroup.defaults) { preset in
                    Button { colorHex = preset.colorHex } label: {
                        Circle().fill(preset.color).frame(width: 20, height: 20)
                            .overlay { if colorHex == preset.colorHex { Circle().strokeBorder(.primary, lineWidth: 2).padding(-3) } }
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                    .accessibilityLabel(preset.name)
                    .accessibilityAddTraits(colorHex == preset.colorHex ? .isSelected : [])
                }
            }
        }
        ColorPicker("Other color", selection: Binding(
            get: { SyncFolderGroup(id: UUID(), name: "", colorHex: colorHex).color },
            set: { colorHex = SyncFolderGroup.hex(from: $0) }
        ), supportsOpacity: false)
    }
}

struct FolderAcceptRequest: Identifiable {
    let id = UUID()
    var folders: [PendingFolder]
    var parent: URL
}

/// Accepts every offered folder into one place, using copies that are already
/// there (DEC-0048).
struct FolderAcceptView: View {
    let request: FolderAcceptRequest
    let synced: [URL]
    let onAccept: ([FolderAcceptance]) async -> Void
    let onClose: () -> Void

    @State private var plans: [FolderAcceptPlan]?
    @State private var excluded = Set<String>()
    @State private var mode: SyncFolderMode = .receiveOnly
    @State private var areProjects = false
    @State private var isAdding = false

    init(
        request: FolderAcceptRequest, synced: [URL], plans: [FolderAcceptPlan]? = nil,
        onAccept: @escaping ([FolderAcceptance]) async -> Void, onClose: @escaping () -> Void
    ) {
        self.request = request
        self.synced = synced
        self.onAccept = onAccept
        self.onClose = onClose
        _plans = State(initialValue: plans)
        _areProjects = State(initialValue: plans?.contains(where: \.isProject) ?? false)
    }

    private var chosen: [FolderAcceptPlan] { (plans ?? []).filter { $0.problem == nil && !excluded.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add to \(request.parent.lastPathComponent)").font(.title2.bold()).padding([.horizontal, .top], 24)
            Form {
                Section {
                    if let plans {
                        ForEach(plans) { plan in
                            Toggle(isOn: Binding(
                                get: { plan.problem == nil && !excluded.contains(plan.id) },
                                set: { if $0 { excluded.remove(plan.id) } else { excluded.insert(plan.id) } }
                            )) {
                                HStack {
                                    Text(plan.folder.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    Text(plan.problem ?? (plan.hasExistingFiles ? "Uses the copy already here" : "New folder"))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox).disabled(plan.problem != nil)
                        }
                    } else {
                        ProgressView("Looking at the folders").controlSize(.small)
                    }
                } header: {
                    Text(plans == nil ? "Folders" : "Folders (\(chosen.count) selected)")
                } footer: {
                    if chosen.contains(where: \.hasExistingFiles) {
                        Text("Matching files are not downloaded again. If a file differs, both versions are kept.")
                            .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                    }
                }
                Section {
                    Picker("Direction", selection: $mode) {
                        ForEach([SyncFolderMode.receiveOnly, .sendReceive]) { Text($0.label).tag($0) }
                    }
                    Toggle(isOn: $areProjects) {
                        Text("These are projects")
                        Text("Git data and files that can be made again are not synced from this Mac either.")
                    }
                } footer: {
                    if mode == .sendReceive {
                        Text("Changes and deletions travel in both directions. Files that are only on this Mac are sent to the others.")
                            .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if isAdding { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction).disabled(isAdding)
                Button(chosen.count == 1 ? "Add 1 Folder" : "Add \(chosen.count) Folders") {
                    isAdding = true
                    let accepted = chosen.map {
                        FolderAcceptance(folder: $0.folder, destination: $0.destination, mode: mode, isProject: areProjects)
                    }
                    Task { await onAccept(accepted); onClose() }
                }
                .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || isAdding)
            }
            .padding([.horizontal, .bottom], 24)
        }
        .frame(width: 580, height: 560)
        .interactiveDismissDisabled(isAdding)
        .task {
            guard plans == nil else { return }
            let (folders, parent, synced) = (request.folders, request.parent, synced)
            let found = await Task.detached(priority: .userInitiated) {
                FolderAcceptPlan.plans(for: folders, in: parent, synced: synced)
            }.value
            areProjects = found.contains(where: \.isProject)
            plans = found
        }
    }
}
#endif
