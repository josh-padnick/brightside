import AppKit
import BrightsideCore
import os

/// Fades each display toward a target dim level (0 = untouched, 1 = black).
///
/// Dimming uses the display's gamma table where possible. Displays without one (AirPlay,
/// Sidecar, DisplayLink) fall back to a click-through overlay window, which can briefly drop out
/// during full screen transitions.
@MainActor
final class DisplayDimmer {
    private enum Mechanism {
        case gamma(GammaChannel)
        case overlay(OverlayWindow)
    }

    private struct Dimmed {
        let mechanism: Mechanism
        var target: Double = 0
        /// The level currently on screen, for gamma fades.
        var current: Double = 0
        var fadeFrom: Double = 0
        var fadeStart: TimeInterval = 0
        var fadeDuration: TimeInterval = 0
        /// Bumped on every overlay fade so an interrupted fade's completion can tell it's stale.
        var generation = 0

        var isFading: Bool {
            if case .gamma = mechanism { current != target } else { false }
        }
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "dimmer")
    private static let frameInterval: TimeInterval = 1.0 / 60

    private var displays: [DisplayID: Dimmed] = [:]
    private var fadeTimer: Timer?

    /// Moves every display toward `levels[id]`. Calling this again with the same targets does
    /// nothing.
    func apply(levels: [DisplayID: Double], screens: [DisplayID: NSScreen], duration: TimeInterval) {
        for id in displays.keys where screens[id] == nil {
            release(displays.removeValue(forKey: id))
        }
        let now = ProcessInfo.processInfo.systemUptime
        for (id, screen) in screens {
            let target = min(max(levels[id] ?? 0, 0), 1)
            var dimmed = displays[id] ?? Dimmed(mechanism: makeMechanism(for: id, screen: screen))
            if case .overlay(let window) = dimmed.mechanism, window.frame != screen.frame {
                window.setFrame(screen.frame, display: false)
            }
            guard dimmed.target != target else {
                displays[id] = dimmed
                continue
            }
            Self.log.debug(
                "display \(id): fading to \(target, format: .fixed(precision: 3)) over \(duration, format: .fixed(precision: 2))s")
            dimmed.target = target
            switch dimmed.mechanism {
            case .gamma:
                dimmed.fadeFrom = dimmed.current
                dimmed.fadeStart = now
                dimmed.fadeDuration = duration
                displays[id] = dimmed
            case .overlay(let window):
                dimmed.generation += 1
                displays[id] = dimmed
                fadeOverlay(id: id, window: window, to: target, generation: dimmed.generation, duration: duration)
            }
        }
        stepGammaFades()
    }

    /// Re-applies gamma that macOS reset behind our back, e.g. after sleep or a display mode
    /// change. Cheap enough to call periodically.
    func reassert() {
        for dimmed in displays.values {
            guard case .gamma(let channel) = dimmed.mechanism, dimmed.current > 0, !dimmed.isFading, !channel.isIntact else { continue }
            Self.log.info("gamma was reset; re-applying")
            channel.apply(factor: 1 - dimmed.current)
        }
    }

    /// Restores every display.
    func removeAll() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        for id in Array(displays.keys) {
            release(displays.removeValue(forKey: id))
        }
    }

    // MARK: Mechanisms

    private func makeMechanism(for id: DisplayID, screen: NSScreen) -> Mechanism {
        if let channel = GammaChannel(display: id), channel.apply(factor: 1) {
            return .gamma(channel)
        }
        Self.log.info("display \(id): no gamma table, dimming with an overlay")
        return .overlay(OverlayWindow(frame: screen.frame))
    }

    private func release(_ dimmed: Dimmed?) {
        switch dimmed?.mechanism {
        case .gamma(let channel): channel.apply(factor: 1)
        case .overlay(let window): window.close()
        case nil: break
        }
    }

    // MARK: Gamma fades

    /// Advances every gamma fade by one frame, and keeps a frame timer running while any fade is
    /// in progress.
    private func stepGammaFades() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, var dimmed) in displays {
            guard case .gamma(let channel) = dimmed.mechanism, dimmed.isFading else { continue }
            let progress = dimmed.fadeDuration > 0 ? min((now - dimmed.fadeStart) / dimmed.fadeDuration, 1) : 1
            dimmed.current = progress >= 1 ? dimmed.target : dimmed.fadeFrom + (dimmed.target - dimmed.fadeFrom) * Self.easeInOut(progress)
            channel.apply(factor: 1 - dimmed.current)
            displays[id] = dimmed
        }

        let fading = displays.values.contains { $0.isFading }
        if fading, fadeTimer == nil {
            let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepGammaFades() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        } else if !fading {
            fadeTimer?.invalidate()
            fadeTimer = nil
        }
    }

    private static func easeInOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    // MARK: Overlay fades

    private func fadeOverlay(id: DisplayID, window: OverlayWindow, to target: Double, generation: Int, duration: TimeInterval) {
        if target > 0, !window.isVisible {
            window.orderFrontRegardless()
        }
        window.fade(to: target, duration: duration) { [weak self] in
            guard let current = self?.displays[id], current.generation == generation else { return }
            // Fully clear overlays leave the screen entirely rather than sitting there invisible.
            if current.target == 0 {
                window.orderOut(nil)
            }
        }
    }
}
