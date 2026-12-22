import AppKit

/// Measurements shared by the menu's custom rows.
enum MenuMetrics {
    static let width: CGFloat = 290
    /// Lines custom rows up with the text of ordinary menu items.
    static let inset: CGFloat = 16
}

/// One display in the menu: its icon, name and percentage above a brightness slider.
final class DisplayMenuRow: NSView {
    private let slider: BrightnessSlider
    private let percentLabel = NSTextField(labelWithString: "")
    private let onChange: (Double) -> Void

    init(name: String, isBuiltIn: Bool, brightness: Double, onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        slider = BrightnessSlider(value: brightness, minValue: 0, maxValue: 1, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 50))
        autoresizingMask = .width

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: isBuiltIn ? "laptopcomputer" : "display", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.contentTintColor = .labelColor
        icon.imageAlignment = .alignLeft

        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = .menuFont(ofSize: 0)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        percentLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        percentLabel.textColor = .secondaryLabelColor

        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.setAccessibilityLabel("\(name) brightness")

        for view in [icon, nameLabel, percentLabel, slider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuMetrics.inset),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            percentLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),
            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuMetrics.inset),
            percentLabel.firstBaselineAnchor.constraint(equalTo: nameLabel.firstBaselineAnchor),
            slider.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: percentLabel.trailingAnchor),
            slider.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 7),
            slider.heightAnchor.constraint(equalToConstant: BrightnessSlider.height),
        ])
        updatePercent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows a brightness that changed elsewhere, unless the user is dragging the slider.
    func show(_ brightness: Double) {
        guard !slider.isTracking, slider.doubleValue != brightness else { return }
        slider.doubleValue = brightness
        updatePercent()
    }

    @objc private func sliderChanged() {
        updatePercent()
        onChange(slider.doubleValue)
    }

    private func updatePercent() {
        let percent = Int((slider.doubleValue * 100).rounded())
        percentLabel.stringValue = "\(percent)%"
        slider.setAccessibilityValueDescription("\(percent) percent")
    }
}

/// A menu row with a switch. Clicking anywhere on the row flips it, and the menu stays open so
/// the effect can be seen.
final class SwitchMenuRow: NSView {
    private let toggle = MenuSwitch()
    private let onChange: (Bool) -> Void

    init(title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 26))
        autoresizingMask = .width

        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        toggle.state = isOn ? .on : .off
        toggle.target = self
        toggle.action = #selector(switched)
        toggle.setAccessibilityLabel(title)

        for view in [label, toggle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuMetrics.inset),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuMetrics.inset),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ isOn: Bool) {
        toggle.state = isOn ? .on : .off
    }

    override func mouseUp(with event: NSEvent) {
        toggle.performClick(nil)
    }

    @objc private func switched() {
        onChange(toggle.state == .on)
    }
}

/// A small switch that shows its accent color inside a menu. `NSSwitch` turns gray whenever its
/// app isn't active, which is always the case for a menu bar app's menu, so on looks like off.
private final class MenuSwitch: NSButton {
    private static let size = NSSize(width: 32, height: 18)

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setButtonType(.toggle)
        isBordered = false
        imagePosition = .imageOnly
        image = Self.image(isOn: false)
        alternateImage = Self.image(isOn: true)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func image(isOn: Bool) -> NSImage {
        // Drawn on demand, so the colors follow the appearance and accent color.
        NSImage(size: size, flipped: false) { rect in
            (isOn ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.25)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let knob = rect.height - 4
            let x = isOn ? rect.maxX - knob - 2 : rect.minX + 2
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: rect.minY + 2, width: knob, height: knob)).fill()
            return true
        }
    }
}
