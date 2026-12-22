import AppKit
import BrightsideCore
import QuartzCore

/// The on-screen indicator shown when a brightness key changes a monitor.
///
/// It mirrors the native macOS brightness indicator: a glass capsule in the top-right corner with
/// a dotted sun and a thin segmented bar. Unlike the native one, it appears on the display that
/// actually changed.
@MainActor
final class BrightnessHUD {
    private static let size = NSSize(width: 300, height: 62)
    private static let margin: CGFloat = 8
    private static let visibleFor: TimeInterval = 1.4
    private static let fadeOut: TimeInterval = 0.35

    private var panel: NSPanel?
    private var content: BrightnessHUDView?
    private var hideTimer: Timer?
    /// Bumped on every show, so a fade-out that a new show interrupted doesn't hide the panel.
    private var generation = 0

    /// The display the indicator is showing, so a press on another display doesn't slide from
    /// this one's level.
    private var shownDisplay: DisplayID?

    /// Shows `level` for a display, sliding the bar there from `previous`, or from wherever the bar
    /// is if the indicator is already up for this display.
    func show(level: Double, previous: Double, segments: Int, displayID: DisplayID, displayName: String, on screen: NSScreen) {
        let (panel, content) = makePanelIfNeeded()
        let continuing = panel.isVisible && shownDisplay == displayID
        shownDisplay = displayID
        content.update(level: level, from: continuing ? nil : previous, segments: segments, displayName: displayName)

        let visible = screen.visibleFrame
        panel.setFrame(
            NSRect(
                x: visible.maxX - Self.size.width - Self.margin,
                y: visible.maxY - Self.size.height - Self.margin,
                width: Self.size.width,
                height: Self.size.height),
            display: true)

        generation += 1
        setOpacity(1, duration: 0)
        panel.orderFrontRegardless()

        hideTimer?.invalidate()
        let timer = Timer(timeInterval: Self.visibleFor, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    private func hide() {
        let generation = generation
        setOpacity(0, duration: Self.fadeOut) { [weak self] in
            guard let self, self.generation == generation else { return }
            panel?.orderOut(nil)
        }
    }

    /// Fades the content layer. Window alpha animations don't run on current macOS, so this
    /// animates the layer explicitly.
    private func setOpacity(_ opacity: Float, duration: TimeInterval, completion: (@MainActor () -> Void)? = nil) {
        guard let layer = content?.layer else { return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let completion {
            CATransaction.setCompletionBlock { MainActor.assumeIsolated(completion) }
        }
        layer.removeAnimation(forKey: "fade")
        layer.opacity = opacity
        if duration > 0 {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = from
            animation.toValue = opacity
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(animation, forKey: "fade")
        }
        CATransaction.commit()
    }

    private func makePanelIfNeeded() -> (NSPanel, BrightnessHUDView) {
        if let panel, let content {
            return (panel, content)
        }
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        // Above any fallback dimming overlay so it stays readable on a darkened display.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let content = BrightnessHUDView(frame: NSRect(origin: .zero, size: Self.size))
        panel.contentView = content
        self.panel = panel
        self.content = content
        return (panel, content)
    }
}

/// Dotted sun and segmented bar on a glass capsule: Liquid Glass on macOS 26 and later, like the
/// native indicator, and a blurred HUD panel before that.
private final class BrightnessHUDView: NSView {
    private let sun = DottedSunView()
    private let bar = LevelBarView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let radius = frame.height / 2

        // Everything visible lives in `background`, which the material wraps.
        let background = NSView(frame: bounds)
        background.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = radius
            // Clear glass with a faint light tint lets the screen show through like the native
            // indicator does; regular glass reads as nearly solid. The light appearance gets a
            // stronger tint so its dark sun and bar stay legible over dark content.
            glass.style = .clear
            glass.tintColor = NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor.white.withAlphaComponent(dark ? 0.12 : 0.45)
            }
            glass.contentView = background
            glass.autoresizingMask = [.width, .height]
            addSubview(glass)
        } else {
            let blur = NSVisualEffectView(frame: bounds)
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = radius
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            blur.autoresizingMask = [.width, .height]
            blur.addSubview(background)
            addSubview(blur)
        }

        for view in [sun, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        // Proportions measured from the native indicator.
        NSLayoutConstraint.activate([
            sun.centerXAnchor.constraint(equalTo: background.leadingAnchor, constant: 35),
            sun.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            sun.widthAnchor.constraint(equalToConstant: 28),
            sun.heightAnchor.constraint(equalToConstant: 28),

            bar.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 61),
            bar.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -31),
            bar.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Slides the bar to `level`, starting from `start` or, when nil, from where it is now.
    func update(level: Double, from start: Double?, segments: Int, displayName: String) {
        bar.segments = segments
        bar.slide(to: level, from: start)
        setAccessibilityLabel("\(displayName) brightness \(Int((level * 100).rounded())) percent")
    }
}

/// The native indicator's sun: a solid disc ringed by eight dots.
private final class DottedSunView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        // Pure white in dark mode and black in light, like the native indicator.
        NSColor.textColor.setFill()
        let discRadius: CGFloat = 6.5
        NSBezierPath(ovalIn: NSRect(x: center.x - discRadius, y: center.y - discRadius, width: discRadius * 2, height: discRadius * 2))
            .fill()
        let dotRadius: CGFloat = 1.35
        let ringRadius: CGFloat = 11.5
        for index in 0..<8 {
            let angle = CGFloat(index) * .pi / 4
            let dot = NSPoint(x: center.x + cos(angle) * ringRadius, y: center.y + sin(angle) * ringRadius)
            NSBezierPath(ovalIn: NSRect(x: dot.x - dotRadius, y: dot.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)).fill()
        }
    }
}

