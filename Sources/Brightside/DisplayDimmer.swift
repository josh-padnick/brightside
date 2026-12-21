import AppKit
import BrightsideCore
import os

/// Fades each display toward a target dim level (0 = untouched, 1 = black).
///
/// Dimming goes through the display's gamma table where possible, via `GammaOwnership`, which
/// never overwrites a table another app set. A display falls back to a click-through overlay
/// window if it has no gamma table (AirPlay, Sidecar, DisplayLink), if a gamma write fails, or if
/// another app keeps changing its gamma. Overlays can briefly drop out during full screen
/// transitions, so they're only the fallback.
@MainActor
final class DisplayDimmer {
    private typealias Gamma = GammaOwnership<CGGammaDisplay>

    private enum Mechanism {
        case gamma(Gamma)
        /// `residual` is gamma dimming that couldn't be released yet; the overlay compensates
        /// for it so the two never add up, and releasing it is retried.
        case overlay(OverlayWindow, residual: Gamma?)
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
        /// When another app's gamma change was found, to detect a tug of war.
        var conflicts: [TimeInterval] = []

        var isGammaFading: Bool {
            if case .gamma = mechanism { current != target } else { false }
        }
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "dimmer")
    private static let frameInterval: TimeInterval = 1.0 / 60
    /// More conflicts than this within `conflictWindow` means another app is fighting over the
    /// gamma table; Brightside then yields and uses an overlay.
    private static let conflictLimit = 3
    private static let conflictWindow: TimeInterval = 60

    private var displays: [DisplayID: Dimmed] = [:]
    private var screens: [DisplayID: NSScreen] = [:]
    /// Hands a display's unreleased gamma to its next owner after a rebuild (see `GammaOwners`).
    private var owners = GammaOwners<CGGammaDisplay>()
    private var fadeTimer: Timer?

    /// Moves every display toward `levels[id]`. Calling this again with the same targets does
    /// nothing.
    func apply(levels: [DisplayID: Double], screens: [DisplayID: NSScreen], duration: TimeInterval) {
        self.screens = screens
        for id in displays.keys where screens[id] == nil {
            if let dimmed = displays.removeValue(forKey: id) {
                release(dimmed, for: id)
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        for (id, screen) in screens {
            let target = min(max(levels[id] ?? 0, 0), 1)
            var dimmed = displays[id] ?? newDimmed(for: id, screen: screen)
            if case .overlay(let window, _) = dimmed.mechanism, window.frame != screen.frame {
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
            case .overlay(let window, let residual):
                dimmed.generation += 1
                displays[id] = dimmed
                fadeOverlay(
                    id: id, window: window, to: Self.overlayLevel(for: target, residual: residual), generation: dimmed.generation,
                    duration: duration)
            }
        }
        stepGammaFades()
    }

    /// Re-checks gamma that macOS or another app may have changed (e.g. after sleep), and
    /// retries releases that failed. Called periodically.
    func reassert() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, var dimmed) in displays {
            switch dimmed.mechanism {
            case .gamma(var gamma) where !dimmed.isGammaFading && gamma.ownsTable:
                let result = dimmed.target == 0 ? release(&gamma) : gamma.check()
                dimmed.mechanism = .gamma(gamma)
                displays[id] = dimmed
                handle(result, for: id, at: now)
            case .overlay(let window, var residual?):
                guard Self.finishRelease(&residual) else { continue }
                dimmed.mechanism = .overlay(window, residual: nil)
                dimmed.generation += 1
                displays[id] = dimmed
                fadeOverlay(id: id, window: window, to: dimmed.target, generation: dimmed.generation, duration: 0)
            default:
                continue
            }
        }
        owners.retryPending()
    }

