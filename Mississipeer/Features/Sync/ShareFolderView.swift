#if os(macOS)
import AppKit
import PeerSyncKit
import SwiftUI

/// What the share sheet shows depends on which side of the share this Mac is.
/// A recipient's record has no enrollment state of its own (`joinShare` saves
/// `acceptsNewRecipients: false`), so source-only status and caveats must not
/// be presented to it as if they described this Mac.
enum ShareFolderPresentation {
    static func title(for share: ManagedShareRecord) -> String {
        share.isRecipient ? "Shared Folder" : "Share Folder"
    }

    static func showsEnrollmentStatus(for share: ManagedShareRecord) -> Bool { !share.isRecipient }

    static func showsReadOnlyCaveat(for share: ManagedShareRecord) -> Bool { !share.isRecipient }

    static func recipientPermission(for share: ManagedShareRecord) -> SharePermission {
        share.acceptedInvite?.permission ?? share.activePermission
    }

    static func recipientSummary(for share: ManagedShareRecord) -> String {
        switch recipientPermission(for: share) {
        case .readWrite:
            "This Mac joined as Read & Write. Changes made here sync back to \(share.sourceName) and the folder's other members."
        case .readOnly:
            "This Mac joined as Read Only. It receives changes from \(share.sourceName); edits made here are not sent back."
        }
    }

    static func recipientControlNote(for share: ManagedShareRecord) -> String {
        "\(share.sourceName) decides who can join and can remove this Mac at any time. To give someone else access, ask \(share.sourceName) for a share key."
    }
}

struct ShareFolderView: View {
    @Environment(\.dismiss) private var dismiss
    let controller: any SyncthingControlling
    @State private var share: ManagedShareRecord
    @State private var selectedPermission: SharePermission = .readOnly
    @State private var showReadWriteWarning = false
    @State private var showRotationWarning = false
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var copiedPermission: SharePermission?

    init(share: ManagedShareRecord, controller: any SyncthingControlling) {
        self.controller = controller
        _share = State(initialValue: share)
        _selectedPermission = State(initialValue: share.activePermission)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ShareFolderPresentation.title(for: share)).font(.largeTitle.bold())
                        Text(share.folderName).font(.title2)
                        Text("Source Mac: \(share.sourceName)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if ShareFolderPresentation.showsEnrollmentStatus(for: share) {
                        StatusChip(
                            text: share.acceptsNewRecipients ? "Accepting new recipients" : "New recipients stopped",
                            symbol: share.acceptsNewRecipients ? "person.badge.plus" : "person.slash",
                            tint: share.acceptsNewRecipients ? .green : .orange
                        )
                    } else {
                        let permission = ShareFolderPresentation.recipientPermission(for: share)
                        StatusChip(
                            text: permission.label,
                            symbol: permission == .readWrite ? "pencil" : "eye",
                            tint: AppTheme.accent
                        )
                    }
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }

                if ShareFolderPresentation.showsReadOnlyCaveat(for: share) {
                    Text("Read Only is enforced by an unmodified Mississipeer recipient configured as Receive Only. Syncthing does not provide a per-peer write ACL, so this is not a cryptographic boundary. A bearer key can also create a new device identity.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                if share.isRecipient {
                    recipientSection
                } else {
                    capabilitySection
                    lifecycleSection
                    enrollmentSection
                }
            }
            .padding(24)
        }
        // A recipient sees two short paragraphs; the source's keys, lifecycle,
        // and enrollment list need the tall sheet.
        .frame(minWidth: share.isRecipient ? 560 : 640, minHeight: share.isRecipient ? 300 : 620)
        .overlay { if isWorking { ProgressView().controlSize(.large) } }
        .disabled(isWorking)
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
            Text("This changes the source folder from Send Only to Send & Receive. Changes and deletions can propagate from any Read & Write recipient. Existing Read Only recipients remain Receive Only, but Syncthing itself cannot cryptographically distinguish their writes.")
        }
        .alert("Rotate all share keys?", isPresented: $showRotationWarning) {
            Button("Rotate Keys", role: .destructive) {
                Task { await perform { share = try await controller.rotateShareKeys(shareID: share.id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Old keys stop working immediately. Existing enrollments remain connected until revoked; distribute the new keys to future recipients.")
        }
        .alert("Share needs attention", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "Unknown error") }
    }

    private var recipientSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ShareFolderPresentation.recipientSummary(for: share))
            Text(ShareFolderPresentation.recipientControlNote(for: share))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .mediaPanel()
    }

    private var capabilitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Share keys").font(.title2.bold())
            Picker("Permission", selection: $selectedPermission) {
                ForEach(SharePermission.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if let invite = share.invite(for: selectedPermission), let URL = try? invite.encodedURL() {
                HStack(alignment: .top, spacing: 16) {
                    QRCodeImage(value: URL.absoluteString, size: 240)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(invite.permission.label).font(.headline)
                        Text("Scan this in Mississipeer on the other device.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(URL.absoluteString).font(.caption2).textSelection(.enabled).lineLimit(4)
                        HStack {
                            Button {
                                copy(URL.absoluteString, for: selectedPermission)
                            } label: {
                                Label(
                                    copiedPermission == selectedPermission ? "Copied" : "Copy \(invite.permission.label) Key",
                                    systemImage: copiedPermission == selectedPermission ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .accessibilityIdentifier("copy-\(selectedPermission.rawValue)-share-key")
                        }
                        if selectedPermission == .readWrite && share.activePermission != .readWrite {
                            Text("This key is inactive until Read & Write is explicitly activated below.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                }
                .mediaPanel()
            }
        }
    }

    private var lifecycleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Lifecycle").font(.title2.bold())
            HStack {
                Label("Source mode: \(share.sourceMode == .sendOnly ? "Send Only" : "Send & Receive")", systemImage: "arrow.triangle.2.circlepath")
                Spacer()
                if share.activePermission == .readOnly {
                    Button("Activate Read & Write", role: .destructive) { showReadWriteWarning = true }
                }
            }
            HStack {
                Text(share.acceptsNewRecipients ? "New recipients can use a current key." : "New recipient enrollment is stopped; existing devices are unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(share.acceptsNewRecipients ? "Stop New Enrollments" : "Allow New Enrollments") {
                    Task { await perform { try await controller.setShareAcceptingNewRecipients(shareID: share.id, accepting: !share.acceptsNewRecipients) } }
                }
                Button("Rotate Keys") { showRotationWarning = true }
            }
        }
        .mediaPanel()
    }

    private var enrollmentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Enrolled destinations").font(.title2.bold())
            if share.enrollments.isEmpty {
                Text("No destinations yet.").foregroundStyle(.secondary)
            }
            ForEach(share.enrollments) { enrollment in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(enrollment.recipientName).font(.headline)
                            Text(enrollment.recipientShortDeviceID)
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                .help("Short device ID")
                        }
                        Text("\(enrollment.intendedPermission.label) · \(enrollment.state.rawValue.capitalized)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Device ID is share-scoped; it is not a Trusted Device.")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if enrollment.state == .active {
                        Button("Revoke", role: .destructive) {
                            Task { await perform { try await controller.revokeShareRecipient(shareID: share.id, enrollmentID: enrollment.id) } }
                        }
                    }
                }
                Divider()
            }
        }
        .mediaPanel()
    }

    private func reload() async {
        if let latest = await controller.listShares().first(where: { $0.id == share.id }) { share = latest }
    }

    private func perform(_ operation: @escaping () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do { try await operation(); await reload() }
        catch { errorMessage = error.localizedDescription }
    }

    private func copy(_ value: String, for permission: SharePermission) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([value as NSString]) else {
            errorMessage = "Mississipeer could not copy the \(permission.label.lowercased()) key."
            return
        }
        copiedPermission = permission
    }
}

