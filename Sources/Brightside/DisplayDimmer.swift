import AppKit
import BrightsideCore
import os

/// Owns one overlay per display and fades each toward its target level.
@MainActor
final class DisplayDimmer {
    private struct Overlay {
        let window: OverlayWindow
        var target: Double
        /// Bumped on every fade so an interrupted fade's completion can tell it is stale.
        var generation = 0
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "dimmer")
    private var overlays: [DisplayID: Overlay] = [:]

    /// Moves every display toward `levels[id]`, creating, resizing and removing overlays to
    /// match `screens`. Calling this again with the same targets does nothing.
    func apply(levels: [DisplayID: Double], screens: [DisplayID: NSScreen], duration: TimeInterval) {
        for id in overlays.keys where screens[id] == nil {
            overlays.removeValue(forKey: id)?.window.close()
        }

        for (id, screen) in screens {
            let target = levels[id] ?? 0
            var overlay = overlays[id] ?? Overlay(window: OverlayWindow(frame: screen.frame), target: 0)
            if overlay.window.frame != screen.frame {
                overlay.window.setFrame(screen.frame, display: false)
            }
            guard overlay.target != target else {
                overlays[id] = overlay
                continue
            }
            overlay.target = target
            overlay.generation += 1
            overlays[id] = overlay
            fade(id: id, overlay: overlay, duration: duration)
        }
    }

    func removeAll() {
        for overlay in overlays.values {
            overlay.window.close()
        }
        overlays.removeAll()
    }

    private func fade(id: DisplayID, overlay: Overlay, duration: TimeInterval) {
        let window = overlay.window
        if overlay.target > 0, !window.isVisible {
            window.orderFrontRegardless()
        }
        Self.log.debug(
            "display \(id): fading to \(overlay.target, format: .fixed(precision: 2)) over \(duration, format: .fixed(precision: 2))s")
        window.fade(to: overlay.target, duration: duration) { [weak self] in
            guard let current = self?.overlays[id], current.window === window, current.generation == overlay.generation else { return }
            Self.log.debug("display \(id): showing \(window.presentedLevel, format: .fixed(precision: 2))")
            // Fully clear overlays leave the screen entirely rather than sitting there invisible.
            if current.target == 0 {
                window.orderOut(nil)
            }
        }
    }
}
