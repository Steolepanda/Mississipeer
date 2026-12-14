import SwiftUI

/// The audio card sizes itself to its content rather than to a fixed aspect
/// ratio, so long titles and metadata are never clipped on a compact iPhone.
struct MusicPlayerView: View {
    let item: MediaItem
    var artwork: CGImage? = nil

    var body: some View {
        VStack(spacing: 14) {
            cover
            VStack(spacing: 4) {
                Text(item.title)
                    .font(.title2.bold())
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                if let artist = item.artist { Text(artist).font(.headline).lineLimit(2) }
                if let album = item.albumTitle {
                    Text(album).font(.callout).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                }
            }
            .multilineTextAlignment(.center)
            Text(item.relativePath)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [.purple.opacity(0.85), .blue.opacity(0.72), AppTheme.deepWater], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var cover: some View {
        if let artwork {
            Image(decorative: artwork, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 260, maxHeight: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(radius: 12)
        } else {
            ZStack {
                Circle().fill(.white.opacity(0.08))
                Image(systemName: item.mediaKind == .djSet ? "waveform.circle.fill" : "music.note.list")
                    .font(.system(size: 56, weight: .thin))
            }
            .frame(width: 140, height: 140)
        }
    }
}