struct ShareKeyEntryView: View {
    let controller: any SyncthingControlling
    let initialText: String
    let onValidated: (ShareInvite) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var invite: ShareInvite?
    @State private var errorMessage: String?
    @State private var isShowingScanner = false
    /// The scanned text being checked, so the change it causes keeps the result.
    @State private var checkedText: String?

    init(controller: any SyncthingControlling, initialText: String = "", onValidated: @escaping (ShareInvite) -> Void) {
        self.controller = controller
        self.initialText = initialText
        self.onValidated = onValidated
        _text = State(initialValue: initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Enter a Share Key").font(.title.bold())
            Text("Paste a mississipeer://share link or scan its QR code. Mississipeer validates its signature and capability before asking where to place the files.")
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            if let invite {
                VStack(alignment: .leading, spacing: 6) {
                    Label(invite.folderName, systemImage: "folder.fill")
                    Text("Source Mac: \(invite.sourceName)")
                    Text("Permission: \(invite.permission.label)")
                    Text("Upstream changes and deletions propagate. Choose a dedicated empty destination.")
                        .font(.caption).foregroundStyle(.orange)
                }
                .mediaPanel()
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Button("Scan QR Code…") { isShowingScanner = true }
                Spacer()
                if invite == nil {
                    Button("Validate Key", action: validate)
                        .buttonStyle(.borderedProminent)
                } else if let invite {
                    Button("Choose Destination") { onValidated(invite) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .onChange(of: text) { value in
            guard value != checkedText else { return }
            invite = nil
            errorMessage = nil
        }
        .sheet(isPresented: $isShowingScanner) {
            ShareKeyScannerSheet(onCode: { code in
                isShowingScanner = false
                checkedText = code
                text = code
                validate()
            }, onFailure: { message in
                isShowingScanner = false
                errorMessage = message
            }, onCancel: { isShowingScanner = false })
        }
    }

    private func validate() {
        do {
            invite = try controller.validateShareInvite(text)
            errorMessage = nil
        } catch {
            invite = nil
            errorMessage = error.localizedDescription
        }
    }
}
#endif
