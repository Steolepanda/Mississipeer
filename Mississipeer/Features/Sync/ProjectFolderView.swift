#if os(macOS)
import AppKit
import SwiftUI

/// Settings for a folder of work in progress (DEC-0040): what it skips, and the
/// setup that makes agents hold it while they work.
struct ProjectFolderView: View {
    let folder: SyncFolder
    let onSave: (ProjectFolderSettings?) async -> Void
    let onClose: () -> Void

    @State private var isProject: Bool
    @State private var settings: ProjectFolderSettings
    @State private var suggestions: [String]?
    @State private var isSaving = false
    @State private var setupMessage: String?

    init(folder: SyncFolder, suggestions: [String]? = nil,
         onSave: @escaping (ProjectFolderSettings?) async -> Void, onClose: @escaping () -> Void) {
        self.folder = folder
        self.onSave = onSave
        self.onClose = onClose
        _isProject = State(initialValue: folder.project != nil)
        _settings = State(initialValue: folder.project ?? ProjectFolderSettings())
        _suggestions = State(initialValue: suggestions)
    }

    private var edited: ProjectFolderSettings? { isProject ? settings : nil }

    /// Suggestions plus anything already skipped, so a choice stays visible
    /// after the item itself is gone.
    private var skippable: [String] { Set((suggestions ?? []) + settings.skippedPaths).sorted() }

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
                            Text((ProjectFolderRules.generatedNames + ProjectFolderRules.generatedPaths).joined(separator: ", "))
                                .multilineTextAlignment(.trailing)
                        }
                        Toggle(isOn: Binding(get: { !settings.includesGit }, set: { settings.includesGit = !$0 })) {
                            Text("Skip Git data (.git)")
                            Text("Other devices get the files without the history. Syncing Git data while Git is in use can damage the repository.")
                        }
                        if suggestions == nil {
                            ProgressView("Looking for more to skip").controlSize(.small)
                        }
                        ForEach(skippable, id: \.self) { path in
                            Toggle("Skip \(path)", isOn: Binding(
                                get: { settings.skippedPaths.contains(path) },
                                set: { skip in
                                    settings.skippedPaths.removeAll { $0 == path }
                                    if skip { settings.skippedPaths.append(path); settings.skippedPaths.sort() }
                                }
                            ))
                        }
                    }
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
        .frame(width: 560, height: isProject ? 640 : 260)
        .task {
            guard suggestions == nil, let root = folder.localURL else { return }
            suggestions = await Task.detached(priority: .userInitiated) { ProjectFolderRules.suggestions(in: root) }.value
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
