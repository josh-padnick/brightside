import AppKit
import ApplicationServices
import BrightsideCore
import os

/// Connects the cursor, the keyboard's brightness keys, the connected displays and settings.
@MainActor
final class BrightsideEngine {
    enum KeyAccess {
        /// Brightness keys behave as macOS normally does.
        case off
        /// The user wants keys to follow the cursor, but Accessibility access isn't granted yet.
        case needsPermission
        case active
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "engine")
    private static let permissionPollInterval: TimeInterval = 1.5
    /// A key-driven change to software brightness gets a short fade so steps don't look jumpy.
    private static let softwareStepFade: TimeInterval = 0.12

    private let store: SettingsStore
    private let dimmer = DisplayDimmer()
    private let hud = BrightnessHUD()
    private var keyTap: BrightnessKeyTap?
    private var functionKeys: FunctionKeyHotKeys?
    private var tracker: CursorTracker?
    private var debouncer: FocusDebouncer
    private var deadlineTimer: Timer?
    private var scheduledDeadline: TimeInterval?
    private var permissionTimer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var lastCursorDisplay: DisplayID?

    private(set) var settings: BrightsideSettings
    /// Connected displays, in `NSScreen.screens` order.
    private(set) var displays: [ManagedDisplay] = []
    private(set) var keyAccess: KeyAccess = .off

    /// Called whenever something the menu or menu bar icon shows may have changed.
    var onChange: (() -> Void)?

    init(store: SettingsStore) {
        self.store = store
        let settings = store.load()
        self.settings = settings
        debouncer = FocusDebouncer(delay: settings.switchDelay.seconds)
    }

    func start() {
        keyTap = BrightnessKeyTap { [weak self] press, modifiers in
            self?.handleBrightnessKey(press, modifiers: modifiers) ?? false
        }
        functionKeys = FunctionKeyHotKeys { [weak self] direction, fine in
            self?.adjustDisplayUnderCursor(direction, fine: fine)
        }
        reloadDisplays()

        let tracker = CursorTracker { [weak self] in self?.refresh() }
        tracker.start()
        self.tracker = tracker

        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSApplication.didChangeScreenParametersNotification, on: .default) { $0.displaysChanged() }
        observe(NSWorkspace.didWakeNotification, on: workspace) { $0.displaysChanged() }
        observe(NSWorkspace.screensDidWakeNotification, on: workspace) { $0.displaysChanged() }

