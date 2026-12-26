import PeerSyncKit
import SwiftUI
import UniformTypeIdentifiers

/// Folders to put in one export file (DEC-0051).
struct FolderExportRequest: Identifiable {
    let id = UUID()
    var name: String
    var folders: [SyncFolder]

    /// Every folder of the group, whatever the list is searched or filtered for.
    /// A nil group is No Group; folders only on other devices have no key here.
    init?(group: SyncFolderGroup?, snapshot: SyncSnapshot) {
        let known = Set(snapshot.folderGroups.map(\.id))
        self.init(name: group?.name ?? "Folders", folders: snapshot.folders.filter { folder in
            folder.groupID.flatMap { known.contains($0) ? $0 : nil } == group?.id
        })
    }

    init?(name: String, folders: [SyncFolder]) {
        let folders = folders.filter { !$0.isRemoteOnly && !$0.isLocalOnly }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !folders.isEmpty else { return nil }
        self.name = name
        self.folders = folders
    }
}

/// An export file that was opened, dropped or chosen.
struct FolderFileRequest: Identifiable {
    let id = UUID()
    var url: URL
}

struct FolderExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.mississipeerFolders]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// The export and import sheets, the same on Mac, iPhone and iPad.
struct FolderFileSheets: ViewModifier {
    @ObservedObject var viewModel: SyncViewModel
    let controller: any SyncthingControlling
    @Binding var export: FolderExportRequest?
    @Binding var opened: FolderFileRequest?
    @Binding var isChoosingFile: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $export) { request in
                FolderExportView(request: request, controller: controller, onExport: { try await viewModel.export($0, permission: $1, password: $2) }) { export = nil }
            }
            .sheet(item: $opened) { request in
                FolderFileImportView(
                    request: request, synced: viewModel.snapshot.folders,
                    onImport: { await viewModel.importFolders($0, progress: $1) }, onClose: { opened = nil }
                )
            }
            .background {
                // Of its own: one view can present only one file importer.
                Color.clear.fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.mississipeerFolders]) { result in
                    switch result {
                    case let .success(url): opened = FolderFileRequest(url: url)
                    case .failure: viewModel.errorMessage = FolderExportError.cannotRead.errorDescription
                    }
                }
            }
    }
}

/// The frame both sheets share: title, form, and the two buttons where each
/// platform has them.
private struct FolderFileSheetFrame<Content: View>: View {
    let title: String
    var cancelTitle: String? = "Cancel"
    let confirmTitle: String
    let canConfirm: Bool
    let isBusy: Bool
    var note: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title2.bold()).lineLimit(1).padding([.horizontal, .top], 24)
            Form { content }.formStyle(.grouped)
            HStack {
                if isBusy { ProgressView().controlSize(.small) }
                if let note { Text(note).foregroundStyle(.secondary).monospacedDigit() }
                Spacer()
                if let cancelTitle {
                    Button(cancelTitle, role: .cancel, action: onCancel).keyboardShortcut(.cancelAction).disabled(isBusy)
                }
                Button(confirmTitle, action: onConfirm).keyboardShortcut(.defaultAction).disabled(!canConfirm || isBusy)
            }
            .padding([.horizontal, .bottom], 24)
        }
        .frame(width: 580, height: 620)
        .interactiveDismissDisabled(isBusy)
        #else
        NavigationStack {
            Form {
                content
                if isBusy {
                    HStack {
                        ProgressView()
                        if let note { Text(note).foregroundStyle(.secondary).monospacedDigit() }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let cancelTitle {
                    ToolbarItem(placement: .cancellationAction) { Button(cancelTitle, action: onCancel).disabled(isBusy) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: onConfirm).disabled(!canConfirm || isBusy)
                }
            }
        }
        .interactiveDismissDisabled(isBusy)
        #endif
    }
}

