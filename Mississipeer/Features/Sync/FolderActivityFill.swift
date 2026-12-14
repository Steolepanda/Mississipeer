import SwiftUI

/// The folder row as a progress bar (DEC-0038): a tint grows across the row
/// with a known fraction (indexing, downloading), and a band sweeps across it
/// when no total is known (other devices' file lists arriving). A thin line
/// along the bottom keeps it visible on a selected or highlighted row. With
/// Reduce Motion the band is replaced by a steady tint.
struct FolderActivityFill: View {
    let activity: SyncFolderActivity
    var tint: Color = .accentColor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            if let fraction = activity.fraction {
                ZStack(alignment: .bottomLeading) {
                    Rectangle()
                        .fill(tint.opacity(0.14))
                        .frame(width: width * fraction)
                    Rectangle()
                        .fill(tint.opacity(0.8))
                        .frame(width: width * fraction, height: 2)
                }
                .frame(maxHeight: .infinity, alignment: .bottomLeading)
                .animation(.easeOut(duration: 0.35), value: fraction)
            } else if activity.isActive {
                if reduceMotion {
                    Rectangle().fill(tint.opacity(0.08))
                } else {
                    TimelineView(.animation) { context in
                        sweepingBand(width: width, at: context.date)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A band a third of the row wide crossing it every two seconds.
    private func sweepingBand(width: CGFloat, at date: Date) -> some View {
        let period = 2.0
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let bandWidth = max(width / 3, 40)
        let offset = -bandWidth + (width + bandWidth) * phase
        return ZStack(alignment: .bottomLeading) {
            Rectangle().fill(tint.opacity(0.05))
            LinearGradient(
                colors: [tint.opacity(0), tint.opacity(0.18), tint.opacity(0)],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: bandWidth)
            .offset(x: offset)
            Rectangle()
                .fill(tint.opacity(0.8))
                .frame(width: bandWidth, height: 2)
                .offset(x: offset)
        }
        .frame(maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
    }
}
