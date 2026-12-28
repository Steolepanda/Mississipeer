#if os(macOS)
import AppKit
import SwiftUI

enum MenuBarIcon {
    static let defaultsKey = "showsMenuBarIcon"
    /// Hosted unit tests run inside the app.
    static let isAvailable = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil

    static func symbol(_ status: DockIconStatus?) -> String {
        switch status {
        case .upToDate, nil: "water.waves"
        case .syncing: "arrow.triangle.2.circlepath"
        case .waiting: "water.waves.slash"
        case .problem: "exclamationmark.triangle"
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject private var monitor = DockIconController.shared

    var body: some View {
        Image(systemName: MenuBarIcon.symbol(monitor.shownStatus))
            .accessibilityLabel("Mississipeer, \(monitor.shownStatus?.label ?? "starting")")
    }
}

/// The menu bar icon's panel (DEC-0059): state, speeds, Pause All, last files.
/// Private folders never appear in it, also while private mode is unlocked.
struct MenuBarPanel: View {
    static let changeCount = 5

    @ObservedObject private var monitor = DockIconController.shared
    @StateObject private var viewModel: SyncViewModel
    @State private var changes: [SyncChange] = []

    init(container: AppContainer) {
        _viewModel = StateObject(wrappedValue: SyncViewModel(engine: container.alwaysLockedSyncEngine, controller: container.syncthingController))
    }

    var body: some View {
        let snapshot = viewModel.snapshot
        let allPaused = SyncViewModel.isEverythingPaused(snapshot)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(monitor.shownStatus?.label ?? "Starting sync", systemImage: MenuBarIcon.symbol(monitor.shownStatus))
                    .font(.headline).lineLimit(2)
                Spacer()
                Text("↓ \(TransferEstimate.rateText(monitor.shownRate.download))  ↑ \(TransferEstimate.rateText(monitor.shownRate.upload))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(SyncViewModel.statusSummary(for: snapshot)).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await viewModel.setAllPaused(!allPaused) }
            } label: {
                Label(allPaused ? "Resume All" : "Pause All", systemImage: allPaused ? "play.fill" : "pause.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(SyncViewModel.pausableFolders(in: snapshot).isEmpty || viewModel.isWorking)
            Divider()
            HStack {
                Text("Recent Changes").font(.subheadline.bold())
                Spacer()
                Button("Show All") { show(.recentChanges) }.buttonStyle(.link)
            }
            let shown = SyncChange.visible(changes, in: snapshot).prefix(Self.changeCount)
            if shown.isEmpty { Text("No changes yet").font(.callout).foregroundStyle(.secondary) }
            ForEach(shown) { change in
                Button { reveal(change) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: SyncChangeSymbol.name(change)).foregroundStyle(SyncChangeSymbol.tint(change)).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(change.name).lineLimit(1).truncationMode(.middle)
                            Text(change.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(change.kind == .deleted ? change.path : "Reveal in Finder")
            }
            Divider()
            HStack {
                Button("Open Mississipeer") { show(.folders) }
                Spacer()
                Button { show(.settings) } label: { Image(systemName: "gearshape") }
                    .help("Settings").accessibilityLabel("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .help("Quit Mississipeer").accessibilityLabel("Quit Mississipeer")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 320)
        .task { await viewModel.load() }
        .onAppear { monitor.isPanelOpen = true }
        .onDisappear { monitor.isPanelOpen = false }
        .task {
            while !Task.isCancelled {
                changes = await viewModel.recentChanges()
                try? await Task.sleep(for: RecentChangesView.refreshInterval)
            }
        }
    }

    private func reveal(_ change: SyncChange) {
        guard change.kind == .updated,
              let root = viewModel.snapshot.folders.first(where: { $0.syncthingFolderID == change.syncthingFolderID })?.localURL else {
            show(.recentChanges)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(change.path)])
    }

    private func show(_ link: MainWindowLink) {
        // The panel is a window that stays open until it loses the keyboard.
        NSApp.keyWindow?.close()
        link.open()
    }
}

struct MenuBarSettingsSection: View {
    @AppStorage(MenuBarIcon.defaultsKey) private var isShown = true

    var body: some View {
        Section("Menu Bar") {
            Toggle("Show Mississipeer in the menu bar", isOn: $isShown)
        }
    }
}
#endif
