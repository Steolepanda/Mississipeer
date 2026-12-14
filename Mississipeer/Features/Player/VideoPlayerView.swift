import AVKit
import SwiftUI

struct VideoPlayerView: View {
    @ObservedObject var service: MediaPlayerService
    let item: MediaItem
    #if os(iOS)
    @State private var isFullScreen = false
    @State private var fullScreenLandscape = true
    #endif

    var body: some View {
        #if os(iOS)
        VStack(spacing: 10) {
            video
            if service.hasPlayableItem {
                // Like short-video apps: one tap turns the video sideways to
                // fill the screen, without unlocking portrait orientation.
                Button {
                    fullScreenLandscape = VideoFullScreenView.isLandscapeVideo(service.player)
                    isFullScreen = true
                } label: {
                    Label("Full Screen", systemImage: "rotate.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Turns the video sideways to fill the screen")
            }
        }
        .fullScreenCover(isPresented: $isFullScreen, onDismiss: {
            InterfaceOrientationLock.restore()
        }) {
            VideoFullScreenView(player: service.player, isLandscape: $fullScreenLandscape) { isFullScreen = false }
        }
        #else
        video
        #endif
    }

    private var video: some View {
        Group {
            if service.hasPlayableItem {
                #if os(iOS)
                if isFullScreen {
                    // One video surface at a time; full screen has the player.
                    Color.black
                } else {
                    NativeVideoView(player: service.player)
                }
                #else
                NativeVideoView(player: service.player)
                #endif
            } else if let progress = service.preparationProgress {
                ZStack {
                    Color.black
                    VStack(spacing: 14) {
                        Text("Preparing Video…").font(.headline)
                        ProgressView(value: progress).frame(maxWidth: 260)
                        Text("Copying this file into a format the player accepts. The original is not changed.")
                            .font(.caption).foregroundStyle(.white.opacity(0.7))
                    }
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                }
            } else {
                ZStack {
                    LinearGradient(colors: [.indigo.opacity(0.8), AppTheme.deepWater], startPoint: .topLeading, endPoint: .bottomTrailing)
                    VStack(spacing: 16) {
                        Image(systemName: item.mediaKind.symbolName).font(.system(size: 62, weight: .thin))
                        Text("Player ready").font(.title2.bold())
                        Text(service.playbackError ?? "Choose an available local media file to begin playback.")
                            .font(.callout).foregroundStyle(.white.opacity(0.7))
                    }
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.1)))
    }
}
