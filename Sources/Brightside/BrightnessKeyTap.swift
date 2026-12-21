import AppKit
import BrightsideCore
import os

/// Which displays the brightness keys should go to, as the tap thread sees it.
struct KeyRouting: Sendable {
    var enabled = false
    /// Displays Brightside adjusts, with their bounds in CoreGraphics global coordinates (origin
    /// at the top-left of the main display), the same space as event locations. Brightness keys
    /// over any other display pass through to macOS.
    var handled: [(id: DisplayID, bounds: CGRect)] = []
}

/// Intercepts the keyboard's brightness keys before the system acts on them.
///
/// Swallowing an event requires an active event tap, which macOS allows only for apps the user
/// has granted Accessibility access. An active tap sits in front of every keystroke on the
/// system, so it runs on its own thread and decides from a snapshot (`routing`) without ever
/// waiting on the main thread: a busy main thread must not delay anyone's typing. Events are
/// classified by key code only; anything that isn't a brightness key passes through unchanged.
/// Only the brightness change itself is handed to the main thread, asynchronously.
///
/// Start and stop are called on the main thread.
final class BrightnessKeyTap: @unchecked Sendable {
    /// Called on the main thread for each press or repeat that Brightside owns.
    typealias Handler = @MainActor (DisplayID, BrightnessDirection, _ fine: Bool) -> Void

    fileprivate static let log = Logger(subsystem: "app.brightside.Brightside", category: "keys")

    private let handler: Handler
    private let routingState = OSAllocatedUnfairLock(initialState: KeyRouting())
    /// The running installation, if any. Main thread only.
    private var installation: Installation?

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var routing: KeyRouting {
        get { routingState.withLock { $0 } }
        set { routingState.withLock { $0 = newValue } }
    }

    /// Whether a tap is installed and macOS hasn't disabled it.
    var isRunning: Bool {
        installation?.isEnabled ?? false
    }

    /// Starts intercepting on a dedicated thread. Returns false if macOS refused, almost always
    /// for lack of Accessibility access.
    @discardableResult
    func start() -> Bool {
        if installation != nil {
            return true
        }
        guard let installation = Installation(owner: self) else {
            Self.log.error("event tap refused")
            return false
        }
        self.installation = installation
        Self.log.info("brightness key tap started")
        return true
    }

    func stop() {
        installation?.stop()
        installation = nil
    }

    fileprivate func route(_ press: BrightnessKeyPress, at location: CGPoint, ownership: inout KeyOwnership) -> KeyOwnership.Decision {
        let routing = routing
        return ownership.route(press) {
            guard routing.enabled else { return nil }
            return routing.handled.first { $0.bounds.contains(location) }?.id
        }
    }

    fileprivate func deliver(_ id: DisplayID, _ direction: BrightnessDirection, fine: Bool, from installation: Installation) {
        let handler = handler
        DispatchQueue.main.async {
            // Drop adjustments queued by a tap that has since been stopped.
            guard installation.isActive else { return }
            handler(id, direction, fine)
        }
    }

