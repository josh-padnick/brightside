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
        /// Access is granted, but macOS still refused the event tap.
        case unavailable
        case active
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "engine")
    /// How often to re-check Accessibility access, the key tap and gamma, which can each change
    /// behind Brightside's back.
    private static let maintenanceInterval: TimeInterval = 2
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
    private var maintenanceTimer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var lastCursorDisplay: DisplayID?
    /// Identities seen on two connected displays at once this session.
    private var ambiguousIdentities: Set<DisplayIdentity> = []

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
        keyTap = BrightnessKeyTap { [weak self] id, direction, fine in
            self?.adjust(displayID: id, direction, fine: fine)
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

        let timer = Timer(timeInterval: Self.maintenanceInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateKeyAccess(prompt: false)
                self?.dimmer.reassert()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        maintenanceTimer = timer
    }

    func stop() {
        tracker?.stop()
        tracker = nil
        keyTap?.stop()
        functionKeys?.isEnabled = false
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        scheduledDeadline = nil
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        displays.forEach { $0.invalidate() }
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
            updateKeyRouting()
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

    /// Asks for Accessibility access afresh.
    ///
    /// Access is tied to the app's signature, and an ad-hoc signature changes with every build.
    /// After a rebuild, System Settings still shows Brightside switched on, but that entry is for
    /// the old build: macOS treats this one as untrusted and won't prompt while the entry exists.
    /// Clearing Brightside's own entry first (which needs no admin rights) brings the prompt back
    /// and makes the switch in System Settings show the truth.
    func openAccessibilitySettings() {
        if !AXIsProcessTrusted(), let bundleID = Bundle.main.bundleIdentifier {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", bundleID]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            do {
                try reset.run()
                reset.waitUntilExit()
                Self.log.info("accessibility: cleared outdated entry (status \(reset.terminationStatus))")
            } catch {
                Self.log.error("accessibility: couldn't clear outdated entry: \(error.localizedDescription, privacy: .public)")
            }
        }
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// A brightness key the event tap claimed for `id`.
    private func adjust(displayID id: DisplayID, _ direction: BrightnessDirection, fine: Bool) {
        guard settings.keysFollowCursor, let display = displays.first(where: { $0.id == id }) else { return }
        adjust(display, direction, fine: fine)
    }

    /// fn + brightness keys, which work without Accessibility access.
    private func adjustDisplayUnderCursor(_ direction: BrightnessDirection, fine: Bool) {
        guard settings.keysFollowCursor, let display = displayUnderCursor() else {
            Self.log.error("fn + brightness key ignored: no display under the cursor")
            return
        }
        adjust(display, direction, fine: fine)
    }

    private func adjust(_ display: ManagedDisplay, _ direction: BrightnessDirection, fine: Bool) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display.id }) else {
            Self.log.error("brightness key ignored: display \(display.id) has no screen")
            return
        }
        display.refreshFromHardware()
        let previous = display.brightness
        let next = BrightnessStepper.step(from: previous, direction: direction, size: settings.stepSize, fine: fine)
        Self.log.info(
            "display \(display.id): key \(previous, format: .fixed(precision: 3)) -> \(next, format: .fixed(precision: 3))")
        display.set(next)
        if !display.usesSystemControl {
            refresh(duration: Self.softwareStepFade)
        }
        hud.show(
            level: next, previous: previous, segments: settings.stepSize.steps, displayID: display.id, displayName: display.name,
            on: screen)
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

    /// Tells the key tap which displays to claim the brightness keys for.
    private func updateKeyRouting() {
        keyTap?.routing = KeyRouting(
            enabled: settings.keysFollowCursor,
            handled: displays.filter { !letSystemHandle($0) }.map { ($0.id, CGDisplayBounds($0.id)) })
    }

    // MARK: Accessibility permission

    /// Reconciles the key tap with the setting and with Accessibility access, which the user can
    /// grant or revoke at any time. Called on changes and periodically.
    private func updateKeyAccess(prompt: Bool) {
        guard let keyTap else { return }
        let previous = keyAccess
        if !settings.keysFollowCursor {
            keyTap.stop()
            keyAccess = .off
        } else if AXIsProcessTrusted() {
            if !keyTap.isRunning {
                // Not started yet, or macOS disabled it; start afresh.
                keyTap.stop()
                keyTap.start()
            }
            keyAccess = keyTap.isRunning ? .active : .unavailable
        } else {
            keyTap.stop()
            keyAccess = .needsPermission
            if prompt {
                // Shows the system's "would like to control this computer" prompt.
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        }
        if keyAccess != previous {
            Self.log.info("brightness keys: \(String(describing: self.keyAccess), privacy: .public)")
            onChange?()
        }
    }

    // MARK: Displays and focus

    /// Rebuilds the display list. Apple displays are kept as they are; external monitors are
    /// matched to DDC channels afresh, since a reconnect or wake can change which channel reaches
    /// which monitor.
    private func reloadDisplays() {
        var screens: [(id: DisplayID, name: String, identity: DisplayIdentity)] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID, !screens.contains(where: { $0.id == id }) else { continue }
            let identity = DisplayIdentity(
                vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
            screens.append((id, screen.localizedName, identity))
        }

        // Stop old DDC workers first, before registry discovery, so none keeps talking over a
        // channel that may now reach a different monitor. Remember their in-memory brightness so
        // a display that stayed connected keeps it.
        let kept = displays.filter { display in
            display.usesSystemControl && screens.contains { $0.id == display.id && $0.identity == display.identity }
        }
        var carried: [DisplayID: (identity: DisplayIdentity, brightness: Double)] = [:]
        for display in displays where !kept.contains(where: { $0 === display }) {
            display.invalidate()
            carried[display.id] = (display.identity, display.brightness)
        }

        // An identity shared by two connected displays can't be saved per display; once seen, it
        // stays session-only so a later reconnect can't inherit the other one's saved level.
        for screen in screens where screens.filter({ $0.identity == screen.identity }).count > 1 {
            ambiguousIdentities.insert(screen.identity)
        }

        let services = IOAVServiceAPI.externalServices()
        let external = screens.filter { CGDisplayIsBuiltin($0.id) == 0 }
        let assignment = DisplayServiceMatcher.assign(external.map(\.identity), to: services.map(\.identity))
        var serviceFor: [DisplayID: CFTypeRef] = [:]
        for (index, display) in external.enumerated() {
            if let match = assignment[index] {
                serviceFor[display.id] = services[match].service
            }
        }

        var next: [ManagedDisplay] = []
        for screen in screens {
            if let existing = kept.first(where: { $0.id == screen.id }) {
                next.append(existing)
                continue
            }
            let previous = carried[screen.id].flatMap { $0.identity == screen.identity ? $0.brightness : nil }
            let display = ManagedDisplay(
                id: screen.id, name: screen.name, identity: screen.identity, ddcService: serviceFor[screen.id],
                remembersBrightness: !ambiguousIdentities.contains(screen.identity), sessionBrightness: previous, store: store)
            display.onExternalChange = { [weak self] in
                self?.refresh(duration: 0)
                self?.onChange?()
            }
            next.append(display)
        }
        displays = next
        updateKeyRouting()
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
            softwareDim[display.id] = display.softwareDimLevel
        }
        let levels = DimPlanner.levels(for: frames.map(\.id), focused: focused, settings: settings, softwareDim: softwareDim)
        dimmer.apply(levels: levels, screens: screens, duration: duration ?? settings.fadeSpeed.duration)
    }

    private func displaysChanged() {
        debouncer.reset()
        reloadDisplays()
        // Gamma tables may have been reset or resized; start from the system's current ones.
        dimmer.removeAll()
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
