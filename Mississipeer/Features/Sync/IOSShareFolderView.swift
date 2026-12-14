#if os(iOS)
import PeerSyncKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Names and optionally fills a new folder on this iPhone or iPad (DEC-0029).
struct IOSCreateShareView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var source: URL?
    @State private var isPicking = false
    private let onCreate: (String, URL?) -> Void

    init(onCreate: @escaping (String, URL?) -> Void) {
        self.onCreate = onCreate
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Folder name", text: $name)
                        .accessibilityIdentifier("new-share-folder-name")
                } footer: {
                    Text("A new folder is created in Mississipeer's folder in the Files app, and is included in iCloud Backup if that is on.")
                }
                Section {
                    Button {
                        isPicking = true
                    } label: {
                        Label(source == nil ? "Copy a Folder from Files" : "Copying \(source?.lastPathComponent ?? "")", systemImage: "doc.on.doc")
                    }
                    if source != nil {
                        Button("Start Empty Instead", role: .destructive) { source = nil }
                    }
                } footer: {
                    Text("Files are copied. The original folder stays where it is and is not synced. You can also add files later using the Files app.")
                }
            }
            .navigationTitle("Share a Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { onCreate(trimmedName, source) }
                        .disabled(trimmedName.isEmpty)
                        .accessibilityIdentifier("create-share-folder")
                }
            }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
                guard case let .success(picked) = result else { return }
                source = picked
                if trimmedName.isEmpty { name = picked.lastPathComponent }
            }
        }
    }
}

/// The share sheet on iPhone and iPad. A source sees its keys, lifecycle and
/// recipients; a recipient sees only what it joined. The source's rules are the
/// same as on Mac, and this sheet states what being a phone adds: nothing happens
/// on this device while Mississipeer is closed.
struct IOSShareFolderView: View {
    @Environment(\.dismiss) private var dismiss
    private let controller: any SyncthingControlling
    @State private var share: ManagedShareRecord
    @State private var selectedPermission: SharePermission = .readOnly
    @State private var showReadWriteWarning = false
    @State private var showRotationWarning = false
    @State private var enrollmentToRevoke: ShareEnrollment?
    @State private var copiedPermission: SharePermission?
    @State private var errorMessage: String?
    @State private var isWorking = false

    init(share: ManagedShareRecord, controller: any SyncthingControlling) {
        self.controller = controller
        _share = State(initialValue: share)
    }

