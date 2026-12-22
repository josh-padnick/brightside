import AppKit
import BrightsideCore
import os

/// One connected display and the best way Brightside has found to change its brightness.
///
/// In order of preference:
/// 1. **System**: DisplayServices, for Apple displays. Exactly what the system keys do.
/// 2. **DDC**: the monitor's own backlight over DDC/CI, once the monitor has answered a read.
///    The bottom of its range continues below the backlight's minimum with software dimming,
///    since many monitors are still bright at 0% (see `ExtendedRange`).
/// 3. **Software**: Brightside darkens the picture. Works on anything.
@MainActor
final class ManagedDisplay {
    enum Control {
        case system
        /// A DDC channel was found but the monitor hasn't answered yet.
        case probing(DDCBrightness)
        case ddc(DDCBrightness)
        case software

        var title: String {
            switch self {
            case .system: "System brightness"
            case .probing: "Checking for monitor backlight control"
            case .ddc: "Monitor backlight (DDC)"
            case .software: "Software dimming"
            }
        }
    }

    // Logs identify displays by their session-only CoreGraphics number. Names and EDID serials
    // stay private so shared diagnostics don't identify hardware.
    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "display")
    /// How old a DDC reading may get before entering the display re-reads it, in case someone
    /// used the monitor's own buttons.
    private static let ddcStaleAfter: TimeInterval = 15
    /// Back-off between attempts to reach a monitor over DDC when it first appears.
    private static let ddcProbeDelays: [Duration] = [.zero, .seconds(2), .seconds(6)]

    let id: DisplayID
    let identity: DisplayIdentity
    let name: String
    private(set) var control: Control
    /// The level shown in the menu and indicator, in `0...1`. For DDC monitors this is the
    /// extended level, not the raw backlight value.
    private(set) var brightness: Double

    /// Called when the brightness or control method changes from something other than `set`.
    var onExternalChange: (() -> Void)?

    private let store: SettingsStore
    /// False when another connected display has the same identity, so a saved level couldn't be
    /// told apart; such displays keep their brightness for this session only.
    private let remembersBrightness: Bool
    private var lastHardwareRead: TimeInterval = -.infinity
    /// Bumped on every `set`, so a read that started earlier can't overwrite a newer value.
    private var writeGeneration = 0
    private var probeTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    /// `ddcService` is the DDC channel `DisplayServiceMatcher` assigned to this display, if any.
    /// `sessionBrightness` carries the level over when the display list is rebuilt while this
    /// display stayed connected.
    init(
        id: DisplayID, name: String, identity: DisplayIdentity, ddcService: CFTypeRef?, remembersBrightness: Bool,
        sessionBrightness: Double?, store: SettingsStore
    ) {
        self.id = id
        self.name = name
        self.identity = identity
        self.store = store
        self.remembersBrightness = remembersBrightness
        let remembered = sessionBrightness ?? (remembersBrightness ? store.brightness(for: identity.key) : nil)

        if DisplayServicesAPI.canChangeBrightness(id), let current = DisplayServicesAPI.brightness(id) {
            control = .system
            brightness = current
        } else if let ddcService {
            control = .probing(DDCBrightness(service: ddcService, displayID: id))
            brightness = remembered ?? 1
        } else {
            control = .software
            brightness = remembered ?? 1
        }
        Self.log.info(
            "display \(id): \(name, privacy: .private) \(identity.key, privacy: .private): \(self.control.title, privacy: .public)")
        probeDDC()
    }

    var isBuiltIn: Bool { CGDisplayIsBuiltin(id) != 0 }

    var usesSystemControl: Bool {
        if case .system = control { true } else { false }
    }

    /// How much Brightside darkens this display for its brightness, before any inactive-display
    /// dimming.
    var softwareDimLevel: Double {
        switch control {
        case .system: 0
        // While probing, assume DDC will answer, so confirming it changes nothing on screen.
        case .probing, .ddc: ExtendedRange.overlay(for: brightness)
        case .software: DimPlanner.softwareLevel(for: brightness)
        }
    }

    /// Stops background work and drops any DDC writes not yet sent, e.g. when the display is
    /// disconnected or its connection may have changed.
    func invalidate() {
        probeTask?.cancel()
        refreshTask?.cancel()
        switch control {
        case .probing(let ddc), .ddc(let ddc): ddc.invalidate()
        case .system, .software: break
        }
    }

    /// Sets brightness (`0...1`) using this display's control method.
    func set(_ value: Double) {
        let value = min(max(value, 0), 1)
        writeGeneration += 1
        brightness = value
        switch control {
        case .system:
            DisplayServicesAPI.setBrightness(value, for: id)
        case .ddc(let ddc):
            ddc.write(ExtendedRange.backlight(for: value))
            remember(value)
        case .probing, .software:
            remember(value)
        }
    }

    /// Picks up changes made outside Brightside: auto-brightness or Control Center for Apple
    /// displays (cheap, so always), or the monitor's own buttons for DDC (slow, so when stale).
    func refreshFromHardware() {
        switch control {
        case .system:
            if let current = DisplayServicesAPI.brightness(id) {
                brightness = current
            }
        case .ddc(let ddc):
            let now = ProcessInfo.processInfo.systemUptime
            guard refreshTask == nil, now - lastHardwareRead > Self.ddcStaleAfter else { return }
            let generation = writeGeneration
            refreshTask = Task { [weak self] in
                let reading = await ddc.read()
                guard let self, !Task.isCancelled else { return }
                refreshTask = nil
                lastHardwareRead = ProcessInfo.processInfo.systemUptime
                guard let reading, generation == writeGeneration else { return }
                let level = levelForBacklight(reading)
                if abs(level - brightness) > 0.001 {
                    brightness = level
                    onExternalChange?()
                }
            }
        case .probing, .software:
            break
        }
    }

    /// `brightness` starts from the saved or carried-over level and tracks every change since,
    /// so it decides what a zero backlight reading means.
    private func levelForBacklight(_ backlight: Double) -> Double {
        ExtendedRange.level(forBacklight: backlight, remembered: brightness)
    }

    private func remember(_ value: Double) {
        if remembersBrightness {
            store.setBrightness(value, for: identity.key)
        }
    }

    /// Switches to DDC once the monitor proves it answers. Monitors that never answer reads
    /// usually ignore writes too, so they fall back to software dimming instead of silently
    /// failing.
    private func probeDDC() {
        guard case .probing(let ddc) = control else { return }
        let id = id
        probeTask = Task { [weak self] in
            for delay in Self.ddcProbeDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                guard let reading = await ddc.read() else { continue }
                guard let self, !Task.isCancelled else { return }
                let generation = writeGeneration
                control = .ddc(ddc)
                lastHardwareRead = ProcessInfo.processInfo.systemUptime
                if generation > 0 {
                    // The user changed brightness while we were probing; send their choice.
                    ddc.write(ExtendedRange.backlight(for: brightness))
                } else {
                    brightness = levelForBacklight(reading)
                }
                Self.log.info(
                    "display \(id): using DDC, backlight at \(reading, format: .fixed(precision: 2)), level \(self.brightness, format: .fixed(precision: 3))"
                )
                onExternalChange?()
                return
            }
            guard let self, !Task.isCancelled else { return }
            Self.log.error("display \(id): DDC never answered, using software dimming")
            ddc.invalidate()
            control = .software
            onExternalChange?()
        }
    }
}
