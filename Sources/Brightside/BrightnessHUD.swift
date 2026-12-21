import AppKit
import BrightsideCore
import QuartzCore

/// The on-screen indicator shown when a brightness key changes a display.
///
/// Brightside swallows the brightness keys, so the system's own indicator never appears. This
/// one shows on the display that actually changed, which also tells you which display that was.
@MainActor
final class BrightnessHUD {
    private static let size = NSSize(width: 248, height: 58)
    private static let margin: CGFloat = 10
    private static let visibleFor: TimeInterval = 1.4
    private static let fadeOut: TimeInterval = 0.35

    private var panel: NSPanel?
    private var content: BrightnessHUDView?
    private var hideTimer: Timer?
    /// Bumped on every show, so a fade-out that a new show interrupted doesn't hide the panel.
    private var generation = 0

    func show(level: Double, displayName: String, on screen: NSScreen) {
        let (panel, content) = makePanelIfNeeded()
        content.update(level: level, displayName: displayName)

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
        // Above the dimming overlays so it stays readable on a darkened display.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let content = BrightnessHUDView(frame: NSRect(origin: .zero, size: Self.size))
        panel.contentView = content
        self.panel = panel
        self.content = content
        return (panel, content)
    }
}

/// Sun icon, display name, level bar and percentage on the system's HUD material: Liquid Glass on
/// macOS 26 and later, like the native brightness indicator, and a blurred panel before that.
private final class BrightnessHUDView: NSView {
    private static let cornerRadius: CGFloat = 18
    private let icon = SunLevelView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "")
    private let bar = LevelBarView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        // Everything visible lives in `background`, which the material wraps.
        let background = NSView(frame: bounds)
        background.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = Self.cornerRadius
            glass.contentView = background
            glass.autoresizingMask = [.width, .height]
            addSubview(glass)
        } else {
            let blur = NSVisualEffectView(frame: bounds)
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = Self.cornerRadius
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            blur.autoresizingMask = [.width, .height]
            blur.addSubview(background)
            addSubview(blur)
        }

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        percentLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        // Dimmed through the view, not the color: a color with altered alpha stops following
        // the light or dark appearance.
        percentLabel.textColor = .labelColor
        percentLabel.alphaValue = 0.75
        percentLabel.alignment = .right

        for view in [icon, nameLabel, percentLabel, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30),

            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            nameLabel.topAnchor.constraint(equalTo: background.topAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: percentLabel.leadingAnchor, constant: -8),

            percentLabel.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            percentLabel.firstBaselineAnchor.constraint(equalTo: nameLabel.firstBaselineAnchor),

            bar.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: percentLabel.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -14),
            bar.heightAnchor.constraint(equalToConstant: 7),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(level: Double, displayName: String) {
        icon.level = level
        nameLabel.stringValue = displayName
        percentLabel.stringValue = "\(Int((level * 100).rounded()))%"
        bar.level = level
        setAccessibilityLabel("\(displayName) brightness \(percentLabel.stringValue)")
    }
}

/// A segmented track with one segment per brightness key press, filled one segment at a time.
/// Fine steps (Option-Shift) fill a segment a quarter at a time.
private final class LevelBarView: NSView {
    private static let segments = BrightnessStepper.steps
    private static let gap: CGFloat = 2

    var level: Double = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let count = CGFloat(Self.segments)
        let segmentWidth = (bounds.width - Self.gap * (count - 1)) / count
        let radius = min(1.5, bounds.height / 2)
        let track = NSColor.labelColor.withAlphaComponent(0.15)
        let fill = NSColor.labelColor.withAlphaComponent(0.85)
        let filled = min(max(level, 0), 1) * Double(Self.segments)

        for index in 0..<Self.segments {
            // Snap to the pixel grid so every gap renders equally crisp.
            let rect = backingAlignedRect(
                NSRect(x: CGFloat(index) * (segmentWidth + Self.gap), y: 0, width: segmentWidth, height: bounds.height),
                options: .alignAllEdgesNearest)
            let segment = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            track.setFill()
            segment.fill()

            let fraction = min(max(filled - Double(index), 0), 1)
            guard fraction > 0 else { continue }
            NSGraphicsContext.saveGraphicsState()
            segment.addClip()
            fill.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width * fraction, height: rect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
