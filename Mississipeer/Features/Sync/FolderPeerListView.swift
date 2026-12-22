import SwiftUI

/// The devices a folder is shared with and what each is doing: sending files,
/// synced, or offline. Opened from the folder's peer count.
///
/// Read again each time the coordinator publishes a snapshot, so it follows the
/// folder list without a timer of its own.
struct FolderPeerListView: View {
    @ObservedObject var viewModel: SyncViewModel
    var folderID: UUID
    var onClose: (() -> Void)?

    @State private var peers: [FolderPeerStatus]?

    private var folder: SyncFolder? { viewModel.snapshot.folders.first { $0.id == folderID } }

    var body: some View {
        content
            .task(id: viewModel.snapshot.updatedAt) {
                guard let folder else { peers = []; return }
                peers = await viewModel.peers(of: folder)
            }
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            header
            Divider()
            columnHeaders
            Divider()
            list
        }
        .frame(minWidth: 520, idealWidth: 600, minHeight: 320, idealHeight: 420)
        #else
        list
            .navigationTitle("Peers")
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    #if os(macOS)
    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "folder.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
            Divider().frame(height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("Peer list – \(folder?.name ?? "Folder")").font(.headline)
                if let path = folder?.localURL?.path {
                    Text(path).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            Button { onClose?() } label: { Image(systemName: "xmark").font(.title3) }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Close")
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var columnHeaders: some View {
        HStack(spacing: 0) {
            Text("Activity").frame(width: Self.activityWidth, alignment: .leading)
            Divider().frame(height: 14).padding(.trailing, 10)
            Text("Peer").frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    private static let activityWidth: CGFloat = 230
    #endif

    @ViewBuilder private var list: some View {
        if let peers {
            if peers.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.2.slash").font(.largeTitle).foregroundStyle(.secondary)
                    Text(viewModel.snapshot.serviceState == .running
                         ? "This folder is not shared with another device yet."
                         : "Sync is not running.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(peers) { peer in row(peer) }
                #if os(macOS)
                    .listStyle(.plain)
                #endif
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ peer: FolderPeerStatus) -> some View {
        let dimmed = !peer.activity.isConnected
        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: peer.activity.symbol)
                    .font(.title3)
                    .foregroundStyle(Self.tint(peer.activity))
                    .frame(width: 24)
                Text(peer.activity.label)
            }
            #if os(macOS)
            .frame(width: Self.activityWidth, alignment: .leading)
            .padding(.trailing, 11)
            #else
            .frame(minWidth: 130, alignment: .leading)
            #endif
            Text(peer.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let transport = peer.transport {
                Image(systemName: transport.symbol)
                    .foregroundStyle(.secondary)
                    .help(PeerTransportBadge.text(for: [transport]))
                    .accessibilityLabel(PeerTransportBadge.text(for: [transport]))
            }
        }
        .foregroundStyle(dimmed ? Color.secondary : Color.primary)
        .padding(.vertical, 6)
        .help(Self.help(peer))
        .accessibilityElement(children: .combine)
    }

    private static func tint(_ activity: FolderPeerStatus.Activity) -> Color {
        switch activity {
        case .sending, .synced: .green
        case .notSharing: .orange
        case .paused, .offline: .secondary
        }
    }

    private static func help(_ peer: FolderPeerStatus) -> String {
        switch peer.activity {
        case let .sending(_, bytes) where bytes > 0:
            "\(peer.name) still needs \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) from this folder"
        case .notSharing:
            "\(peer.name) is connected but has not added this folder"
        default:
            "\(peer.activity.label) \(peer.name)"
        }
    }
}
