import AVKit
import SwiftUI
#if os(macOS)
import QuickLookUI
#else
import ImageIO
import QuickLook
#endif

#if os(macOS)
struct NativeVideoView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}
struct AirPlayRouteView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = player
        view.setAccessibilityLabel("AirPlay output")
        return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) { view.player = player }
}
struct DocumentPreviewView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) != url as NSURL { view.previewItem = url as NSURL }
    }
}
#else
struct NativeVideoView: UIViewControllerRepresentable {
    let player: AVPlayer
    /// The player's own full-screen button turns a landscape video sideways on
    /// iPhone, even with the portrait orientation lock on, like the Full
    /// Screen button under it (DEC-0044). Off inside that full-screen view,
    /// which has already turned.
    var turnsSidewaysInFullScreen = true

    func makeCoordinator() -> FullScreenOrientationCoordinator { FullScreenOrientationCoordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let view = AVPlayerViewController()
        view.player = player
        view.delegate = context.coordinator
        context.coordinator.isEnabled = turnsSidewaysInFullScreen
        view.allowsPictureInPicturePlayback = true
        // Leaving the app while a video plays carries on in picture in picture.
        view.canStartPictureInPictureAutomaticallyFromInline = true
        // MediaPlayerService owns MPNowPlayingInfoCenter and the remote
        // commands; a second writer would overwrite its title, rate, and
        // queue-aware next/previous state on the Lock Screen.
        view.updatesNowPlayingInfoCenter = false
        return view
    }
    func updateUIViewController(_ view: AVPlayerViewController, context: Context) {
        view.player = player
        context.coordinator.isEnabled = turnsSidewaysInFullScreen
    }
}

/// Turns the interface sideways while AVKit's own full screen shows a landscape
/// video, and upright again when it closes.
@MainActor
final class FullScreenOrientationCoordinator: NSObject, AVPlayerViewControllerDelegate {
    var isEnabled = true
    private var didTurn = false

    nonisolated func playerViewController(
        _ playerViewController: AVPlayerViewController,
        willBeginFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
        MainActor.assumeIsolated {
            guard isEnabled, UIDevice.current.userInterfaceIdiom == .phone,
                  let player = playerViewController.player,
                  VideoFullScreenView.isLandscapeVideo(player) else { return }
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                MainActor.assumeIsolated {
                    guard let self, !context.isCancelled else { return }
                    self.didTurn = true
                    InterfaceOrientationLock.set(.landscape, turningTo: .landscapeRight)
                }
            }
        }
    }

    nonisolated func playerViewController(
        _ playerViewController: AVPlayerViewController,
        willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
        MainActor.assumeIsolated {
            guard didTurn else { return }
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                MainActor.assumeIsolated {
                    guard let self, !context.isCancelled else { return }
                    self.didTurn = false
                    InterfaceOrientationLock.restore()
                }
            }
        }
    }
}
struct AirPlayRouteView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.accessibilityLabel = "AirPlay output"
        view.prioritizesVideoDevices = true
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
struct DocumentPreviewView: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let view = QLPreviewController()
        view.dataSource = context.coordinator
        return view
    }
    func updateUIViewController(_ view: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            view.reloadData()
        }
    }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}

/// Shows a local image inline without nesting a zoomable Quick Look scroll
/// view inside the player's ScrollView. The image is decoded off the main
/// actor into a bounded thumbnail; full-screen zoom uses Quick Look instead.
struct LocalImageView: View {
    nonisolated static let maximumPixelSize = 2_048
    let url: URL
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if failed {
                Label("This image could not be displayed.", systemImage: "photo.badge.exclamationmark")
                    .foregroundStyle(.white.opacity(0.8))
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            let url = url
            let decoded = await Task.detached(priority: .userInitiated) {
                Self.decode(url)
            }.value
            guard !Task.isCancelled else { return }
            image = decoded
            failed = decoded == nil
        }
    }

    nonisolated static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// On iPhone and iPad a document opens in full-screen Quick Look; this card
/// stays in the player so it can be reopened.
struct DocumentLaunchCard: View {
    let title: String
    let onOpen: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.richtext").font(.system(size: 48, weight: .thin))
            Text(title).font(.headline).multilineTextAlignment(.center).lineLimit(3)
            Button(action: onOpen) { Label("Open Document", systemImage: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 220)
        .mediaPanel()
    }
}
#endif
