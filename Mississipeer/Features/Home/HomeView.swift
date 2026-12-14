import SwiftUI

struct HomeView: View {
    @StateObject private var viewModel: HomeViewModel
    let onPlay: (MediaItem) -> Void

    init(
        indexer: any MediaLibraryIndexing,
        devices: any DeviceManaging,
        syncEngine: any SyncEngineProtocol,
        onPlay: @escaping (MediaItem) -> Void
    ) {
        _viewModel = StateObject(wrappedValue: HomeViewModel(indexer: indexer, devices: devices, syncEngine: syncEngine))
        self.onPlay = onPlay
    }

    var body: some View {
        ZStack {
            RiverBackdrop()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    hero
                    mediaRail(title: "Continue Watching", items: viewModel.continueWatching)
                    mediaRail(title: "Recently Added", items: viewModel.recentlyAdded)
                    mediaRail(title: "Downloaded on This Device", items: viewModel.downloaded)
                    hostedDevices
                    syncHealth
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
        }
        .foregroundStyle(.white)
        .navigationTitle("Home")
        .task { await viewModel.load() }
    }

    private var hero: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Label("YOUR PRIVATE LIBRARY", systemImage: "lock.shield.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                Text("Everything you love,\nflowing between your devices.")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("See your catalogue everywhere, while keeping each local copy under your control.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            StatusChip(
                text: viewModel.syncStatus.label,
                symbol: viewModel.syncStatus.symbolName,
                tint: syncTint
            )
        }
        .mediaPanel(prominent: true)
    }

    @ViewBuilder
    private func mediaRail(title: String, items: [MediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: title, subtitle: "\(items.count) items")
            if items.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.title3)
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nothing here yet")
                            .font(.headline)
                        Text("Add media to see it in this section.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .mediaPanel(prominent: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 18) {
                        ForEach(items) { item in
                            Button { onPlay(item) } label: { MediaCard(item: item) }
                                .buttonStyle(.plain)
                                .disabled(item.source == .demo)
                                .opacity(item.source == .demo ? 0.72 : 1)
                                .accessibilityHint(item.source == .demo ? "This example cannot be played. Add a local library to use real media." : "")
                        }
                    }
                }
            }
        }
    }

    private var hostedDevices: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: "Trusted Devices", subtitle: "\(viewModel.devices.filter(\.isOnline).count) online")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 14)], spacing: 14) {
                ForEach(viewModel.devices) { device in
                    HStack(spacing: 12) {
                        Image(systemName: device.isHomeHub ? "macmini.fill" : device.isEncryptedMirror ? "externaldrive.fill" : "iphone")
                            .font(.title2)
                            .frame(width: 42, height: 42)
                            .background(AppTheme.accent.opacity(0.18), in: Circle())
                        VStack(alignment: .leading) {
                            Text(device.name).font(.headline)
                            Text(device.role.rawValue).font(.caption).foregroundStyle(.secondary)
                            Text(device.isOnline ? "Available now" : lastSeenLabel(for: device))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Circle().fill(device.isOnline ? .green : .gray).frame(width: 8, height: 8)
                    }
                    .mediaPanel(prominent: true)
                }
            }
        }
    }

    private var syncHealth: some View {
        HStack(spacing: 16) {
            Image(systemName: viewModel.syncStatus.symbolName)
                .font(.largeTitle)
                .foregroundStyle(syncTint)
            VStack(alignment: .leading, spacing: 4) {
                Text("Library status").font(.headline)
                Text(viewModel.syncStatus.detail)
                    .foregroundStyle(.white.opacity(0.68))
            }
            Spacer()
        }
        .mediaPanel(prominent: true)
    }

    private var syncTint: Color {
        switch viewModel.syncStatus {
        case .ready: .mint
        case .syncing: .cyan
        case .waitingForDevice, .offline: .orange
        case .failed: .red
        }
    }

    private func lastSeenLabel(for device: Device) -> String {
        RelativeDateTimeFormatter().localizedString(for: device.lastSeen, relativeTo: Date())
    }
}
