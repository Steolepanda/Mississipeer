#if os(macOS)
import AppKit

/// Everything that is drawn, so an unchanged icon is not drawn again.
struct DockIconFrame: Equatable {
    var status: DockIconStatus
    /// Oldest first; nil without the graph.
    var history: TransferRateHistory?
}

/// Draws the logo for the Dock (DEC-0052). It is drawn rather than recolored:
/// the lines of the icon file are thinner than a pixel in a small Dock.
enum DockIconArtwork {
    static let download = NSColor(srgbRed: 0.00, green: 0.55, blue: 0.98, alpha: 1)
    static let upload = NSColor(srgbRed: 0.60, green: 0.30, blue: 0.90, alpha: 1)

    static func color(_ status: DockIconStatus) -> NSColor {
        switch status {
        case .upToDate: NSColor(srgbRed: 0.13, green: 0.68, blue: 0.30, alpha: 1)
        case .syncing: NSColor(srgbRed: 0.98, green: 0.55, blue: 0.00, alpha: 1)
        case .waiting: NSColor(srgbRed: 0.50, green: 0.52, blue: 0.55, alpha: 1)
        case .problem: NSColor(srgbRed: 0.88, green: 0.14, blue: 0.14, alpha: 1)
        }
    }

    // The logo, measured from the icon with its circle as the unit circle, y up.
    private static let outer: [(CGPoint, Int)] = [
        (CGPoint(x: -0.839, y: 0.262), 0), (CGPoint(x: 0.007, y: 0.315), 0), (CGPoint(x: 0.376, y: -0.087), 0),
        (CGPoint(x: 0.852, y: -0.087), 1), (CGPoint(x: 0.691, y: -0.450), 1), (CGPoint(x: -0.550, y: -0.322), 2)
    ]
    private static let hubs = [CGPoint(x: 0.282, y: -0.295), CGPoint(x: 0.356, y: -0.416), CGPoint(x: 0.275, y: -0.638)]
    private static let exit = CGPoint(x: 0.329, y: -0.944)

    /// Draws into the current graphics context.
    static func draw(_ frame: DockIconFrame, in bounds: NSRect) {
        let side = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let plate = NSRect(x: center.x - side * 0.402, y: center.y - side * 0.402, width: side * 0.804, height: side * 0.804)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -side * 0.01)
        shadow.shadowBlurRadius = side * 0.02
        shadow.set()
        let platePath = NSBezierPath(roundedRect: plate, xRadius: side * 0.185, yRadius: side * 0.185)
        NSColor(white: 0.85, alpha: 1).setFill()
        platePath.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(white: 0.74, alpha: 1), ending: NSColor(white: 0.90, alpha: 1))?.draw(in: platePath, angle: 90)

        let radius = side * 0.335
        let tint = color(frame.status)
        let disc = circle(center, radius)
        NSColor.white.setFill()
        disc.fill()

        NSGraphicsContext.saveGraphicsState()
        disc.addClip()
        if let history = frame.history {
            drawLogo(center: center, radius: radius, color: tint.withAlphaComponent(0.35))
            drawGraph(history, center: center, radius: radius)
        } else {
            drawLogo(center: center, radius: radius, color: tint)
        }
        NSGraphicsContext.restoreGraphicsState()
        drawRing(frame.status, center: center, radius: radius, color: tint)
        if case .problem = frame.status { drawAlert(plate: plate, side: side, color: tint) }
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func drawLogo(center: CGPoint, radius: CGFloat, color: NSColor) {
        func place(_ point: CGPoint) -> CGPoint {
            CGPoint(x: center.x + point.x * radius * 0.92, y: center.y + point.y * radius * 0.92)
        }
        // One layer, so crossing lines do not get darker when it is faint.
        NSGraphicsContext.current?.cgContext.setAlpha(color.alphaComponent)
        NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        color.withAlphaComponent(1).set()
        let lines = NSBezierPath()
        lines.lineWidth = radius * 0.075
        lines.lineCapStyle = .round
        for (point, hub) in outer {
            lines.move(to: place(point))
            lines.line(to: place(hubs[hub]))
        }
        lines.move(to: place(hubs[0]))
        for point in [hubs[1], hubs[2], exit] { lines.line(to: place(point)) }
        lines.stroke()
        for point in outer.map(\.0) + hubs { circle(place(point), radius * 0.085).fill() }
        NSGraphicsContext.current?.cgContext.endTransparencyLayer()
        NSGraphicsContext.current?.cgContext.setAlpha(1)
    }

    /// Downloads rise from the middle, uploads hang below it. Newest at the right.
    private static func drawGraph(_ history: TransferRateHistory, center: CGPoint, radius: CGFloat) {
        let peak = history.peak
        let step = radius * 2 / CGFloat(TransferRateHistory.capacity - 1)
        func area(_ value: (TransferRate) -> Double, direction: CGFloat, color: NSColor) {
            guard history.rates.count > 1 else { return }
            let path = NSBezierPath()
            let right = center.x + radius
            let left = right - step * CGFloat(history.rates.count - 1)
            path.move(to: CGPoint(x: left, y: center.y))
            for (index, rate) in history.rates.enumerated() {
                let height = radius * 0.78 * CGFloat(value(rate) / peak)
                path.line(to: CGPoint(x: left + step * CGFloat(index), y: center.y + direction * height))
            }
            path.line(to: CGPoint(x: right, y: center.y))
            path.close()
            color.withAlphaComponent(0.85).setFill()
            path.fill()
        }
        area(\.download, direction: 1, color: download)
        area(\.upload, direction: -1, color: upload)
        NSColor(white: 0.45, alpha: 1).setFill()
        NSRect(x: center.x - radius, y: center.y - radius * 0.012, width: radius * 2, height: radius * 0.024).fill()
    }

    private static func drawRing(_ status: DockIconStatus, center: CGPoint, radius: CGFloat, color: NSColor) {
        let ring = circle(center, radius)
        ring.lineWidth = radius * 0.17
        guard case let .syncing(progress?) = status else {
            color.setStroke()
            ring.stroke()
            return
        }
        (color.blended(withFraction: 0.68, of: .white) ?? color).setStroke()
        ring.stroke()
        let done = NSBezierPath()
        done.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * min(0.9999, max(0.02, progress)), clockwise: true)
        done.lineWidth = radius * 0.17
        color.setStroke()
        done.stroke()
    }

    /// A mark besides the color, for anyone who cannot tell red from green.
    private static func drawAlert(plate: NSRect, side: CGFloat, color: NSColor) {
        let radius = side * 0.15
        let center = CGPoint(x: plate.maxX - radius * 0.75, y: plate.maxY - radius * 0.75)
        NSColor.white.setFill()
        circle(center, radius * 1.15).fill()
        color.setFill()
        circle(center, radius).fill()
        NSColor.white.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: center.x - radius * 0.14, y: center.y - radius * 0.12, width: radius * 0.28, height: radius * 0.72),
            xRadius: radius * 0.14, yRadius: radius * 0.14
        ).fill()
        circle(CGPoint(x: center.x, y: center.y - radius * 0.46), radius * 0.17).fill()
    }
}

final class DockIconView: NSView {
    var frameToDraw: DockIconFrame

    init(frame: DockIconFrame, size: NSSize) {
        frameToDraw = frame
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) { DockIconArtwork.draw(frameToDraw, in: bounds) }
}
#endif
