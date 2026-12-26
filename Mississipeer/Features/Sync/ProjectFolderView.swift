#if os(macOS)
import AppKit
import SwiftUI

/// Settings for a folder of work in progress (DEC-0040): what it skips, and the
/// setup that makes agents hold it while they work.
struct ProjectFolderView: View {
    let folder: SyncFolder
    let loadHistory: () async -> [GitHistoryStatus]
    /// Return what to tell the owner, or nil when it worked.
    let onSaveHistory: () async -> String?
    let onRestoreHistory: (_ repository: String) async -> String?
    let onSave: (ProjectFolderSettings?) async -> Void
    let onClose: () -> Void

    @State private var isProject: Bool
    @State private var settings: ProjectFolderSettings
    @State private var suggestions: [ProjectFolderRules.Suggestion]?
    @State private var showsAllSuggestions = false
    @State private var history: [GitHistoryStatus] = []
    @State private var isHistoryBusy = false
    @State private var historyMessage: String?
    @State private var isSaving = false
    @State private var setupMessage: String?

    init(folder: SyncFolder, suggestions: [ProjectFolderRules.Suggestion]? = nil,
         loadHistory: @escaping () async -> [GitHistoryStatus] = { [] },
         onSaveHistory: @escaping () async -> String? = { nil },
         onRestoreHistory: @escaping (_ repository: String) async -> String? = { _ in nil },
         onSave: @escaping (ProjectFolderSettings?) async -> Void, onClose: @escaping () -> Void) {
        self.folder = folder
        self.loadHistory = loadHistory
        self.onSaveHistory = onSaveHistory
        self.onRestoreHistory = onRestoreHistory
        self.onSave = onSave
        self.onClose = onClose
        _isProject = State(initialValue: folder.project != nil)
        _settings = State(initialValue: folder.project ?? ProjectFolderSettings())
        _suggestions = State(initialValue: suggestions)
    }

    private var edited: ProjectFolderSettings? { isProject ? settings : nil }

    /// Suggestions plus anything already skipped, so a choice stays visible
    /// after the item itself is gone.
    /// Largest first, as the suggestions come.
    private var skippable: [ProjectFolderRules.Suggestion] {
        let suggested = suggestions ?? [], known = Set(suggested.map(\.path))
        return suggested + settings.skippedPaths.filter { !known.contains($0) }.sorted().map { .init(path: $0) }
    }

    private static let shortListCount = 12

    /// Starting to sync what was skipped can meet older copies elsewhere.
    private var syncsMoreThanBefore: Bool {
        guard let saved = folder.project else { return false }
        guard let edited else { return true }
        return (edited.includesGit && !saved.includesGit)
            || !Set(saved.skippedPaths).isSubset(of: edited.skippedPaths)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Project settings for \(folder.name)").font(.title2.bold()).padding([.horizontal, .top], 24)
            Form {
                Section {
                    Toggle("This is a project folder", isOn: $isProject)
                } footer: {
                    Text("Changes are sent after the folder has been quiet for 2 minutes, and files that can be made again are skipped.")
                        .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                }
                if isProject {
                    Section("What to skip") {
                        LabeledContent("Always skipped") {
                            Text("Packages, caches, build data and other files that can be made again, such as node_modules, .build, DerivedData and .venv")
                                .multilineTextAlignment(.trailing)
                                .help((ProjectFolderRules.generatedNames + ProjectFolderRules.generatedPaths + ProjectFolderRules.generatedGlobs).joined(separator: ", "))
                        }
                        Toggle(isOn: Binding(get: { !settings.includesGit }, set: { settings.includesGit = !$0 })) {
                            Text("Skip Git data (.git)")
                            Text("Other devices get the files without the history. Syncing Git data while Git is in use can damage the repository.")
                        }
                        if suggestions == nil {
                            ProgressView("Looking for more to skip").controlSize(.small)
                        }
                        ForEach(showsAllSuggestions ? skippable : Array(skippable.prefix(Self.shortListCount))) { item in
                            Toggle(isOn: Binding(
                                get: { settings.skippedPaths.contains(item.path) },
                                set: { skip in
                                    settings.skippedPaths.removeAll { $0 == item.path }
                                    if skip { settings.skippedPaths.append(item.path); settings.skippedPaths.sort() }
                                }
                            )) {
                                Text("Skip \(item.path)")
                                if let detail = Self.detail(item) { Text(detail) }
                            }
                        }
                        if !showsAllSuggestions, skippable.count > Self.shortListCount {
                            Button("Show \(skippable.count - Self.shortListCount) More") { showsAllSuggestions = true }.buttonStyle(.link)
                        }
                    }
                    if !settings.includesGit { historySection }
                    Section {
                        LabeledContent("Claude Code") {
                            Button("Copy Hooks") { copyHooks() }
                        }
                        LabeledContent("Other agents") {
                            Button("Add \(AgentSetupGuide.instructionsFileName)") { addInstructions() }
                        }
                        if let setupMessage { Text(setupMessage).foregroundStyle(.secondary) }
                    } header: {
                        Text("Wait for agents")
                    } footer: {
                        Text("An agent that follows this setup holds the folder while it works. Nothing is sent or received until it finishes.")
                        .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                    }
                }
            }
            .formStyle(.grouped)
            if syncsMoreThanBefore {
                Label("Items that were skipped start syncing. If another device has an older copy, you may get two versions.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .padding(.horizontal, 24).padding(.bottom, 8)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button("Save") {
                    isSaving = true
                    Task { await onSave(edited); onClose() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || edited == folder.project)
            }
            .padding([.horizontal, .bottom], 24)
        }
        .frame(width: 560, height: isProject ? 700 : 260)
        .task { history = await loadHistory() }
        .task {
            guard suggestions == nil, let root = folder.localURL else { return }
            suggestions = await Task.detached(priority: .userInitiated) { ProjectFolderRules.measuredSuggestions(in: root) }.value
        }
    }

