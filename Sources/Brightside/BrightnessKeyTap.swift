import AppKit
import BrightsideCore
import os

/// Intercepts the keyboard's brightness keys before the system acts on them.
///
/// Swallowing an event requires an active event tap, which macOS allows only for apps the user
/// has granted Accessibility access.
@MainActor
final class BrightnessKeyTap {
    /// Returns true if Brightside handled the key, in which case the system never sees it.
    typealias Handler = @MainActor (BrightnessKeyPress, NSEvent.ModifierFlags) -> Bool

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "keys")

    private let handler: Handler
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var isRunning: Bool { tap != nil }

    /// Starts intercepting. Returns false if macOS refused, almost always for lack of permission.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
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
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        Self.log.info("brightness key tap started")
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS disables taps that are slow or when secure input toggles. Turn it back on.
            Self.log.info("event tap was disabled (\(type.rawValue)); re-enabling")
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        case .keyDown, .keyUp:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            guard
                let press = BrightnessKeyDecoder.decodeKey(
                    keyCode: keyCode,
                    isDown: type == .keyDown,
                    isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            else { return false }
            return handler(press, NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)))
        default:
            guard type.rawValue == UInt32(BrightnessKeyDecoder.systemDefinedEventType),
                let nsEvent = NSEvent(cgEvent: event),
                let press = BrightnessKeyDecoder.decodeSystemDefined(subtype: Int(nsEvent.subtype.rawValue), data1: nsEvent.data1)
            else { return false }
            return handler(press, nsEvent.modifierFlags)
        }
    }
}

/// The C callback. The tap's run loop source is on the main run loop, so this runs on the main
/// thread.
private func brightnessKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    // Both values stay on the main thread; they only cross into the main actor's isolation.
    nonisolated(unsafe) let tapPointer = userInfo
    nonisolated(unsafe) let tappedEvent = event
    let swallow = MainActor.assumeIsolated {
        Unmanaged<BrightnessKeyTap>.fromOpaque(tapPointer).takeUnretainedValue().handle(type: type, event: tappedEvent)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