    /// Stops dimming every display, giving back any gamma table Brightside still owns.
    func removeAll() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        for id in Array(displays.keys) {
            if let dimmed = displays.removeValue(forKey: id) {
                release(dimmed, for: id)
            }
        }
    }

    // MARK: Mechanisms

    /// A display's dimming state, continuing from any gamma its previous owner couldn't release.
    private func newDimmed(for id: DisplayID, screen: NSScreen) -> Dimmed {
        if CGGammaDisplay.isSupported(id) {
            let gamma = owners.acquire(for: id, display: CGGammaDisplay(id: id))
            var dimmed = Dimmed(mechanism: .gamma(gamma))
            dimmed.current = gamma.level
            dimmed.target = gamma.level
            return dimmed
        }
        Self.log.info("display \(id): no gamma table, dimming with an overlay")
        return Dimmed(mechanism: .overlay(OverlayWindow(frame: screen.frame), residual: nil))
    }

    /// Releases gamma, keeping it for a later retry if the table can't be read or restored.
    private func release(_ gamma: inout Gamma) -> Gamma.ApplyResult {
        Self.finishRelease(&gamma) ? .applied : .failed
    }

    /// True when nothing is owned any more.
    private static func finishRelease(_ gamma: inout Gamma) -> Bool {
        switch gamma.release() {
        case .restored, .leftExternalTable, .nothingToRelease: true
        case .retry: false
        }
    }

    private func release(_ dimmed: Dimmed, for id: DisplayID) {
        switch dimmed.mechanism {
        case .gamma(let gamma):
            owners.release(gamma, for: id)
        case .overlay(let window, let residual):
            window.close()
            if let residual {
                owners.release(residual, for: id)
            }
        }
    }

    private func handle(_ result: Gamma.ApplyResult, for id: DisplayID, at now: TimeInterval) {
        switch result {
        case .applied:
            break
        case .rebased:
            guard var dimmed = displays[id] else { return }
            dimmed.conflicts = dimmed.conflicts.filter { now - $0 < Self.conflictWindow } + [now]
            displays[id] = dimmed
            if dimmed.conflicts.count > Self.conflictLimit {
                Self.log.error("display \(id): another app keeps changing gamma; dimming with an overlay instead")
                fallBackToOverlay(id)
            } else {
                Self.log.info("display \(id): gamma changed externally; dimming on top of the new table")
            }
        case .failed:
            Self.log.error("display \(id): gamma unavailable; dimming with an overlay instead")
            fallBackToOverlay(id)
        }
    }

    /// Switches a display to an overlay, compensating for any gamma dimming that couldn't be
    /// released yet.
    private func fallBackToOverlay(_ id: DisplayID) {
        guard var dimmed = displays[id], case .gamma(var gamma) = dimmed.mechanism, let screen = screens[id] else { return }
        let residual: Gamma? = Self.finishRelease(&gamma) ? nil : gamma
        let window = OverlayWindow(frame: screen.frame)
        dimmed.mechanism = .overlay(window, residual: residual)
        dimmed.generation += 1
        displays[id] = dimmed
        fadeOverlay(
            id: id, window: window, to: Self.overlayLevel(for: dimmed.target, residual: residual), generation: dimmed.generation,
            duration: 0)
    }

    /// The overlay level that, on top of `residual` gamma dimming, darkens to `target` overall.
    private static func overlayLevel(for target: Double, residual: Gamma?) -> Double {
        let remaining = residual?.level ?? 0
        guard remaining > 0 else { return target }
        guard remaining < target else { return 0 }
        return 1 - (1 - target) / (1 - remaining)
    }

    // MARK: Gamma fades

    /// Advances every gamma fade by one frame, and keeps a frame timer running while any fade is
    /// in progress. Each frame verifies the table is still Brightside's before writing.
    private func stepGammaFades() {
        let now = ProcessInfo.processInfo.systemUptime
        var results: [(DisplayID, Gamma.ApplyResult)] = []
        for (id, var dimmed) in displays {
            guard case .gamma(var gamma) = dimmed.mechanism, dimmed.isGammaFading else { continue }
            let progress = dimmed.fadeDuration > 0 ? min((now - dimmed.fadeStart) / dimmed.fadeDuration, 1) : 1
            let level = progress >= 1 ? dimmed.target : dimmed.fadeFrom + (dimmed.target - dimmed.fadeFrom) * Self.easeInOut(progress)
            // At zero, give the table back; a failed release is retried by `reassert`.
            let result = level == 0 ? release(&gamma).ignoringFailure : gamma.apply(level: level)
            dimmed.current = level
            dimmed.mechanism = .gamma(gamma)
            displays[id] = dimmed
            results.append((id, result))
        }
        for (id, result) in results {
            handle(result, for: id, at: now)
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

extension GammaOwnership.ApplyResult {
    /// A release that will be retried isn't a reason to abandon gamma.
    fileprivate var ignoringFailure: Self {
        self == .failed ? .applied : self
    }
}
