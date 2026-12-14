#if os(iOS)
import AVKit
import SwiftUI
import UIKit

/// Which orientations the app allows right now. Normally what Info.plist
/// lists; the full-screen video player narrows it so a landscape video turns
/// sideways and stays there while the phone is held upright, even with the
/// portrait orientation lock on.
@MainActor
enum InterfaceOrientationLock {
    static var mask: UIInterfaceOrientationMask = defaultMask

    static var defaultMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    /// Allows `mask` and turns the interface to `preferred`.
    static func set(_ mask: UIInterfaceOrientationMask, turningTo preferred: UIInterfaceOrientationMask) {
        self.mask = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        // Fails harmlessly where the scene cannot turn, such as an iPad in
        // Split View or Stage Manager.
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: preferred)) { _ in }
    }

    static func restore() {
        guard mask != defaultMask else { return }
        set(defaultMask, turningTo: UIDevice.current.userInterfaceIdiom == .pad ? defaultMask : .portrait)
    }

    /// Full-screen views showing now. UIKit removes and re-adds a presented
    /// hierarchy while the interface turns, so a disappearance only counts once
    /// nothing has reappeared shortly after. This also catches a cover SwiftUI
    /// removes without calling `onDismiss`, as when the queue moves on to audio
    /// and the inline video view goes away.
    private static var visibleFullScreenViews = 0

    static func fullScreenAppeared() {
        visibleFullScreenViews += 1
    }

    static func fullScreenDisappeared() {
        visibleFullScreenViews = max(0, visibleFullScreenViews - 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if visibleFullScreenViews == 0 { restore() }
        }
    }
}

final class MississipeerAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { InterfaceOrientationLock.mask }
    }
}

/// Full-screen video. A landscape video opens turned sideways; the rotate
/// button switches between landscape and portrait, and the other button leaves
/// full screen and turns the interface back upright. Playback, position and
/// picture in picture carry on with the same player.
///
/// The orientation choice lives with the presenting view: UIKit removes and
/// re-adds this view's hierarchy each time the interface turns, so SwiftUI
/// calls `onAppear`/`onDisappear` mid-rotation. Here `onAppear` only re-applies
/// the current choice, and turning upright on leaving full screen happens in
/// the presenter's `onDismiss`.
struct VideoFullScreenView: View {
    let player: AVPlayer
    @Binding var isLandscape: Bool
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.ignoresSafeArea()
            NativeVideoView(player: player, turnsSidewaysInFullScreen: false)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                sideButton(isLandscape ? "Turn Upright" : "Turn Sideways", systemImage: "rotate.right") {
                    isLandscape.toggle()
                    applyOrientation()
                }
                sideButton("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
                    onClose()
                }
            }
            .padding(.leading, 12)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            InterfaceOrientationLock.fullScreenAppeared()
            applyOrientation()
            // The first request can arrive while the cover is still being
            // presented and UIKit still asks the view below; ask again once it
            // is up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { applyOrientation() }
        }
        .onDisappear { InterfaceOrientationLock.fullScreenDisappeared() }
    }

    private func applyOrientation() {
        if isLandscape {
            InterfaceOrientationLock.set(.landscape, turningTo: .landscapeRight)
        } else {
            InterfaceOrientationLock.set(.portrait, turningTo: .portrait)
        }
    }

    /// Wider than tall, or not known yet (most videos are landscape).
    static func isLandscapeVideo(_ player: AVPlayer) -> Bool {
        guard let size = player.currentItem?.presentationSize, size.width > 0, size.height > 0 else { return true }
        return size.width >= size.height
    }

    private func sideButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.45), in: Circle())
        }
        .accessibilityLabel(title)
    }
}
#endif