/// A thin segmented bar with one segment per brightness key press, filled one segment at a time
/// (a quarter at a time for Option-Shift fine steps). Only the bar's two ends are rounded, like
/// the native indicator. Changes slide the fill forward or back rather than jumping.
private final class LevelBarView: NSView {
    private static let slideDuration: CFTimeInterval = 0.2

    /// One per key press at the current step size.
    var segments = StepSize.standard.steps {
        didSet { needsDisplay = true }
    }
    /// Tighter when there are many segments, so the dashes stay wider than the gaps.
    private var gap: CGFloat { segments > 25 ? 1 : 1.5 }

    /// The level drawn right now, partway through a slide.
    private var level: Double = 0 {
        didSet { needsDisplay = true }
    }
    private var slideFrom: Double = 0
    private var slideTo: Double = 0
    private var slideStart: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    /// Slides to `target`, from `start` or, when nil, from the level on screen, so quick presses
    /// chain into one continuous motion.
    func slide(to target: Double, from start: Double?) {
        let target = Self.clamped(target)
        let origin = start.map(Self.clamped) ?? level
        guard origin != target, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stopSliding()
            level = target
            return
        }
        slideFrom = origin
        slideTo = target
        slideStart = CACurrentMediaTime()
        level = origin
        if displayLink == nil {
            // Ticks in step with the refresh rate of the screen the bar is on.
            let link = displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        let progress = min((CACurrentMediaTime() - slideStart) / Self.slideDuration, 1)
        // Ease out: quick to respond to the key press, settling gently into place.
        let eased = 1 - pow(1 - progress, 3)
        level = slideFrom + (slideTo - slideFrom) * eased
        if progress >= 1 {
            stopSliding()
        }
    }

    private func stopSliding() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private static func clamped(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        let count = CGFloat(segments)
        let segmentWidth = (bounds.width - gap * (count - 1)) / count
        // Colors resolve here, at draw time, so they follow the light or dark appearance.
        let fill = NSColor.textColor
        let track = NSColor.labelColor.withAlphaComponent(0.3)
        let filled = level * Double(segments)

        NSGraphicsContext.saveGraphicsState()
        let capRadius = bounds.height / 2
        NSBezierPath(roundedRect: bounds, xRadius: capRadius, yRadius: capRadius).addClip()
        for index in 0..<segments {
            // Snap to the pixel grid so every gap renders equally crisp.
            let rect = backingAlignedRect(
                NSRect(x: CGFloat(index) * (segmentWidth + gap), y: 0, width: segmentWidth, height: bounds.height),
                options: .alignAllEdgesNearest)
            track.setFill()
            rect.fill(using: .sourceOver)
            let fraction = min(max(filled - Double(index), 0), 1)
            if fraction > 0 {
                fill.setFill()
                NSRect(x: rect.minX, y: rect.minY, width: rect.width * fraction, height: rect.height).fill(using: .sourceOver)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
