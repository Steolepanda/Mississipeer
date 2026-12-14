import QuickLook
import SwiftUI

struct ImageSlideshowView: View {
    @Environment(\.scenePhase) private var scenePhase
    let url: URL
    let title: String
    let canNavigate: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    @State private var isPlaying = false
    private var isSVG: Bool { MediaFormatRegistry.standard.viewer(for: url, kind: .image) == .svg }
    @State private var fullScreenURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            if isSVG {
                SVGPreviewView(url: url)
                    .frame(minHeight: 420)
            } else {
                #if os(iOS)
                LocalImageView(url: url)
                    .frame(minHeight: 320)
                #else
                DocumentPreviewView(url: url)
                    .frame(minHeight: 320)
                #endif
            }
            HStack(spacing: 22) {
                Button(action: onPrevious) {
                    Label("Previous image", systemImage: "backward.end.fill")
                }
                .disabled(!canNavigate)
                Button { isPlaying.toggle() } label: {
                    Label(isPlaying ? "Pause slideshow" : "Start slideshow",
                          systemImage: isPlaying ? "pause.fill" : "play.fill")
                }
                .disabled(!canNavigate)
                Button(action: onNext) {
                    Label("Next image", systemImage: "forward.end.fill")
                }
                .disabled(!canNavigate)
                #if os(iOS)
                // Full screen hands the file to Quick Look; SVGs stay in the sandboxed view (DEC-0028).
                if !isSVG {
                    Button { isPlaying = false; fullScreenURL = url } label: {
                        Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }
                #endif
            }
            #if os(iOS)
            .labelStyle(.iconOnly)
            #endif
            .buttonStyle(.bordered)
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Image slideshow. \(title)")
        #if os(macOS)
        .onChange(of: scenePhase) { phase in
            stopWhenInactive(phase)
        }
        #else
        .onChange(of: scenePhase) { _, phase in
            stopWhenInactive(phase)
        }
        #endif
        .onDisappear { isPlaying = false }
        #if os(iOS)
        .quickLookPreview($fullScreenURL)
        #endif
        .task(id: isPlaying) {
            guard isPlaying else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: ImageSlideshowPolicy.advanceIntervalNanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                onNext()
            }
        }
    }

    private func stopWhenInactive(_ phase: ScenePhase) {
            if !ImageSlideshowPolicy.shouldRun(sceneIsActive: phase == .active) {
                isPlaying = false
            }
    }
}
