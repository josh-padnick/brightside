import AppKit

/// Calls `onMove` whenever the cursor may have moved.
///
/// Mouse events give instant updates and need no special permissions. A slow poll catches
/// movement that produces no events, such as Universal Control or a program warping the
/// cursor to another display.
@MainActor
final class CursorTracker {
    private static let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    private static let pollInterval: TimeInterval = 0.25

    private let onMove: @MainActor () -> Void
    private var monitors: [Any] = []
    private var pollTimer: Timer?

    init(onMove: @escaping @MainActor () -> Void) {
        self.onMove = onMove
    }

    func start() {
        guard monitors.isEmpty else { return }
        let onMove = onMove
        let global = NSEvent.addGlobalMonitorForEvents(matching: Self.events) { _ in
            MainActor.assumeIsolated(onMove)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: Self.events) { event in
            MainActor.assumeIsolated(onMove)
            return event
        }
        monitors = [global, local].compactMap { $0 }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { _ in
            MainActor.assumeIsolated(onMove)
        }
        timer.tolerance = Self.pollInterval / 2
        // .common keeps polling while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
