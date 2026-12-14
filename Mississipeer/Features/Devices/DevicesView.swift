import Foundation
import SwiftUI

struct DevicesView: View {
    @StateObject private var viewModel: DevicesViewModel
    @State private var deviceToForget: PairedDevice?

    init(engine: any SyncEngineProtocol, controller: any SyncthingControlling) {
        _viewModel = StateObject(wrappedValue: DevicesViewModel(engine: engine, controller: controller))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        #if os(macOS)
                        Text("Your Devices").font(.largeTitle.bold())
                        #endif
                        Text("Trusted devices and the libraries explicitly shared with each one.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusChip(text: "\(viewModel.onlineCount) online", symbol: "network", tint: .green)
                }

                if Self.showsManagementControls { pendingRequests }

                if viewModel.devices.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "macbook.and.iphone").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text("No Paired Devices").font(.title2.bold())
                        Text(emptyDeviceDescription)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 18)], spacing: 18) {
                        ForEach(viewModel.devices) { deviceCard($0) }
                    }
                }

                HStack {
                    Label("Available across \(viewModel.devices.count) trusted device\(viewModel.devices.count == 1 ? "" : "s")", systemImage: "externaldrive.connected.to.line.below")
                    Spacer()
                    Text(MediaFormatting.byteFormatter.string(fromByteCount: viewModel.hostedBytes)).font(.headline)
                }
                .mediaPanel()
            }
            .padding(24)
        }
        .navigationTitle("Devices")
        .task { await viewModel.load() }
        .confirmationDialog("Remove trusted access for \(deviceToForget?.name ?? "device")?", isPresented: Binding(
            get: { deviceToForget != nil }, set: { if !$0 { deviceToForget = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Trusted Access", role: .destructive) {
                guard let device = deviceToForget else { return }
                deviceToForget = nil
                Task { await viewModel.forget(device) }
            }
            Button("Cancel", role: .cancel) { deviceToForget = nil }
        } message: { Text("No media files are deleted. Sharing stops and this device will need approval before it can join again.") }
        .alert("Devices need attention", isPresented: Binding(
            get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } }
        )) { Button("OK") { viewModel.errorMessage = nil } } message: { Text(viewModel.errorMessage ?? "Unknown error") }
    }

    @ViewBuilder private var pendingRequests: some View {
        if !viewModel.snapshot.pendingDevices.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Requests to Review").font(.title2.bold())
                ForEach(viewModel.snapshot.pendingDevices) { device in
                    HStack {
                        Label(device.name, systemImage: "desktopcomputer.and.arrow.down")
                        Spacer()
                        Button("Reject", role: .destructive) { Task { await viewModel.reject(device) } }
                        Button("Accept") { Task { await viewModel.accept(device) } }
                            .buttonStyle(.borderedProminent)
                    }
                    .mediaPanel()
                }
            }
        }
    }

    private func deviceCard(_ device: PairedDevice) -> some View {
        let sharedFolders = viewModel.folders(for: device)
        return VStack(alignment: .leading, spacing: 15) {
            HStack {
                Image(systemName: symbol(for: device)).font(.system(size: 30)).foregroundStyle(AppTheme.accent)
                Spacer()
                StatusChip(text: device.connectionState.label, symbol: device.connectionState == .online ? "circle.fill" : "clock", tint: device.connectionState == .online ? .green : .orange)
            }
            Text(device.name).font(.title2.bold())
            HStack {
                Text(device.role.rawValue).foregroundStyle(.secondary)
                if device.role == .homeHub { Label("Home Hub", systemImage: "house.and.flag.fill").foregroundStyle(.cyan) }
            }
            Text(device.role.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Label(
                    device.connectionState == .online ? device.connectionTransportLabel : lastSeenLabel(for: device),
                    systemImage: device.connectionState == .online ? "network" : "clock"
                )
                if device.hostedBytes > 0 {
                    Text(MediaFormatting.byteFormatter.string(fromByteCount: device.hostedBytes))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Divider()
            if sharedFolders.isEmpty {
                Text("No libraries shared here").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(sharedFolders) { folder in
                    HStack {
                        Label(folder.name, systemImage: folder.isRemoteOnly ? "icloud" : "rectangle.stack")
                        Spacer()
                        Text(folder.isRemoteOnly ? "Available remotely" : folder.health.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if Self.showsManagementControls { managementControls(for: device) }
        }
        .mediaPanel()
    }

    /// DEC-0020: pairing and device controls stay hidden on iPhone and iPad
    /// until the mobile pairing milestone, because the iOS engine cannot act
    /// on them yet. Never present a control that cannot work.
    private static var showsManagementControls: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    @ViewBuilder private func managementControls(for device: PairedDevice) -> some View {
        Menu("Manage Library Access") {
            ForEach(viewModel.snapshot.folders.filter { !$0.isRemoteOnly }) { folder in
                let shared = folder.sharedWithDeviceIDs.contains(device.id)
                Button { Task { await viewModel.setShared(!shared, folder: folder, device: device) } } label: {
                    Label(folder.name, systemImage: shared ? "checkmark" : "circle")
                }
            }
        }
        Button(device.connectionState == .paused ? "Resume Device Transfers" : "Pause Device Transfers") {
            Task { await viewModel.setPaused(device.connectionState != .paused, device: device) }
        }
        .buttonStyle(.borderless)
        .help("Pauses transfers to and from this device. Use a library's own pause button to pause only that library.")
        Button("Remove Trusted Access", role: .destructive) { deviceToForget = device }.buttonStyle(.borderless)
    }

    private func symbol(for device: PairedDevice) -> String {
        switch device.platform {
        case .macOS: return device.role == .homeHub ? "macmini.fill" : "desktopcomputer"
        case .iOS: return "iphone"
        case .iPadOS: return "ipad"
        case .unknown: return "laptopcomputer.and.iphone"
        }
    }

    private func lastSeenLabel(for device: PairedDevice) -> String {
        guard let lastSeen = device.lastSeen else { return "Not seen yet" }
        return "Last seen \(RelativeDateTimeFormatter().localizedString(for: lastSeen, relativeTo: Date()))"
    }

    private var emptyDeviceDescription: String {
#if os(macOS)
        "Use Settings → Trusted Devices or the + button to pair a Mac or accept a nearby device."
#else
        "Pairing a device from iPhone or iPad is not available yet. Devices paired here will appear in this list."
        #endif
    }
}
