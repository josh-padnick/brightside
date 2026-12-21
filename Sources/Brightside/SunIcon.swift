import AppKit

/// Brightside's mark: a sun whose rays fade as they sweep around it, like a brightness dial.
enum SunIcon {
    /// A template image for the menu bar, so it follows the menu bar's light or dark appearance.
    static func menuBarImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            draw(in: rect, color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Brightside"
        return image
    }

    /// Draws the sun centered in `rect`. Rays start fully opaque at 12 o'clock and fade clockwise.
    static func draw(in rect: NSRect, color: NSColor) {
        let unit = min(rect.width, rect.height) / 18
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let rayCount = 8
        let innerRadius = 5.4 * unit
        let outerRadius = 8.1 * unit

        let faint = 0.18
        for index in 0..<rayCount {
            let alpha = 1 - (1 - faint) * Double(index) / Double(rayCount - 1)
            let angle = Double.pi / 2 - Double(index) * 2 * .pi / Double(rayCount)
            let ray = NSBezierPath()
            ray.lineWidth = 1.6 * unit
            ray.lineCapStyle = .round
            ray.move(to: NSPoint(x: center.x + cos(angle) * innerRadius, y: center.y + sin(angle) * innerRadius))
            ray.line(to: NSPoint(x: center.x + cos(angle) * outerRadius, y: center.y + sin(angle) * outerRadius))
            color.withAlphaComponent(alpha).setStroke()
            ray.stroke()
        }

        let discRadius = 3.4 * unit
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - discRadius, y: center.y - discRadius, width: discRadius * 2, height: discRadius * 2))
            .fill()
    }
}
