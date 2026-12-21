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
/// has granted Accessibility access. Because an active tap sits in front of every keystroke on
/// the system, it runs on its own thread and decides from a snapshot (`routing`) without ever
/// waiting on the main thread: a busy main thread must not delay anyone's typing. Only the
/// brightness change itself is handed to the main thread, asynchronously.
final class BrightnessKeyTap: @unchecked Sendable {
    /// Called on the main thread for each press or repeat that Brightside owns.
    typealias Handler = @MainActor (DisplayID, BrightnessDirection, _ fine: Bool) -> Void

    /// Who a key press belongs to, decided once at key-down so its repeats and release go to the
    /// same place even if the cursor moves mid-press.
    private enum Owner {
        case brightside(DisplayID)
        case system
    }

    /// Only touched under `state`'s lock. The CF handles are safe to share across threads for
    /// the calls made here (enable, invalidate, stop), which is why this is unchecked.
    private struct State: @unchecked Sendable {
        var routing = KeyRouting()
        var owners: [BrightnessDirection: Owner] = [:]
        var tap: CFMachPort?
        var runLoop: CFRunLoop?
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "keys")

    private let handler: Handler
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var routing: KeyRouting {
        get { state.withLock { $0.routing } }
        set { state.withLock { $0.routing = newValue } }
    }

    /// Whether the tap exists and macOS hasn't disabled it.
    var isRunning: Bool {
        guard let tap = state.withLock({ $0 }).tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Starts intercepting on a dedicated thread. Returns false if macOS refused, almost always
    /// for lack of Accessibility access.
    @discardableResult
    func start() -> Bool {
        if state.withLock({ $0.tap != nil }) {
            return true
        }
        let mask: CGEventMask =
            1 << CGEventMask(BrightnessKeyDecoder.systemDefinedEventType)
            | 1 << CGEventMask(CGEventType.keyDown.rawValue)
            | 1 << CGEventMask(CGEventType.keyUp.rawValue)
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: brightnessKeyTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        else {
            Self.log.error("event tap refused; Accessibility access is probably missing")
            return false
        }

        nonisolated(unsafe) let port = tap
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            self?.state.withLock { $0.runLoop = runLoop }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Brightside brightness key tap"
        thread.qualityOfService = .userInteractive
        state.withLock { $0.tap = port }
        thread.start()
        ready.wait()
        Self.log.info("brightness key tap started")
        return true
    }

    func stop() {
        let handles = state.withLock { state in
            defer {
                state.tap = nil
                state.runLoop = nil
                state.owners.removeAll()
            }
            return state
        }
        if let tap = handles.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop = handles.runLoop {
            CFRunLoopStop(runLoop)
        }
    }

    /// Runs on the tap thread. Returns true to swallow the event.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout:
            // The tap took too long and macOS bypassed it. Nothing here blocks, so this is rare;
            // turn it back on.
            Self.log.error("event tap timed out; re-enabling")
            if let tap = state.withLock({ $0 }).tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        case .tapDisabledByUserInput:
            // macOS disabled the tap on purpose, e.g. for secure input or revoked permission.
            // The engine's permission check decides whether to restart it.
            Self.log.info("event tap disabled by the system")
            state.withLock { $0.owners.removeAll() }
            return false
        default:
            break
        }

        guard let press = decode(type: type, event: event) else { return false }
        let location = event.location
        let owner: Owner = state.withLock { state in
            guard state.routing.enabled else {
                state.owners[press.direction] = nil
                return .system
            }
            // Decide on key-down; repeats and the release follow that decision.
            if (press.isDown && !press.isRepeat) || state.owners[press.direction] == nil {
                let display = state.routing.handled.first { $0.bounds.contains(location) }
                state.owners[press.direction] = display.map { .brightside($0.id) } ?? .system
            }
            let owner = state.owners[press.direction] ?? .system
            if !press.isDown {
                state.owners[press.direction] = nil
            }
            return owner
        }

        guard case .brightside(let id) = owner else { return false }
        if press.isDown {
            let fine = event.flags.contains(.maskAlternate) && event.flags.contains(.maskShift)
            let handler = handler
            DispatchQueue.main.async {
                handler(id, press.direction, fine)
            }
        }
        return true
    }

    private func decode(type: CGEventType, event: CGEvent) -> BrightnessKeyPress? {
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

/// The C callback, on the tap thread.
private func brightnessKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<BrightnessKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
}
