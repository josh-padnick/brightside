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
/// 3. **Software**: Brightside's overlay darkens the picture. Works on anything.
@MainActor
final class ManagedDisplay {
    enum Control {
        case system
        case ddc(DDCBrightness)
        case software

        var title: String {
            switch self {
            case .system: "System brightness"
            case .ddc: "Monitor backlight (DDC)"
            case .software: "Software dimming"
            }
        }
    }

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
    private var ddcCandidate: DDCBrightness?
    private var lastHardwareRead: TimeInterval = -.infinity
    /// Bumped on every `set`, so a read that started earlier can't overwrite a newer value.
    private var writeGeneration = 0
    private var probeTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    init(id: DisplayID, name: String, ddcServices: [IOAVServiceAPI.ExternalService], store: SettingsStore) {
        self.id = id
        self.name = name
        self.store = store
        identity = DisplayIdentity(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))

        if DisplayServicesAPI.canChangeBrightness(id), let current = DisplayServicesAPI.brightness(id) {
            control = .system
            brightness = current
        } else {
            control = .software
            brightness = store.brightness(for: identity.key) ?? 1
            if CGDisplayIsBuiltin(id) == 0,
                let index = DisplayServiceMatcher.match(identity, in: ddcServices.map(\.identity))
            {
                ddcCandidate = DDCBrightness(service: ddcServices[index].service, name: name)
            }
        }
        Self.log.info(
            "\(name, privacy: .public) [\(self.identity.key, privacy: .public)]: \(self.control.title, privacy: .public)\(self.ddcCandidate == nil ? "" : ", probing DDC", privacy: .public)"
        )
        probeDDC()
    }

    var usesSystemControl: Bool {
        if case .system = control { true } else { false }
    }

    /// How much Brightside's overlay darkens this display for its brightness, before any
    /// inactive-display dimming.
    var overlayLevel: Double {
        switch control {
        case .system: 0
        case .ddc: ExtendedRange.overlay(for: brightness)
        case .software: DimPlanner.softwareLevel(for: brightness)
        }
    }

    func cancelWork() {
        probeTask?.cancel()
        refreshTask?.cancel()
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
            store.setBrightness(value, for: identity.key)
        case .software:
            store.setBrightness(value, for: identity.key)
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
        case .software:
            break
        }
    }

    private func levelForBacklight(_ backlight: Double) -> Double {
        ExtendedRange.level(forBacklight: backlight, remembered: store.brightness(for: identity.key))
    }

    /// Switches to DDC once the monitor proves it answers. Monitors that never answer reads
    /// usually ignore writes too, so they stay on software dimming instead of silently failing.
    private func probeDDC() {
        guard let ddc = ddcCandidate else { return }
        probeTask = Task { [weak self] in
            for delay in Self.ddcProbeDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                guard let reading = await ddc.read() else { continue }
                guard let self, !Task.isCancelled else { return }
                control = .ddc(ddc)
                brightness = levelForBacklight(reading)
                lastHardwareRead = ProcessInfo.processInfo.systemUptime
                Self.log.info(
                    "\(self.name, privacy: .public): using DDC, backlight at \(reading, format: .fixed(precision: 2)), level \(self.brightness, format: .fixed(precision: 3))"
                )
                onExternalChange?()
                return
            }
            if let self {
                Self.log.error("\(self.name, privacy: .public): DDC never answered, staying on software dimming")
            }
        }
    }
}