        updateKeyAccess(prompt: true)
        refresh()
    }

    func stop() {
        tracker?.stop()
        tracker = nil
        keyTap?.stop()
        functionKeys?.isEnabled = false
        permissionTimer?.invalidate()
        permissionTimer = nil
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        scheduledDeadline = nil
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        displays.forEach { $0.cancelWork() }
        dimmer.removeAll()
    }

    // MARK: Settings

    func update(_ change: (inout BrightsideSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        var withOldLevel = next
        withOldLevel.dimLevel = settings.dimLevel
        let onlyLevelChanged = withOldLevel == settings
        let keysChanged = next.keysFollowCursor != settings.keysFollowCursor
        settings = next
        store.save(next)
        debouncer.delay = next.switchDelay.seconds
        if keysChanged {
            updateKeyAccess(prompt: true)
            updateFunctionKeys()
        }
        // Dragging the level slider should track the slider exactly, not lag behind a fade.
        refresh(duration: onlyLevelChanged ? 0 : nil)
        onChange?()
    }

    // MARK: Brightness

    /// Sets a display's brightness, e.g. from a menu slider.
    func setBrightness(_ value: Double, for id: DisplayID) {
        guard let display = displays.first(where: { $0.id == id }) else { return }
        display.set(value)
        if !display.usesSystemControl {
            refresh(duration: 0)
        }
    }

    /// Re-reads brightness that may have changed outside Brightside, before showing the menu.
    func refreshBrightness() {
        displays.forEach { $0.refreshFromHardware() }
    }

    func openAccessibilitySettings() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The brightness keys, seen by the event tap. Returns true to swallow the key.
    private func handleBrightnessKey(_ press: BrightnessKeyPress, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard settings.keysFollowCursor, let display = displayUnderCursor(), !letSystemHandle(display) else { return false }
        // Swallow releases too, so the system never sees half of a key press.
        if press.isDown {
            adjust(display, press.direction, fine: modifiers.contains(.option) && modifiers.contains(.shift))
        }
        return true
    }

    /// fn + brightness keys, which work without Accessibility access.
    private func adjustDisplayUnderCursor(_ direction: BrightnessDirection, fine: Bool) {
        guard settings.keysFollowCursor, let display = displayUnderCursor() else { return }
        adjust(display, direction, fine: fine)
    }

    private func adjust(_ display: ManagedDisplay, _ direction: BrightnessDirection, fine: Bool) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display.id }) else { return }
        display.refreshFromHardware()
        let next = BrightnessStepper.step(from: display.brightness, direction: direction, fine: fine)
        display.set(next)
        if !display.usesSystemControl {
            refresh(duration: Self.softwareStepFade)
        }
        hud.show(level: next, displayName: display.name, on: screen)
        Self.log.info(
            "\(display.name, privacy: .public): \(direction == .up ? "up" : "down", privacy: .public) to \(next, format: .fixed(precision: 3)) (\(display.control.title, privacy: .public), overlay \(display.overlayLevel, format: .fixed(precision: 2)))"
        )
    }

    private func displayUnderCursor() -> ManagedDisplay? {
        let id = FocusResolver.display(containing: NSEvent.mouseLocation, in: displayFrames())
        return displays.first { $0.id == id }
    }

    /// Claims F1 and F2 only while the cursor is on a display Brightside handles, so fn+F1 and
    /// fn+F2 keep working as F1 and F2 everywhere else.
    private func updateFunctionKeys() {
        let wanted = settings.keysFollowCursor && displayUnderCursor().map { !letSystemHandle($0) } == true
        if functionKeys?.isEnabled != wanted {
            functionKeys?.isEnabled = wanted
            Self.log.info("fn + brightness keys: \(wanted ? "on" : "off", privacy: .public)")
        }
    }

    /// The laptop's own display is left to macOS, which already adjusts it with its native
    /// indicator, steps and auto-brightness behavior. Brightside only steps in when another Apple
    /// display is connected, since the system might then adjust that one instead.
    private func letSystemHandle(_ display: ManagedDisplay) -> Bool {
        CGDisplayIsBuiltin(display.id) != 0
            && display.usesSystemControl
            && !displays.contains { $0 !== display && $0.usesSystemControl }
    }

    // MARK: Accessibility permission

    private func updateKeyAccess(prompt: Bool) {
        guard let keyTap else { return }
        let previous = keyAccess
        if !settings.keysFollowCursor {
            keyTap.stop()
            permissionTimer?.invalidate()
            permissionTimer = nil
            keyAccess = .off
        } else if AXIsProcessTrusted(), keyTap.start() {
            permissionTimer?.invalidate()
            permissionTimer = nil
            keyAccess = .active
        } else {
            keyAccess = .needsPermission
            if prompt {
                // Shows the system's "would like to control this computer" prompt.
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            if permissionTimer == nil {
                let timer = Timer(timeInterval: Self.permissionPollInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateKeyAccess(prompt: false) }
                }
                RunLoop.main.add(timer, forMode: .common)
                permissionTimer = timer
            }
        }
        if keyAccess != previous {
            Self.log.info("brightness keys: \(String(describing: self.keyAccess), privacy: .public)")
            onChange?()
        }
    }

    // MARK: Displays and focus

    private func reloadDisplays() {
        let screens = NSScreen.screens
        let ddcServices = IOAVServiceAPI.externalServices()
        var kept: [ManagedDisplay] = []
        for screen in screens {
            guard let id = screen.displayID, !kept.contains(where: { $0.id == id }) else { continue }
            let identity = DisplayIdentity(
                vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
            if let existing = displays.first(where: { $0.id == id && $0.identity == identity }) {
                kept.append(existing)
                continue
            }
            let display = ManagedDisplay(id: id, name: screen.localizedName, ddcServices: ddcServices, store: store)
            display.onExternalChange = { [weak self] in
                self?.refresh(duration: 0)
                self?.onChange?()
            }
            kept.append(display)
        }
        for display in displays where !kept.contains(where: { $0 === display }) {
            display.cancelWork()
        }
        displays = kept
        updateFunctionKeys()
        onChange?()
    }

    private func displayFrames() -> [DisplayFrame] {
        NSScreen.screens.compactMap { screen in
            screen.displayID.map { DisplayFrame(id: $0, frame: screen.frame) }
        }
    }

    func refresh(duration: TimeInterval? = nil) {
        var screens: [DisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let id = screen.displayID, screens[id] == nil {
                screens[id] = screen
            }
        }
        let frames = displayFrames()
        let now = ProcessInfo.processInfo.systemUptime
        let underCursor = FocusResolver.display(containing: NSEvent.mouseLocation, in: frames)
        if underCursor != lastCursorDisplay {
            lastCursorDisplay = underCursor
            // Catch up on changes made with the monitor's own buttons before the user reaches for
            // the keys.
            displays.first { $0.id == underCursor }?.refreshFromHardware()
            updateFunctionKeys()
        }
        let focused = debouncer.observe(underCursor, at: now)
        scheduleDeadline(debouncer.pendingDeadline, now: now)

        var softwareDim: [DisplayID: Double] = [:]
        for display in displays {
            softwareDim[display.id] = display.overlayLevel
        }
        let levels = DimPlanner.levels(for: frames.map(\.id), focused: focused, settings: settings, softwareDim: softwareDim)
        dimmer.apply(levels: levels, screens: screens, duration: duration ?? settings.fadeSpeed.duration)
    }

    private func displaysChanged() {
        debouncer.reset()
        reloadDisplays()
        refresh(duration: 0)
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter, perform: @escaping @MainActor (BrightsideEngine) -> Void)
    {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                perform(self)
            }
        }
        observers.append((center, token))
    }

    /// Re-checks when a pending focus switch is due, so it happens even if the cursor stops dead.
    private func scheduleDeadline(_ deadline: TimeInterval?, now: TimeInterval) {
        guard deadline != scheduledDeadline else { return }
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        scheduledDeadline = deadline
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(deadline - now, 0) + 0.005, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduledDeadline = nil
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        deadlineTimer = timer
    }
}

extension NSScreen {
    var displayID: DisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
