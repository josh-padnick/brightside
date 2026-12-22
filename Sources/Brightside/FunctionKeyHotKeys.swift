import AppKit
import BrightsideCore
import Carbon.HIToolbox
import os

/// fn + the brightness keys (that is, F1 and F2) as global shortcuts.
///
/// Unlike the event tap, global shortcuts need no permission, so this works even before
/// Accessibility access is granted. Option-Shift gives fine steps, as with the brightness keys.
/// Registering F1 and F2 takes them away from every other app, so the engine only enables this
/// while the cursor is on a display Brightside handles.
@MainActor
final class FunctionKeyHotKeys {
    typealias Handler = @MainActor (BrightnessDirection, _ fine: Bool) -> Void

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "keys")
    nonisolated private static let signature: OSType = 0x4252_5344  // "BRSD"
    /// Hot key id -> (direction, fine). Brightness down is F1 and up is F2 on Apple keyboards.
    private static let keys: [UInt32: (keyCode: Int, modifiers: Int, direction: BrightnessDirection, fine: Bool)] = [
        1: (kVK_F1, 0, .down, false),
        2: (kVK_F2, 0, .up, false),
        3: (kVK_F1, optionKey | shiftKey, .down, true),
        4: (kVK_F2, optionKey | shiftKey, .up, true),
    ]

    private let handler: Handler
    private var eventHandler: EventHandlerRef?
    private var registered: [EventHotKeyRef] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var isEnabled: Bool {
        get { !registered.isEmpty }
        set { newValue ? enable() : disable() }
    }

    private func enable() {
        guard registered.isEmpty else { return }
        installEventHandlerIfNeeded()
        for (id, key) in Self.keys.sorted(by: { $0.key < $1.key }) {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(key.keyCode), UInt32(key.modifiers), EventHotKeyID(signature: Self.signature, id: id),
                GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered.append(ref)
            } else {
                Self.log.error("couldn't register fn-key shortcut \(id) (status \(status))")
            }
        }
    }

    private func disable() {
        registered.forEach { UnregisterEventHotKey($0) }
        registered.removeAll()
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(), functionKeyHotKeyCallback, 1, &spec, Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler)
    }

    fileprivate func handle(id: UInt32) {
        guard let key = Self.keys[id] else { return }
        Self.log.info("fn-key shortcut \(id) pressed")
        handler(key.direction, key.fine)
    }

    nonisolated fileprivate static func id(of event: EventRef?) -> UInt32? {
        var hotKey = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
        guard status == noErr, hotKey.signature == signature else { return nil }
        return hotKey.id
    }
}

/// Carbon delivers hot key events on the main thread.
private func functionKeyHotKeyCallback(_: EventHandlerCallRef?, event: EventRef?, userInfo: UnsafeMutableRawPointer?) -> OSStatus {
    guard let userInfo, let id = FunctionKeyHotKeys.id(of: event) else { return OSStatus(eventNotHandledErr) }
    nonisolated(unsafe) let pointer = userInfo
    MainActor.assumeIsolated {
        Unmanaged<FunctionKeyHotKeys>.fromOpaque(pointer).takeUnretainedValue().handle(id: id)
    }
    return noErr
}
