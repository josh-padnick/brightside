import Foundation

/// Extends a monitor's brightness below its backlight's minimum.
///
/// Many monitors are still bright at 0% backlight. A single `level` in `0...1` therefore spans
/// both: the top of the range drives the backlight from 0 to 100%, and the bottom keeps the
/// backlight at 0 and darkens the picture with an overlay.
///
/// The bottom `extensionSteps` key presses are the extension. Their darkening is
/// geometric so each press removes the same proportion of light, which is how brightness is
/// perceived; equal linear steps would feel tiny at first and then fall off a cliff.
public enum ExtendedRange {
    /// Key presses below the backlight's minimum.
    public static let extensionSteps = 6
    /// The share of the range below the backlight's minimum. Ends exactly on a key step.
    public static let extensionShare = Double(extensionSteps) / Double(BrightnessStepper.steps)
    /// How much of the backlight's minimum light remains at level 0.
    public static let minimumLight = 0.15

    /// The backlight setting (`0...1`) for `level`.
    public static func backlight(for level: Double) -> Double {
        let level = clamp(level)
        guard level > extensionShare else { return 0 }
        return (level - extensionShare) / (1 - extensionShare)
    }

    /// The overlay level (`0...1`, 0 = untouched) for `level`.
    public static func overlay(for level: Double) -> Double {
        let level = clamp(level)
        guard level < extensionShare else { return 0 }
        let fraction = level / extensionShare
        return 1 - pow(minimumLight, 1 - fraction)
    }

    /// The level for a backlight reading. A reading of 0 is ambiguous, since every level in the
    /// extension uses it, so `remembered` decides when it is itself in the extension.
    public static func level(forBacklight backlight: Double, remembered: Double?) -> Double {
        let backlight = clamp(backlight)
        if backlight == 0, let remembered, clamp(remembered) <= extensionShare {
            return clamp(remembered)
        }
        return extensionShare + backlight * (1 - extensionShare)
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 1
    }
}
