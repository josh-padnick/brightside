public enum BrightnessDirection: Sendable {
    case up, down
}

/// A press, repeat or release of a keyboard brightness key.
public struct BrightnessKeyPress: Equatable, Sendable {
    public let direction: BrightnessDirection
    public let isDown: Bool
    public let isRepeat: Bool

    public init(direction: BrightnessDirection, isDown: Bool, isRepeat: Bool) {
        self.direction = direction
        self.isDown = isDown
        self.isRepeat = isRepeat
    }
}

/// Recognizes brightness keys in the two forms macOS delivers them.
public enum BrightnessKeyDecoder {
    /// `NX_SYSDEFINED`, the event type for media and display keys.
    public static let systemDefinedEventType = 14
    /// `NX_SUBTYPE_AUX_CONTROL_BUTTONS`.
    static let auxControlSubtype = 8
    /// `NX_KEYTYPE_BRIGHTNESS_UP` and `NX_KEYTYPE_BRIGHTNESS_DOWN`.
    static let auxBrightnessUp = 2
    static let auxBrightnessDown = 3
    /// Virtual key codes some keyboards send for the brightness keys as ordinary key events.
    public static let keyCodeBrightnessUp = 144
    public static let keyCodeBrightnessDown = 145

    /// Decodes an `NX_SYSDEFINED` event. Its `data1` packs the key type in the high 16 bits and
    /// flags in the low 16: the high byte of the flags is 0x0A for down and 0x0B for up, and
    /// bit 0 marks a repeat.
    public static func decodeSystemDefined(subtype: Int, data1: Int) -> BrightnessKeyPress? {
        guard subtype == auxControlSubtype else { return nil }
        let keyType = (data1 & 0xFFFF_0000) >> 16
        let flags = data1 & 0xFFFF
        let state = (flags & 0xFF00) >> 8
        guard let direction = direction(auxKeyType: keyType), state == 0x0A || state == 0x0B else { return nil }
        return BrightnessKeyPress(direction: direction, isDown: state == 0x0A, isRepeat: flags & 0x1 == 1)
    }

    /// Decodes an ordinary key down or up event.
    public static func decodeKey(keyCode: Int, isDown: Bool, isRepeat: Bool) -> BrightnessKeyPress? {
        switch keyCode {
        case keyCodeBrightnessUp: BrightnessKeyPress(direction: .up, isDown: isDown, isRepeat: isRepeat)
        case keyCodeBrightnessDown: BrightnessKeyPress(direction: .down, isDown: isDown, isRepeat: isRepeat)
        default: nil
        }
    }

    private static func direction(auxKeyType: Int) -> BrightnessDirection? {
        switch auxKeyType {
        case auxBrightnessUp: .up
        case auxBrightnessDown: .down
        default: nil
        }
    }
}

/// How much one brightness key press changes a monitor. The raw value is the number of presses
/// from dark to full.
public enum StepSize: Int, CaseIterable, Sendable {
    case small = 50
    case standard = 25
    /// What macOS uses for its own displays.
    case system = 16
    case large = 10

    public var steps: Int { rawValue }
    /// Option-Shift divides each step into quarters, as macOS does.
    public var fineSteps: Int { rawValue * 4 }

    /// The step as a percentage, such as "4%" or "6.25%".
    public var title: String {
        let percent = 100 / Double(rawValue)
        return percent == percent.rounded() ? "\(Int(percent))%" : "\(percent)%"
    }
}

/// Moves a brightness level by one key press.
public enum BrightnessStepper {
    /// Moves to the next grid point in `direction`. A value between grid points snaps to the
    /// neighboring point instead of keeping its offset, so levels always line up with the HUD.
    public static func step(from value: Double, direction: BrightnessDirection, size: StepSize, fine: Bool) -> Double {
        let count = Double(fine ? size.fineSteps : size.steps)
        let position = min(max(value.isFinite ? value : 0, 0), 1) * count
        // Tolerate float noise so a reading of 0.3999999 still counts as exactly 40%. Levels
        // come from 32-bit Floats and decimal fractions, off by up to ~1e-6 of a step.
        let epsilon = 1e-3
        let next =
            switch direction {
            case .up: (position + epsilon).rounded(.down) + 1
            case .down: (position - epsilon).rounded(.up) - 1
            }
        return min(max(next / count, 0), 1)
    }
}

/// Decides who owns each brightness key press, so a press's repeats and release always go to
/// the same place as its key-down.
public struct KeyOwnership: Sendable {
    public enum Decision: Equatable, Sendable {
        /// Brightside adjusts this display and swallows the event.
        case brightside(DisplayID)
        /// The event passes through to macOS.
        case system
    }

    private var owners: [BrightnessDirection: Decision] = [:]

    public init() {}

    /// Routes one key event. `target` gives the display Brightside should handle a new press
    /// for, or nil to leave it to macOS; it is only consulted on a fresh key-down.
    ///
    /// Repeats and releases follow the key-down's decision even if the cursor moved or routing
    /// was switched off since. A repeat or release whose key-down wasn't seen (e.g. the tap
    /// started mid-press) passes through, since its key-down already went to macOS.
    public mutating func route(_ press: BrightnessKeyPress, target: () -> DisplayID?) -> Decision {
        if press.isDown, !press.isRepeat {
            owners[press.direction] = target().map(Decision.brightside) ?? .system
        }
        let decision = owners[press.direction] ?? .system
        if !press.isDown {
            owners[press.direction] = nil
        }
        return decision
    }

    public mutating func reset() {
        owners.removeAll()
    }
}