private extension Text {
    /// Mac forms center a footer that is one line long.
    func formFooter() -> some View {
        multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Export

struct FolderExportView: View {
    let request: FolderExportRequest
    let controller: any SyncthingControlling
    let onExport: (_ request: FolderExportRequest, _ permission: SharePermission, _ password: String) async throws -> SyncViewModel.ExportedFolders
    let onClose: () -> Void

    @State private var shares: [ManagedShareRecord]?
    @State private var excluded = Set<UUID>()
    @State private var permission = SharePermission.readWrite
    @State private var usesPassword = false
    @State private var password = ""
    @State private var isExporting = false
    @State private var error: String?
    @State private var exported: SyncViewModel.ExportedFolders?
    @State private var isSaving = false
    @State private var savedName: String?

    init(
        request: FolderExportRequest, controller: any SyncthingControlling,
        shares: [ManagedShareRecord]? = nil, exported: SyncViewModel.ExportedFolders? = nil,
        onExport: @escaping (_ request: FolderExportRequest, _ permission: SharePermission, _ password: String) async throws -> SyncViewModel.ExportedFolders,
        onClose: @escaping () -> Void
    ) {
        self.request = request
        self.controller = controller
        self.onExport = onExport
        self.onClose = onClose
        _shares = State(initialValue: shares)
        _exported = State(initialValue: exported)
    }

    private func problem(_ folder: SyncFolder) -> String? {
        FolderExportFile.problem(mode: folder.mode, share: shares?.first { $0.folderRecordID == folder.id })
    }

    private var chosen: [SyncFolder] {
        guard shares != nil else { return [] }
        return request.folders.filter { problem($0) == nil && !excluded.contains($0.id) }
    }

    var body: some View {
        Group {
            if let exported { finished(exported) } else { choices }
        }
        .task { if shares == nil { shares = await controller.listShares() } }
        .fileExporter(
            isPresented: $isSaving, document: exported.map { FolderExportDocument(data: $0.data) },
            contentType: .mississipeerFolders, defaultFilename: FolderExportFile.fileName(for: request.name)
        ) { result in
            switch result {
            case let .success(url): savedName = url.lastPathComponent
            case .failure: error = "The file could not be saved."
            }
        }
        .onDisappear { exported?.removeTemporaryFile() }
    }

    private var choices: some View {
        FolderFileSheetFrame(
            title: "Export \(request.name)",
            confirmTitle: "Export",
            canConfirm: !chosen.isEmpty && (!usesPassword || !password.isEmpty),
            isBusy: isExporting,
            onCancel: onClose,
            onConfirm: export
        ) {
            Section {
                Picker("The other device can", selection: $permission) {
                    Text("Read & Write").tag(SharePermission.readWrite)
                    Text("Read Only").tag(SharePermission.readOnly)
                }
                Toggle("Protect with a password", isOn: $usesPassword)
                if usesPassword { SecureField("Password", text: $password) }
            } footer: {
                Text(footer).formFooter()
            }
            Section("Folders (\(chosen.count) selected)") {
                ForEach(request.folders) { folder in
                    let problem = problem(folder)
                    Toggle(isOn: Binding(
                        get: { problem == nil && !excluded.contains(folder.id) },
                        set: { if $0 { excluded.remove(folder.id) } else { excluded.insert(folder.id) } }
                    )) {
                        FolderFileRow(name: folder.name, detail: nil, problem: problem)
                    }
                    .disabled(problem != nil)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
    }

    private var footer: String {
        var text = "Anyone with the file can join these folders until you turn off Allow New Devices or rotate their keys. Send it only to people you trust."
        if permission == .readWrite {
            text = "Changes and deletions travel in both directions."
                + (chosen.contains { $0.mode == .sendOnly } ? " Folders that are Send Only here become Two-Way." : "") + " " + text
        }
        return text
    }

    private func finished(_ exported: SyncViewModel.ExportedFolders) -> some View {
        FolderFileSheetFrame(
            title: "\(request.name) is ready", cancelTitle: nil, confirmTitle: "Done", canConfirm: true, isBusy: false,
            onCancel: onClose, onConfirm: onClose
        ) {
            Section {
                LabeledContent("Folders", value: exported.count.formatted())
                LabeledContent("Works until", value: exported.expiresAt.formatted(date: .abbreviated, time: .omitted))
                Button(savedName == nil ? "Save File…" : "Save Another Copy…") { isSaving = true }
                if let url = exported.temporaryURL {
                    ShareLink(item: url) { Text("Send with AirDrop or an App…") }
                }
                if let savedName { Text("Saved as \(savedName).").foregroundStyle(.secondary) }
            } footer: {
                Text("Open the file on the other device. Keep Mississipeer open on this one until the folders have joined.").formFooter()
            }
            if !exported.skipped.isEmpty {
                Section("Not in the file") {
                    ForEach(exported.skipped, id: \.self) { FolderFileRow(name: $0.name, detail: nil, problem: $0.message) }
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
    }

    private func export() {
        isExporting = true
        error = nil
        var chosenRequest = request
        chosenRequest.folders = chosen
        Task {
            do {
                exported = try await onExport(chosenRequest, permission, usesPassword ? password : "")
                password = ""
                #if os(macOS)
                isSaving = true
                #endif
            } catch {
                self.error = (error as? FolderExportError)?.errorDescription ?? FolderExportError.failed.errorDescription
            }
            isExporting = false
        }
    }
}

private struct FolderFileRow: View {
    let name: String
    var detail: String?
    var problem: String?

    var body: some View {
        #if os(macOS)
        HStack {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(problem ?? detail ?? "").foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        #else
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
            if let text = problem ?? detail { Text(text).font(.caption).foregroundStyle(.secondary) }
        }
        #endif
    }
}

// MARK: Import

struct FolderFileImportView: View {
    let request: FolderFileRequest
    let synced: [SyncFolder]
    let onImport: (_ joins: [FolderImportJoin], _ progress: @escaping @Sendable (Int) -> Void) async -> Void
    let onClose: () -> Void

    @State private var name = ""
    @State private var items: [FolderImportItem]?
    @State private var unusable = 0
    @State private var locked: LockedFolderExport?
    @State private var password = ""
    @State private var excluded = Set<String>()
    @State private var downloadsEverything: Bool
    @State private var error: String?
    @State private var isUnlocking = false
    @State private var isImporting = false
    @State private var finishedCount = 0
    /// Fixed when the import starts: the rows change to Already synced meanwhile.
    @State private var importCount = 0
    #if os(macOS)
    @State private var parent: URL?
    @State private var plans: [String: FolderAcceptPlan] = [:]
    @State private var isChoosingParent = false
    #endif

    init(
        request: FolderFileRequest, synced: [SyncFolder], file: FolderExportFile? = nil, parent: URL? = nil,
        onImport: @escaping (_ joins: [FolderImportJoin], _ progress: @escaping @Sendable (Int) -> Void) async -> Void,
        onClose: @escaping () -> Void
    ) {
        self.request = request
        self.synced = synced
        self.onImport = onImport
        self.onClose = onClose
        #if os(macOS)
        _downloadsEverything = State(initialValue: true)
        _parent = State(initialValue: parent)
        #else
        // A phone rarely has room for everything.
        _downloadsEverything = State(initialValue: false)
        #endif
        if let file {
            let readable = file.readableFolders()
            _name = State(initialValue: file.name)
            _items = State(initialValue: readable.items)
            _unusable = State(initialValue: readable.unusable)
        }
    }

    private func problem(_ item: FolderImportItem) -> String? {
        if synced.contains(where: { $0.syncthingFolderID == item.id && !$0.isRemoteOnly }) { return "Already synced" }
        #if os(macOS)
        return plans[item.id]?.problem
        #else
        return nil
        #endif
    }

    private var chosen: [FolderImportItem] {
        (items ?? []).filter { problem($0) == nil && !excluded.contains($0.id) }
    }

    private var addCount: Int { isImporting ? importCount : chosen.count }

    private var hasDestination: Bool {
        #if os(macOS)
        parent != nil && chosen.allSatisfy { plans[$0.id] != nil }
        #else
        true
        #endif
    }

    var body: some View {
        Group {
            if items == nil, locked != nil { unlockForm } else { importForm }
        }
        .task { await read() }
        #if os(macOS)
        .task(id: parent) { await plan() }
        .fileImporter(isPresented: $isChoosingParent, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { parent = url }
        }
        #endif
    }

    private var unlockForm: some View {
        FolderFileSheetFrame(
            title: "Enter the password", confirmTitle: "Open", canConfirm: !password.isEmpty, isBusy: isUnlocking,
            onCancel: onClose, onConfirm: unlock
        ) {
            Section {
                SecureField("Password", text: $password).onSubmit { if !password.isEmpty, !isUnlocking { unlock() } }
            } footer: {
                Text(error ?? "This export file is protected with a password.").formFooter()
                    .foregroundStyle(error == nil ? Color.secondary : Color.red)
            }
        }
    }

    private var importForm: some View {
        FolderFileSheetFrame(
            title: name.isEmpty ? "Import Folders" : "Import \(name)",
            confirmTitle: addCount == 1 ? "Add 1 Folder" : "Add \(addCount) Folders",
            canConfirm: !chosen.isEmpty && hasDestination,
            isBusy: isImporting,
            note: isImporting ? "\(finishedCount) of \(importCount)" : nil,
            onCancel: onClose,
            onConfirm: startImport
        ) {
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if let items {
                destinationSection
                Section {
                    ForEach(items) { item in
                        let problem = problem(item)
                        Toggle(isOn: Binding(
                            get: { problem == nil && !excluded.contains(item.id) },
                            set: { if $0 { excluded.remove(item.id) } else { excluded.insert(item.id) } }
                        )) {
                            FolderFileRow(name: item.name, detail: detail(item), problem: problem)
                        }
                        .disabled(problem != nil || isImporting)
                    }
                } header: {
                    Text(items.first.map { "From \($0.invite.sourceName) (\(chosen.count) selected)" } ?? "Folders")
                } footer: {
                    Text(footer).formFooter()
                }
            } else if error == nil {
                ProgressView("Opening the file")
            }
        }
    }

    private func detail(_ item: FolderImportItem) -> String? {
        #if os(macOS)
        guard let plan = plans[item.id] else { return nil }
        return plan.hasExistingFiles ? "Uses the copy already here" : "New folder"
        #else
        return nil
        #endif
    }

    @ViewBuilder private var destinationSection: some View {
        Section {
            #if os(macOS)
            LabeledContent("Put them in") {
                HStack {
                    if let parent { Text(parent.lastPathComponent).lineLimit(1).truncationMode(.middle).help(parent.path) }
                    Button(parent == nil ? "Choose Folder…" : "Change…") { isChoosingParent = true }
                }
            }
            #endif
            Picker("Download", selection: $downloadsEverything) {
                Text("Everything").tag(true)
                Text("Only what I choose").tag(false)
            }
        } footer: {
            #if os(macOS)
            Text(parent == nil
                 ? "Choose the folder that will hold them all. Copies that are already in it are used."
                 : downloadsEverything ? "" : "You choose files later, in each folder. Folders that use a copy already here sync completely.").formFooter()
            #else
            Text(downloadsEverything
                 ? "Make sure this device has room for all of them. They are kept in Mississipeer's folder in the Files app."
                 : "The folders are added empty. Open one to download files. They are kept in Mississipeer's folder in the Files app.").formFooter()
            #endif
        }
        .disabled(isImporting)
    }

    private var footer: String {
        var lines: [String] = []
        #if os(macOS)
        if chosen.contains(where: { plans[$0.id]?.hasExistingFiles == true }) {
            lines.append("Matching files are not downloaded again. If a file differs, both versions are kept.")
        }
        #endif
        if chosen.contains(where: { $0.invite.permission == .readWrite }) {
            lines.append("Changes and deletions travel in both directions, and files that are only here are sent to the other devices.")
        }
        if unusable > 0 {
            lines.append(unusable == 1 ? "1 folder is not listed because its key has expired or is damaged. Export again."
                         : "\(unusable) folders are not listed because their keys have expired or are damaged. Export again.")
        }
        return lines.joined(separator: " ")
    }

    private func read() async {
        guard items == nil, locked == nil else { return }
        let url = request.url
        do {
            switch try await Task.detached(priority: .userInitiated, operation: {
                try FolderExportFile.open(FolderExportFile.read(url))
            }).value {
            case let .ready(file): show(file)
            case let .locked(locked): self.locked = locked
            }
        } catch {
            self.error = Self.message(error)
        }
    }

    private func unlock() {
        guard let locked else { return }
        isUnlocking = true
        error = nil
        let password = password
        Task {
            do {
                show(try await Task.detached(priority: .userInitiated) { try locked.unlock(password: password) }.value)
                self.password = ""
            } catch {
                self.error = Self.message(error)
            }
            isUnlocking = false
        }
    }

    private func show(_ file: FolderExportFile) {
        let readable = file.readableFolders()
        name = file.name
        unusable = readable.unusable
        items = readable.items
        if readable.items.isEmpty { error = "The keys in this file have expired or are damaged. Export the folders again." }
        #if os(macOS)
        // The destination can only have been given up front.
        if parent != nil { Task { await plan() } }
        #endif
    }

    private static func message(_ error: Error) -> String? {
        (error as? FolderExportError)?.errorDescription ?? FolderExportError.cannotRead.errorDescription
    }

    #if os(macOS)
    private func plan() async {
        // Never the places found for the folder chosen before.
        plans = [:]
        guard let parent, let items else { return }
        // An imported folder finds its place as an offered one does (DEC-0048).
        let folders = items.map {
            PendingFolder(syncthingFolderID: $0.id, name: $0.name, offeredBySyncthingDeviceID: $0.invite.sourceSyncthingDeviceID)
        }
        let taken = synced.compactMap(\.localURL)
        let found = await Task.detached(priority: .userInitiated) {
            FolderAcceptPlan.plans(for: folders, in: parent, synced: taken)
        }.value
        guard parent == self.parent else { return }
        plans = Dictionary(found.map { ($0.folder.syncthingFolderID, $0) }, uniquingKeysWith: { first, _ in first })
    }
    #endif

    private func startImport() {
        let joins = chosen.map { item in
            #if os(macOS)
            FolderImportJoin(
                item: item, destination: plans[item.id]?.destination,
                usesExistingFiles: plans[item.id]?.hasExistingFiles == true, downloadsEverything: downloadsEverything
            )
            #else
            FolderImportJoin(item: item, destination: nil, downloadsEverything: downloadsEverything)
            #endif
        }
        importCount = joins.count
        finishedCount = 0
        isImporting = true
        Task {
            await onImport(joins) { count in Task { @MainActor in finishedCount = count } }
            onClose()
        }
    }
}
