import AppKit

/// A thick capsule slider like Control Center's, with a sun at its dark end.
///
/// It stays an `NSSlider` so keyboard control and accessibility work as usual; only the drawing
/// and the mouse tracking are custom.
final class BrightnessSlider: NSSlider {
    static let height: CGFloat = 14

    /// True while the mouse is dragging, so outside updates don't fight the user.
    private(set) var isTracking = false

    override class var cellClass: AnyClass? {
        get { BrightnessSliderCell.self }
        set {}
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
    }

    /// The capsule fills the frame exactly. By default some macOS versions reserve space around a
    /// slider, which would make it taller than asked for and stick out past the text.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The fill jumps to the pointer and follows it until the button is released.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        isTracking = true
        defer { isTracking = false }
        track(event)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            track(next)
            if next.type == .leftMouseUp { break }
        }
    }

    private func track(_ event: NSEvent) {
        // The rounded end of the fill is centered on the pointer.
        let radius = bounds.height / 2
        let x = convert(event.locationInWindow, from: nil).x
        let fraction = min(max((x - radius) / (bounds.width - 2 * radius), 0), 1)
        let value = minValue + fraction * (maxValue - minValue)
        guard value != doubleValue else { return }
        doubleValue = value
        sendAction(action, to: target)
    }
}

private final class BrightnessSliderCell: NSSliderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) {
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let radius = frame.height / 2
        NSColor.labelColor.withAlphaComponent(dark ? 0.2 : 0.14).setFill()
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()

        // At the minimum the fill is a full circle, so the sun always sits on it.
        let fraction = (doubleValue - minValue) / (maxValue - minValue)
        var fill = frame
        fill.size.width = frame.height + (frame.width - frame.height) * fraction
        // White on dark menus, and dark on light ones where white would disappear.
        NSColor(white: dark ? 0.96 : 0.3, alpha: 1).setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()

        let symbol = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(
                .init(pointSize: 8, weight: .semibold).applying(.init(paletteColors: [NSColor(white: dark ? 0.35 : 1, alpha: 1)])))
        if let symbol {
            let size = symbol.size
            symbol.draw(
                in: NSRect(
                    x: frame.minX + radius - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
