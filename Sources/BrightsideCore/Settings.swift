import Foundation

public enum FadeSpeed: String, CaseIterable, Sendable {
    case instant, quick, smooth, relaxed

    public var duration: TimeInterval {
        switch self {
        case .instant: 0
        case .quick: 0.15
        case .smooth: 0.4
        case .relaxed: 0.9
        }
    }

    public var title: String {
        switch self {
        case .instant: "Instant"
        case .quick: "Quick"
        case .smooth: "Smooth"
        case .relaxed: "Relaxed"
        }
    }
}

public enum SwitchDelay: String, CaseIterable, Sendable {
    case immediate, short, medium, long

    public var seconds: TimeInterval {
        switch self {
        case .immediate: 0
        case .short: 0.15
        case .medium: 0.35
        case .long: 0.75
        }
    }

    public var title: String {
        switch self {
        case .immediate: "Immediately"
        case .short: "After 0.15 s"
        case .medium: "After 0.35 s"
        case .long: "After 0.75 s"
        }
    }
}

public struct BrightsideSettings: Equatable, Sendable {
    /// The darkest inactive displays get. Fully black would make a display look switched off,
    /// which is confusing rather than helpful.
    public static let dimLevelRange: ClosedRange<Double> = 0.1...0.95

    /// Route the keyboard's brightness keys to the display under the cursor.
    public var keysFollowCursor: Bool
    /// Darken every display except the one under the cursor.
    public var dimInactive: Bool
    /// How much to darken inactive displays: 0.1 removes 10% of their light, 0.95 removes 95%.
    public var dimLevel: Double {
        didSet { dimLevel = Self.clamp(dimLevel) }
    }
    public var fadeSpeed: FadeSpeed
    public var switchDelay: SwitchDelay
    /// How much each brightness key press changes a monitor.
    public var stepSize: StepSize

    public init(
        keysFollowCursor: Bool, dimInactive: Bool, dimLevel: Double, fadeSpeed: FadeSpeed, switchDelay: SwitchDelay,
        stepSize: StepSize
    ) {
        self.keysFollowCursor = keysFollowCursor
        self.dimInactive = dimInactive
        self.dimLevel = Self.clamp(dimLevel)
        self.fadeSpeed = fadeSpeed
        self.switchDelay = switchDelay
        self.stepSize = stepSize
    }

    public static let defaults = BrightsideSettings(
        keysFollowCursor: true, dimInactive: true, dimLevel: 0.5, fadeSpeed: .smooth, switchDelay: .short, stepSize: .standard)

    static func clamp(_ level: Double) -> Double {
        guard level.isFinite else { return defaults.dimLevel }
        return min(max(level, dimLevelRange.lowerBound), dimLevelRange.upperBound)
    }
}

/// Persists settings and per-display brightness in user defaults. Missing or corrupt values
/// fall back to defaults.
public struct SettingsStore {
    private enum Key {
        static let keysFollowCursor = "keysFollowCursor"
        static let dimInactive = "dimInactive"
        static let dimLevel = "dimLevel"
        static let fadeSpeed = "fadeSpeed"
        static let switchDelay = "switchDelay"
        static let stepSize = "stepSize"
        static let brightness = "brightness"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> BrightsideSettings {
        let fallback = BrightsideSettings.defaults
        return BrightsideSettings(
            keysFollowCursor: defaults.object(forKey: Key.keysFollowCursor) as? Bool ?? fallback.keysFollowCursor,
            dimInactive: defaults.object(forKey: Key.dimInactive) as? Bool ?? fallback.dimInactive,
            dimLevel: defaults.object(forKey: Key.dimLevel) as? Double ?? fallback.dimLevel,
            fadeSpeed: defaults.string(forKey: Key.fadeSpeed).flatMap(FadeSpeed.init(rawValue:)) ?? fallback.fadeSpeed,
            switchDelay: defaults.string(forKey: Key.switchDelay).flatMap(SwitchDelay.init(rawValue:)) ?? fallback.switchDelay,
            stepSize: (defaults.object(forKey: Key.stepSize) as? Int).flatMap(StepSize.init(rawValue:)) ?? fallback.stepSize
        )
    }

    public func save(_ settings: BrightsideSettings) {
        defaults.set(settings.keysFollowCursor, forKey: Key.keysFollowCursor)
        defaults.set(settings.dimInactive, forKey: Key.dimInactive)
        defaults.set(settings.dimLevel, forKey: Key.dimLevel)
        defaults.set(settings.fadeSpeed.rawValue, forKey: Key.fadeSpeed)
        defaults.set(settings.switchDelay.rawValue, forKey: Key.switchDelay)
        defaults.set(settings.stepSize.rawValue, forKey: Key.stepSize)
    }

    /// The last brightness Brightside set on a display, keyed by `DisplayKey`. Used to restore
    /// software brightness and as a starting point for monitors that can't report theirs.
    public func brightness(for display: String) -> Double? {
        guard let value = (defaults.dictionary(forKey: Key.brightness)?[display] as? Double), value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    public func setBrightness(_ value: Double, for display: String) {
        var all = defaults.dictionary(forKey: Key.brightness) ?? [:]
        all[display] = min(max(value, 0), 1)
        defaults.set(all, forKey: Key.brightness)
    }
}