    private var deviceKind: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    var body: some View {
        NavigationStack {
            Form {
                if share.isRecipient {
                    recipientSections
                } else {
                    availabilitySection
                    keySection
                    lifecycleSection
                    recipientsSection
                }
            }
            .navigationTitle(share.folderName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .disabled(isWorking)
            .overlay { if isWorking { ProgressView() } }
            .task {
                await reload()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    await reload()
                }
            }
            .alert("Enable Read & Write?", isPresented: $showReadWriteWarning) {
                Button("Enable Read & Write", role: .destructive) {
                    Task { await perform { try await controller.activateReadWriteShare(shareID: share.id) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Changes and deletions from any Read & Write device will reach this \(deviceKind). Read Only devices stay Receive Only, but Syncthing cannot cryptographically tell their writes apart.")
            }
            .alert("Rotate all share keys?", isPresented: $showRotationWarning) {
                Button("Rotate Keys", role: .destructive) {
                    Task { await perform { share = try await controller.rotateShareKeys(shareID: share.id) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Old keys stop working immediately. Devices that already joined stay connected until you remove them.")
            }
            .alert("Remove this device?", isPresented: Binding(
                get: { enrollmentToRevoke != nil }, set: { if !$0 { enrollmentToRevoke = nil } }
            )) {
                Button("Remove Device", role: .destructive) {
                    guard let enrollment = enrollmentToRevoke else { return }
                    enrollmentToRevoke = nil
                    Task {
                        await perform {
                            try await controller.revokeShareRecipient(shareID: share.id, enrollmentID: enrollment.id)
                        }
                    }
                }
                Button("Cancel", role: .cancel) { enrollmentToRevoke = nil }
            } message: {
                Text("It stops receiving this folder. Files already on it stay there, and it is not told that it was removed.")
            }
            .alert("Share needs attention", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Unknown error")
            }
        }
    }

    @ViewBuilder private var recipientSections: some View {
        let permission = share.acceptedInvite?.permission ?? share.activePermission
        Section {
            LabeledContent("From", value: share.sourceName)
            LabeledContent("Access", value: permission.label)
        } footer: {
            Text(permission == .readWrite
                 ? "Changes made here sync back to \(share.sourceName) and the folder's other devices."
                 : "This device receives changes from \(share.sourceName). Edits made here are not sent back.")
        }
        Section {
            Text("Files transfer only while Mississipeer is open here and on another device that has this folder. \(share.sourceName) decides who can join. To give someone else access, ask \(share.sourceName) for a key.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var availabilitySection: some View {
        Section {
            Label {
                Text("New devices can join only while Mississipeer is open on this \(deviceKind). Files transfer only while it is open on both devices.")
            } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            .font(.callout)
        }
    }

    private var keySection: some View {
        Section {
            Picker("Access", selection: $selectedPermission) {
                ForEach(SharePermission.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if let invite = share.invite(for: selectedPermission), let URL = try? invite.encodedURL() {
                VStack(spacing: 8) {
                    QRCodeImage(value: URL.absoluteString)
                    Text("Scan this in Mississipeer on the other device.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                Button {
                    UIPasteboard.general.string = URL.absoluteString
                    copiedPermission = selectedPermission
                } label: {
                    Label(
                        copiedPermission == selectedPermission ? "Copied" : "Copy \(invite.permission.label) Key",
                        systemImage: copiedPermission == selectedPermission ? "checkmark" : "doc.on.doc"
                    )
                }
                .accessibilityIdentifier("copy-\(selectedPermission.rawValue)-share-key")
                ShareLink(item: URL) {
                    Label("Send \(invite.permission.label) Key", systemImage: "square.and.arrow.up")
                }
                if selectedPermission == .readWrite, share.activePermission != .readWrite {
                    Text("This key does not work until you enable Read & Write below.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Share key")
        } footer: {
            Text("Anyone who has a key can join until you stop new devices or rotate keys. Send it only to people you trust. Read Only is enforced by Mississipeer on the other device and is not a cryptographic boundary.")
        }
    }

    private var lifecycleSection: some View {
        Section {
            if share.activePermission == .readOnly {
                Button("Enable Read & Write…", role: .destructive) { showReadWriteWarning = true }
            }
            Toggle("Allow New Devices", isOn: Binding(
                get: { share.acceptsNewRecipients },
                set: { accepting in
                    Task {
                        await perform {
                            try await controller.setShareAcceptingNewRecipients(shareID: share.id, accepting: accepting)
                        }
                    }
                }
            ))
            Button("Rotate Keys…") { showRotationWarning = true }
        } footer: {
            Text(share.sourceMode == .sendOnly
                 ? "This \(deviceKind) sends changes and does not accept any back."
                 : "Changes travel both ways, including deletions.")
        }
    }

    private var recipientsSection: some View {
        Section("Devices") {
            if share.enrollments.isEmpty {
                Text("No devices have joined yet.").foregroundStyle(.secondary)
            }
            ForEach(share.enrollments) { enrollment in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(enrollment.recipientName) · \(enrollment.recipientShortDeviceID)")
                        Text("\(enrollment.intendedPermission.label) · \(enrollment.state.rawValue.capitalized)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if enrollment.state == .active {
                        Button("Remove", role: .destructive) { enrollmentToRevoke = enrollment }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func reload() async {
        if let latest = await controller.listShares().first(where: { $0.id == share.id }) { share = latest }
    }

    private func perform(_ operation: @escaping () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await operation()
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
#endif
