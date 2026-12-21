/// Turns focus, settings and software darkening into an overlay level for every display.
public enum DimPlanner {
    /// The overlay level at software brightness 0. Like a real backlight at its minimum, the
    /// picture stays faintly visible instead of going black.
    public static let maxSoftwareDim = 0.9

    /// Returns a level in `0...1` for each display, where 0 is untouched and 1 is black.
    ///
    /// Two independent darkenings stack multiplicatively:
    /// - software darkening (`softwareDim`, already an overlay level), for displays without
    ///   hardware brightness control or below a monitor's backlight minimum, and
    /// - inactive dimming, for every display except the focused one.
    ///
    /// Inactive dimming never applies when it's off, when there is only one display, or when the
    /// focused display is unknown. Dimming every screen at once is never what you want.
    public static func levels(
        for displays: [DisplayID],
        focused: DisplayID?,
        settings: BrightsideSettings,
        softwareDim: [DisplayID: Double] = [:]
    ) -> [DisplayID: Double] {
        let dimInactive = settings.dimInactive && displays.count > 1 && focused.map(displays.contains) == true
        var levels: [DisplayID: Double] = [:]
        for id in displays {
            let inactive = dimInactive && id != focused ? settings.dimLevel : 0
            let software = min(max(softwareDim[id] ?? 0, 0), 1)
            levels[id] = 1 - (1 - inactive) * (1 - software)
        }
        return levels
    }

    /// The overlay level that makes a display look like it's at `brightness`.
    public static func softwareLevel(for brightness: Double) -> Double {
        (1 - min(max(brightness, 0), 1)) * maxSoftwareDim
    }
}
