import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: Self { self }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

enum AppTheme {
    static let accent = Color(red: 0.10, green: 0.52, blue: 0.72)
    static let deepWater = Color(red: 0.035, green: 0.12, blue: 0.18)
    static let darkPanel = Color(red: 0.055, green: 0.16, blue: 0.23)
    static let darkPanelBorder = Color.white.opacity(0.14)
    static let river = LinearGradient(
        colors: [Color(red: 0.04, green: 0.23, blue: 0.34), Color(red: 0.08, green: 0.48, blue: 0.62)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct RiverBackdrop: View {
    var body: some View {
        ZStack {
            AppTheme.deepWater
            Circle()
                .fill(AppTheme.accent.opacity(0.28))
                .frame(width: 420, height: 420)
                .blur(radius: 90)
                .offset(x: 180, y: -220)
            Circle()
                .fill(Color.indigo.opacity(0.2))
                .frame(width: 360, height: 360)
                .blur(radius: 100)
                .offset(x: -190, y: 260)
        }
        .ignoresSafeArea()
    }
}

struct StatusChip: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .green

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

struct SectionHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold())
            Spacer()
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct MediaCard: View {
    let item: MediaItem
    var width: CGFloat = 230

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    colors: [color.opacity(0.92), AppTheme.deepWater],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: item.mediaKind.symbolName)
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    StatusChip(
                        text: item.source == .demo ? "Unavailable example" : item.availability.label,
                        symbol: item.source == .demo ? "exclamationmark.triangle.fill" : item.availability.symbolName,
                        tint: mediaAvailabilityTint(item)
                    )
                    Spacer()
                }
                .padding(10)
            }
            .frame(height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            Text(item.title).font(.headline).lineLimit(1)
            Text("\(MediaFormatting.duration(item.duration)) • \(MediaFormatting.byteFormatter.string(fromByteCount: item.fileSize))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(item.source == .demo ? "Unavailable example · add a local library to play" : item.availability.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.accent)
        }
        .frame(width: width, alignment: .leading)
    }

    private func mediaAvailabilityTint(_ item: MediaItem) -> Color {
        if item.source == .demo { return .orange }
        switch item.availability {
        case .onThisDevice: return .mint
        case .availableFromTrustedDevices: return .cyan
        case .noSource: return .orange
        }
    }

    private var color: Color {
        switch item.mediaKind {
        case .movie: .indigo
        case .music: .blue
        case .djSet: .purple
        case .course: .orange
        case .familyVideo: .teal
        case .image: .pink
        case .pdf: .orange
        case .model: .indigo
        case .document: .gray
        }
    }
}

extension View {
    func mediaPanel(prominent: Bool = false) -> some View {
        padding(18)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(AppTheme.darkPanel)
                } else {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.regularMaterial)
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(prominent ? AppTheme.darkPanelBorder : Color.primary.opacity(0.08), lineWidth: 1)
            }
    }
}