    private static func detail(_ item: ProjectFolderRules.Suggestion) -> String? {
        guard item.files > 0 else { return item.caution?.label }
        let size = ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)
        let files = item.files == 1 ? "1 file" : "\(item.files.formatted()) files"
        return (["\(size), \(files)"] + (item.caution.map { [$0.label] } ?? [])).joined(separator: " · ")
    }

    // MARK: Git history (DEC-0049)

    /// Copies are made only from what is saved, not from what is being edited.
    private var isSavingHistory: Bool {
        folder.project?.savesGitHistory == true && folder.project?.includesGit == false && folder.mode != .receiveOnly
    }

    private var historySection: some View {
        Section {
            if folder.mode != .receiveOnly {
                Toggle(isOn: Binding(
                    get: { settings.savesGitHistory == true }, set: { settings.savesGitHistory = $0 }
                )) {
                    Text("Save Git history in this folder")
                    Text("Your other devices get a safe copy of your commits while Mississipeer is open.")
                }
            }
            ForEach(history) { item in
                LabeledContent {
                    if !item.isHere, item.newestCopyAt != nil {
                        Button("Restore") { runHistory { await onRestoreHistory(item.repository) } }
                            .disabled(folder.project == nil || folder.project?.includesGit == true)
                    }
                } label: {
                    Text(item.title(in: folder.name))
                    Text(Self.detail(item))
                }
            }
            if isSavingHistory {
                Button("Save Now") { runHistory(onSaveHistory) }
            }
            if isHistoryBusy { ProgressView("Working on the Git history").controlSize(.small) }
            if let historyMessage { Text(historyMessage).foregroundStyle(.secondary) }
        } header: {
            Text("Git history")
        } footer: {
            Text("Restore brings back the Git data and leaves your files as they are. Changes you have not committed, and all but the newest stash, are not part of the history.")
                .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
        }
        .disabled(isHistoryBusy)
    }

    private static func detail(_ item: GitHistoryStatus) -> String {
        func date(_ value: Date) -> String { value.formatted(date: .abbreviated, time: .shortened) }
        if let savedAt = item.savedAt { return "Last change saved \(date(savedAt))" }
        if let newest = item.newestCopyAt { return "Saved by another device \(date(newest))" }
        return "Not saved yet"
    }

    private func runHistory(_ action: @escaping () async -> String?) {
        isHistoryBusy = true
        historyMessage = nil
        Task {
            historyMessage = await action() ?? "Done."
            history = await loadHistory()
            isHistoryBusy = false
        }
    }

    private var ctl: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mississipeerctl").path
    }

    private func copyHooks() {
        guard let text = try? AgentSetupGuide.claudeCodeSettings(ctl: ctl) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        setupMessage = "Copied. Add it to ~/.claude/settings.json. It works for every folder Mississipeer syncs."
    }

    private func addInstructions() {
        guard let root = folder.localURL else { return }
        let file = root.appendingPathComponent(AgentSetupGuide.instructionsFileName)
        do {
            // Never replaces a file that is already there.
            try Data(AgentSetupGuide.instructions(ctl: ctl).utf8).write(to: file, options: .withoutOverwriting)
            setupMessage = "Added. Mention it in the project's AGENTS.md so agents read it."
        } catch CocoaError.fileWriteFileExists {
            setupMessage = "This folder already has \(AgentSetupGuide.instructionsFileName). It was not changed."
        } catch {
            setupMessage = "\(AgentSetupGuide.instructionsFileName) could not be added. Check that this folder can be changed."
        }
    }
}
#endif
