import AppKit
import BrightsideCore
import os

/// Fades each display toward a target dim level (0 = untouched, 1 = black).
///
/// Dimming uses the display's gamma table where possible (see `GammaChannel`). A display falls
/// back to a click-through overlay window if it has no gamma table (AirPlay, Sidecar,
/// DisplayLink), if a gamma write fails, or if another app keeps changing its gamma. Overlays
/// can briefly drop out during full screen transitions, so they are only the fallback.
@MainActor
final class DisplayDimmer {
    private enum Mechanism {
        /// The channel exists only while the display is dimmed.
        case gamma(GammaChannel?)
        case overlay(OverlayWindow)
    }

    private struct Dimmed {
        var mechanism: Mechanism
        var target: Double = 0
        /// The level on screen, for gamma fades.
        var current: Double = 0
        var fadeFrom: Double = 0
        var fadeStart: TimeInterval = 0
        var fadeDuration: TimeInterval = 0
        /// Bumped on every overlay fade so an interrupted fade's completion can tell it's stale.
        var generation = 0
        /// When another app overwrote our gamma, to detect a tug of war.
        var readoptions: [TimeInterval] = []

        var isGammaFading: Bool {
            if case .gamma = mechanism { current != target } else { false }
        }
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "dimmer")
    private static let frameInterval: TimeInterval = 1.0 / 60
    /// More re-adoptions than this within `readoptionWindow` means another app is fighting over
    /// the gamma table; Brightside then yields and uses an overlay instead.
    private static let readoptionLimit = 3
    private static let readoptionWindow: TimeInterval = 60

    private var displays: [DisplayID: Dimmed] = [:]
    private var screens: [DisplayID: NSScreen] = [:]
    private var fadeTimer: Timer?

    /// Moves every display toward `levels[id]`. Calling this again with the same targets does
    /// nothing.
    func apply(levels: [DisplayID: Double], screens: [DisplayID: NSScreen], duration: TimeInterval) {
        self.screens = screens
        for id in displays.keys where screens[id] == nil {
            release(displays.removeValue(forKey: id))
        }
        let now = ProcessInfo.processInfo.systemUptime
        for (id, screen) in screens {
            let target = min(max(levels[id] ?? 0, 0), 1)
            var dimmed = displays[id] ?? Dimmed(mechanism: initialMechanism(for: id, screen: screen))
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

    /// Re-checks gamma that macOS or another app may have changed, e.g. after sleep. Called
    /// periodically.
    func reassert() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, var dimmed) in displays {
            guard case .gamma(let channel?) = dimmed.mechanism, !dimmed.isGammaFading else { continue }
            switch channel.check() {
            case .intact:
                continue
            case .readopted:
                dimmed.readoptions = dimmed.readoptions.filter { now - $0 < Self.readoptionWindow } + [now]
                displays[id] = dimmed
                if dimmed.readoptions.count > Self.readoptionLimit {
                    Self.log.error("display \(id): another app keeps changing gamma; dimming with an overlay instead")
                    fallBackToOverlay(id)
                } else {
                    Self.log.info("display \(id): gamma changed externally; re-applied dimming on top")
                }
            case .failed:
                Self.log.error("display \(id): gamma unavailable; dimming with an overlay instead")
                fallBackToOverlay(id)
            }
        }
    }

    /// Stops dimming every display, giving back any gamma table Brightside still owns.
    func removeAll() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        for id in Array(displays.keys) {
            release(displays.removeValue(forKey: id))
        }
    }

    // MARK: Mechanisms

    private func initialMechanism(for id: DisplayID, screen: NSScreen) -> Mechanism {
        if CGDisplayGammaTableCapacity(id) > 1 {
            return .gamma(nil)
        }
        Self.log.info("display \(id): no gamma table, dimming with an overlay")
        return .overlay(OverlayWindow(frame: screen.frame))
    }

    private func release(_ dimmed: Dimmed?) {
        switch dimmed?.mechanism {
        case .gamma(let channel): channel?.release()
        case .overlay(let window): window.close()
        case nil: break
        }
    }

    /// Switches a display to an overlay at its current level, then continues to its target.
    private func fallBackToOverlay(_ id: DisplayID) {
        guard var dimmed = displays[id], case .gamma(let channel) = dimmed.mechanism, let screen = screens[id] else { return }
        channel?.release()
        let window = OverlayWindow(frame: screen.frame)
        dimmed.mechanism = .overlay(window)
        dimmed.generation += 1
        displays[id] = dimmed
        fadeOverlay(id: id, window: window, to: dimmed.current, generation: dimmed.generation, duration: 0)
        if dimmed.target != dimmed.current {
            dimmed.generation += 1
            displays[id] = dimmed
            fadeOverlay(id: id, window: window, to: dimmed.target, generation: dimmed.generation, duration: dimmed.fadeDuration)
        }
    }

    // MARK: Gamma fades

    /// Advances every gamma fade by one frame, and keeps a frame timer running while any fade is
    /// in progress. The channel is claimed when dimming starts and released at zero.
    private func stepGammaFades() {
        let now = ProcessInfo.processInfo.systemUptime
        var failed: [DisplayID] = []
        for (id, var dimmed) in displays {
            guard case .gamma(var channel) = dimmed.mechanism, dimmed.isGammaFading else { continue }
            let progress = dimmed.fadeDuration > 0 ? min((now - dimmed.fadeStart) / dimmed.fadeDuration, 1) : 1
            let level = progress >= 1 ? dimmed.target : dimmed.fadeFrom + (dimmed.target - dimmed.fadeFrom) * Self.easeInOut(progress)

            if level == 0 {
                channel?.release()
                channel = nil
            } else {
                if channel == nil {
                    channel = GammaChannel(display: id)
                }
                guard let channel, channel.apply(level: level) else {
                    failed.append(id)
                    continue
                }
            }
            dimmed.current = level
            dimmed.mechanism = .gamma(channel)
            displays[id] = dimmed
        }
        for id in failed {
            Self.log.error("display \(id): gamma write failed; dimming with an overlay instead")
            fallBackToOverlay(id)
        }

        let fading = displays.values.contains { $0.isGammaFading }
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
