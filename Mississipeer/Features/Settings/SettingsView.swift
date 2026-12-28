import PeerSyncKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct SettingsView: View {
    @StateObject private var viewModel: SettingsViewModel
    @State private var diagnosticsExpanded = false
    @State private var diagnosticsCopied = false
    #if os(macOS)
    @State private var isShowingPairing = false
    @EnvironmentObject private var updater: AppUpdater
    #endif
    /// Set by the sidebar + panel to open pairing after switching here.
    @Binding private var pairingRequested: Bool
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    private let syncEngine: any SyncEngineProtocol
    private let controller: any SyncthingControlling
    private let libraryIndexer: any MediaLibraryIndexing
    private let onAddLibrary: () -> Void
    private let onSetup: () -> Void

    init(
        syncEngine: any SyncEngineProtocol,
        controller: any SyncthingControlling,
        gateway: any MediaGatewayProtocol,
        indexer: any MediaLibraryIndexing,
        pairingRequested: Binding<Bool> = .constant(false),
        onAddLibrary: @escaping () -> Void = {},
        onSetup: @escaping () -> Void = {}
    ) {
        _pairingRequested = pairingRequested
        self.controller = controller
        self.syncEngine = syncEngine
        self.libraryIndexer = indexer
        self.onAddLibrary = onAddLibrary
        self.onSetup = onSetup
        _viewModel = StateObject(wrappedValue: SettingsViewModel(
            syncEngine: syncEngine,
            controller: controller,
            gateway: gateway,
            indexer: indexer
        ))
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            #if os(macOS)
            DockIconSettingsSection()
            MenuBarSettingsSection()
            NotificationSettingsSection()
            Section("Old Versions") { OldVersionsSettingsRow(controller: controller) }
            UpdateSettingsSection(updater: updater)
            #endif
            Section("Your Libraries") {
                #if os(macOS)
                Button(action: onAddLibrary) { Label("Add a Folder", systemImage: "folder.badge.plus") }
                Button("Run Library Setup Again", action: onSetup)
                #endif
                LabeledContent("Libraries", value: "\(viewModel.libraries.count)")
                ForEach(viewModel.libraries) { library in
                    LabeledContent(library.name, value: library.source == .demo ? "Preview catalogue" : ApplicationContainerPath.displayLabel(for: library.rootURL) ?? "Unavailable")
                }
                #if os(macOS)
                Text("Each library is a folder registered with sync. Pair a device or share its key to transfer it to another device.")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
            }
            Section("Trusted Devices") {
                LabeledContent("Devices", value: "\(viewModel.snapshot.devices.count)")
                LabeledContent("Online now", value: "\(viewModel.snapshot.devices.filter { $0.connectionState == .online }.count)")
                Text("Only approved devices can receive shared libraries. Removing trusted access does not delete media files.")
                    .font(.caption).foregroundStyle(.secondary)
                NavigationLink {
                    DevicesView(engine: syncEngine, controller: controller)
                } label: {
                    Label("Manage Trusted Devices", systemImage: "person.2.fill")
                }
                #if os(macOS)
                Button {
                    isShowingPairing = true
                } label: {
                    Label("Pair a Trusted Device", systemImage: "qrcode")
                }
                #endif
            }
            #if os(macOS)
            Section("Sync") {
                LabeledContent("Sync engine", value: viewModel.snapshot.serviceState.label)
                Toggle("Keep syncing after Mississipeer quits", isOn: Binding(
                    get: { viewModel.snapshot.backgroundSyncEnabled },
                    set: { value in Task { await viewModel.setBackgroundSync(value) } }
                ))
                Toggle("Make this Mac a Home Hub", isOn: Binding(
                    get: { viewModel.snapshot.isHomeHub },
                    set: { value in Task { await viewModel.setHomeHub(value) } }
                ))
                if viewModel.snapshot.backgroundApprovalRequired {
                    LabeledContent("Login item", value: "Approval required")
                    Button("Open Login Items Settings") { Task { await viewModel.openApprovalSettings() } }
                }
                Text("Sync always runs while Mississipeer is open. Keeping it running after you quit adds a login item, which macOS may ask you to approve. A Home Hub publishes signed library and device status over the mesh. Media is transferred directly between devices when possible.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #else
            Section("Transfers") {
                LabeledContent("Sync engine", value: "Integration in development")
                Text("Embedded engine integration is underway. Library acquisition and trusted-device pairing are not available yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #endif
            Section("Services") {
                    LabeledContent("Library sync") {
                        StatusChip(
                            text: viewModel.snapshot.overallStatus.label,
                            symbol: viewModel.snapshot.overallStatus.symbolName,
                            tint: viewModel.snapshot.serviceState == .running ? .green : .orange
                        )
                    }
                LabeledContent("Media index", value: viewModel.indexStatus)
            }
            Section("Developer Diagnostics") {
                DisclosureGroup("Runtime details", isExpanded: $diagnosticsExpanded) {
                    LabeledContent("Bundle ID", value: "com.steolepanda.mississipeer")
                    if Bundle.main.object(forInfoDictionaryKey: "MississipeerLocalTestBuild") as? Bool == true {
                        LabeledContent("Build channel", value: "Local Test · not for release")
                            .foregroundStyle(.orange)
                    }
                    LabeledContent("Database", value: "SQLite")
                    LabeledContent("Sync controller", value: "Managed Syncthing")
                    LabeledContent("Syncthing", value: viewModel.snapshot.syncthingVersion ?? "Not running")
                    if let id = viewModel.snapshot.localSyncthingDeviceID {
                        LabeledContent("Device ID", value: id).textSelection(.enabled)
                    }
                    ForEach(viewModel.snapshot.devices) { device in
                        LabeledContent("\(device.name) transport", value: device.connectionTransportLabel)
                    }
                    if let error = viewModel.snapshot.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    #if os(macOS)
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(viewModel.diagnosticsReport(), forType: .string)
                        diagnosticsCopied = true
                    } label: {
                        Label("Copy Redacted Diagnostics", systemImage: "doc.on.doc")
                    }
                    .help("Copies sync states and transports without API keys, paths, or full device identifiers.")
                    #else
                    Button {
                        UIPasteboard.general.string = viewModel.diagnosticsReport()
                        diagnosticsCopied = true
                    } label: {
                        Label("Copy Redacted Diagnostics", systemImage: "doc.on.doc")
                    }
                    #endif
                    if diagnosticsCopied {
                        Text("Redacted diagnostics copied.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .task { await viewModel.load() }
        #if os(macOS)
        .onAppear(perform: consumePairingRequest)
        .onChange(of: pairingRequested) { _ in consumePairingRequest() }
        .sheet(isPresented: $isShowingPairing) {
            TrustedDevicePairingView(
                engine: syncEngine,
                controller: controller,
                indexer: libraryIndexer
            )
        }
        #endif
        .alert("Settings could not be updated", isPresented: Binding(
            get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } }
        )) { Button("OK") { viewModel.errorMessage = nil } } message: { Text(viewModel.errorMessage ?? "Unknown error") }
    }

    #if os(macOS)
    private func consumePairingRequest() {
        guard pairingRequested else { return }
        pairingRequested = false
        isShowingPairing = true
    }
    #endif
}

#if os(macOS)
private struct TrustedDevicePairingView: View {
    @StateObject private var viewModel: SyncViewModel
    private let controller: any SyncthingControlling
    @Environment(\.dismiss) private var dismiss
    @State private var pairingText = ""
    @State private var isShowingScanner = false
    @State private var pairingSucceeded = false
    @State private var codeCopied = false

    init(engine: any SyncEngineProtocol, controller: any SyncthingControlling, indexer: any MediaLibraryIndexing) {
        self.controller = controller
        _viewModel = StateObject(wrappedValue: SyncViewModel(engine: engine, controller: controller, indexer: indexer))
    }

    var body: some View {
        VStack(spacing: 18) {
            Text("Pair a Trusted Device").font(.title.bold())
            Text("Scan this code on another Mac, or paste a code received from it. The device needs approval before it can access shared folders.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let URL = viewModel.pairingURL {
                QRCodeImage(value: URL.absoluteString, size: 240)
                Text(URL.absoluteString).font(.caption2).lineLimit(2).textSelection(.enabled)
                Button(codeCopied ? "Copied" : "Copy Pairing Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(URL.absoluteString, forType: .string)
                    codeCopied = true
                }
            } else {
                ProgressView("Preparing identity…")
            }
            HStack {
                TextField("Paste a Mississipeer pairing code", text: $pairingText)
                    .textFieldStyle(.roundedBorder)
                Button("Add Device") { pair(pairingText) }
                    .disabled(viewModel.isWorking || pairingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Scan") { isShowingScanner = true }
            }
            if let error = viewModel.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            if viewModel.isWorking { ProgressView("Pairing device…") }
            if pairingSucceeded { Label("Device paired. Choose which folders to share from Folders.", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            HStack { Spacer(); Button("Done") { dismiss() } }
        }
        .padding(28)
        .frame(width: 560)
        .task {
            await viewModel.load()
            await viewModel.preparePairingCode()
        }
        .sheet(isPresented: $isShowingScanner) {
            VStack(spacing: 16) {
                QRCodeScannerView(onCode: { value in
                    pairingText = value
                    isShowingScanner = false
                    pair(value)
                }, onFailure: { message in
                    isShowingScanner = false
                    viewModel.errorMessage = message
                })
                .frame(minWidth: 520, minHeight: 360)
                Button("Cancel") { isShowingScanner = false }
            }
            .padding()
        }
    }

    private func pair(_ value: String) {
        pairingSucceeded = false
        Task {
            await viewModel.pair(from: value)
            pairingSucceeded = viewModel.errorMessage == nil
            if pairingSucceeded { pairingText = "" }
        }
    }
}
#endif
