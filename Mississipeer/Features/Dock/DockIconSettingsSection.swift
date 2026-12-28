#if os(macOS)
import SwiftUI

struct DockIconSettingsSection: View {
    @ObservedObject private var controller = DockIconController.shared

    var body: some View {
        Section("Dock Icon") {
            Picker("Dock icon", selection: $controller.mode) {
                ForEach(DockIconMode.allCases) { Text($0.label).tag($0) }
            }
            if controller.mode != .normal {
                HStack(spacing: 14) {
                    ForEach(Self.examples, id: \.name) { example in
                        VStack(spacing: 4) {
                            Canvas { context, size in
                                context.withCGContext { cgContext in
                                    // AppKit drawing counts y from the bottom.
                                    cgContext.translateBy(x: 0, y: size.height)
                                    cgContext.scaleBy(x: 1, y: -1)
                                    NSGraphicsContext.saveGraphicsState()
                                    NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: false)
                                    DockIconArtwork.draw(
                                        DockIconFrame(status: example.status, history: nil),
                                        in: NSRect(origin: .zero, size: size)
                                    )
                                    NSGraphicsContext.restoreGraphicsState()
                                }
                            }
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                            Text(example.name).font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }

    private static let examples: [(name: String, status: DockIconStatus)] = [
        ("Up to date", .upToDate),
        ("Syncing", .syncing(progress: 0.6)),
        ("Paused or offline", .waiting("")),
        ("Problem", .problem(""))
    ]

    private var caption: String {
        switch controller.mode {
        case .normal: "The Dock icon can show the sync state, and a graph of transfer speeds."
        case .status: "A folder on a drive or card that is not plugged in is not a problem. The normal icon comes back when you quit."
        case .activity: "The graph shows the last minute: downloads in blue above the line, uploads in purple below it. Right-click the icon for the speeds. The normal icon comes back when you quit."
        }
    }
}
#endif