    /// One tap and the thread running it. A restart creates a new installation, so a callback or
    /// queued adjustment from an old one can always tell it's stale.
    fileprivate final class Installation: @unchecked Sendable {
        /// Only touched under `state`'s lock. The CF handles are safe to share across threads for
        /// the calls made here (enable, invalidate, stop), which is why this is unchecked.
        private struct State: @unchecked Sendable {
            var active = true
            var ownership = KeyOwnership()
            var port: CFMachPort?
            var runLoop: CFRunLoop?
        }

        private let owner: BrightnessKeyTap
        private let state = OSAllocatedUnfairLock(initialState: State())

        init?(owner: BrightnessKeyTap) {
            self.owner = owner
            let mask: CGEventMask =
                1 << CGEventMask(BrightnessKeyDecoder.systemDefinedEventType)
                | 1 << CGEventMask(CGEventType.keyDown.rawValue)
                | 1 << CGEventMask(CGEventType.keyUp.rawValue)
            // The thread below keeps `self` alive until its run loop exits, so this unretained
            // pointer stays valid for every callback.
            guard
                let port = CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                    callback: brightnessKeyTapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
            else { return nil }
            nonisolated(unsafe) let tapPort = port
            state.withLock { $0.port = tapPort }

            let ready = DispatchSemaphore(value: 0)
            let thread = Thread { [self] in
                nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
                let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tapPort, 0)
                CFRunLoopAddSource(runLoop, source, .commonModes)
                let active = state.withLock { state in
                    state.runLoop = runLoop
                    return state.active
                }
                if active {
                    CGEvent.tapEnable(tap: tapPort, enable: true)
                }
                ready.signal()
                if active {
                    CFRunLoopRun()
                }
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
            }
            thread.name = "Brightside brightness key tap"
            thread.qualityOfService = .userInteractive
            thread.start()
            // The thread signals almost immediately; if it somehow doesn't, give up on this tap
            // rather than hang the app.
            guard ready.wait(timeout: .now() + 2) == .success else {
                stop()
                return nil
            }
        }

        var isActive: Bool {
            state.withLock { $0.active }
        }

        var isEnabled: Bool {
            let handles = state.withLock { $0 }
            guard handles.active, let port = handles.port else { return false }
            return CGEvent.tapIsEnabled(tap: port)
        }

        func stop() {
            let handles = state.withLock { state in
                state.active = false
                state.ownership.reset()
                return state
            }
            if let port = handles.port {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            if let runLoop = handles.runLoop {
                CFRunLoopStop(runLoop)
            }
        }

        /// Runs on the tap thread. Returns true to swallow the event.
        func handle(type: CGEventType, event: CGEvent) -> Bool {
            switch type {
            case .tapDisabledByTimeout:
                // macOS bypassed the tap for being slow. Nothing here blocks, so this is rare;
                // turn it back on unless the tap is being stopped.
                let handles = state.withLock { $0 }
                if handles.active, let port = handles.port {
                    BrightnessKeyTap.log.error("event tap timed out; re-enabling")
                    CGEvent.tapEnable(tap: port, enable: true)
                }
                return false
            case .tapDisabledByUserInput:
                // macOS disabled the tap on purpose, e.g. for secure input or revoked access.
                // The engine's periodic check decides whether to start a new one.
                BrightnessKeyTap.log.info("event tap disabled by the system")
                state.withLock { $0.ownership.reset() }
                return false
            default:
                break
            }

            guard let press = Self.decode(type: type, event: event) else { return false }
            let location = event.location
            let decision: KeyOwnership.Decision? = state.withLock { state in
                guard state.active else { return nil }
                return owner.route(press, at: location, ownership: &state.ownership)
            }
            guard case .brightside(let id) = decision else { return false }
            if press.isDown {
                let fine = event.flags.contains(.maskAlternate) && event.flags.contains(.maskShift)
                owner.deliver(id, press.direction, fine: fine, from: self)
            }
            return true
        }

        /// Recognizes brightness keys by key code or media-key type; reads nothing else.
        private static func decode(type: CGEventType, event: CGEvent) -> BrightnessKeyPress? {
            switch type {
            case .keyDown, .keyUp:
                return BrightnessKeyDecoder.decodeKey(
                    keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                    isDown: type == .keyDown,
                    isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            default:
                guard type.rawValue == UInt32(BrightnessKeyDecoder.systemDefinedEventType), let nsEvent = NSEvent(cgEvent: event) else {
                    return nil
                }
                return BrightnessKeyDecoder.decodeSystemDefined(subtype: Int(nsEvent.subtype.rawValue), data1: nsEvent.data1)
            }
        }
    }
}

/// The C callback, on the tap thread.
private func brightnessKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let installation = Unmanaged<BrightnessKeyTap.Installation>.fromOpaque(userInfo).takeUnretainedValue()
    return installation.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
}
