import SwiftUI

struct DownloadsView: View {
    @StateObject private var viewModel: DownloadsViewModel

    init(manager: any DownloadManaging) {
        _viewModel = StateObject(wrappedValue: DownloadsViewModel(manager: manager))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                header
                downloadSection("Downloading Now", items: viewModel.active)
                downloadSection("Queued", items: viewModel.queued)
                downloadSection("Ready Offline", items: viewModel.completed)
                downloadSection("Needs Attention", items: viewModel.failed)
            }
            .padding(24)
        }
        .navigationTitle("Downloads")
        .task { viewModel.startObserving() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text("Offline Library").font(.largeTitle.bold())
                Text("Keep selected media on this device. Removing a local copy never deletes it from your library.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            StatusChip(text: "\(viewModel.completed.count) ready offline", symbol: "checkmark.circle.fill", tint: .mint)
        }
    }

    @ViewBuilder
    private func downloadSection(_ title: String, items: [DownloadItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: title, subtitle: "\(items.count)")
            if items.isEmpty {
                Text("No \(title.lowercased())").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 70).mediaPanel()
            } else {
                ForEach(items) { downloadRow($0) }
            }
        }
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        HStack(spacing: 14) {
            Image(systemName: item.status.symbolName)
                .font(.title2)
                .foregroundStyle(downloadTint(for: item.status))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(item.title).font(.headline)
                    if item.keepsOffline { StatusChip(text: "Kept offline", symbol: "pin.fill", tint: .blue) }
                }
                if item.status == .downloading || item.status == .paused {
                    ProgressView(value: item.progress)
                }
                Text(statusDescription(for: item))
                    .font(.caption).foregroundStyle(.secondary)
                if let error = item.errorDescription {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            if item.status == .downloading {
                Button("Pause") { Task { await viewModel.pause(item) } }.buttonStyle(.bordered)
                Button(role: .cancel) { Task { await viewModel.cancel(item) } } label: { Image(systemName: "xmark") }
            } else if item.status == .paused {
                Button("Resume") { Task { await viewModel.resume(item) } }.buttonStyle(.bordered)
                Button(role: .cancel) { Task { await viewModel.cancel(item) } } label: { Image(systemName: "xmark") }
            } else if item.status == .completed {
                Button("Remove Local Copy", role: .destructive) { Task { await viewModel.remove(item) } }.buttonStyle(.bordered)
            }
        }
        .mediaPanel()
        .accessibilityElement(children: .contain)
        .accessibilityHint(item.status == .completed ? "Removes only the copy stored on this device." : "")
    }

    private func statusDescription(for item: DownloadItem) -> String {
        let size = MediaFormatting.byteFormatter.string(fromByteCount: item.totalBytes)
        switch item.status {
        case .completed:
            return "\(item.status.label) · \(size)"
        case .failed:
            return "\(item.status.label) · \(size)"
        default:
            return "\(item.status.label) · \(Int(item.progress * 100))% · \(size)"
        }
    }

    private func downloadTint(for status: DownloadStatus) -> Color {
        switch status {
        case .completed: .mint
        case .failed: .orange
        case .paused, .queued: .secondary
        case .downloading: AppTheme.accent
        case .cancelled: .gray
        }
    }
}
