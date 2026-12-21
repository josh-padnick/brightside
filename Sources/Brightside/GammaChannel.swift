import BrightsideCore
import CoreGraphics

/// One display's red, green and blue gamma tables.
struct GammaTable: Equatable {
    var red: [CGGammaValue]
    var green: [CGGammaValue]
    var blue: [CGGammaValue]

    /// The display's current table, or nil for displays without one (AirPlay, Sidecar,
    /// DisplayLink).
    static func current(of display: DisplayID) -> GammaTable? {
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 1 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success, count > 1 else { return nil }
        let used = Int(min(count, capacity))
        return GammaTable(red: Array(red.prefix(used)), green: Array(green.prefix(used)), blue: Array(blue.prefix(used)))
    }

    func scaled(by factor: CGGammaValue) -> GammaTable {
        GammaTable(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
    }

    /// Whether every entry of every channel is within `tolerance` of `other`'s.
    func matches(_ other: GammaTable, tolerance: CGGammaValue = 0.002) -> Bool {
        func close(_ a: [CGGammaValue], _ b: [CGGammaValue]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
        }
        return close(red, other.red) && close(green, other.green) && close(blue, other.blue)
    }

    func write(to display: DisplayID) -> Bool {
        var red = red
        var green = green
        var blue = blue
        return CGSetDisplayTransferByTable(display, UInt32(red.count), &red, &green, &blue) == .success
    }
}

/// Dims one display by scaling its gamma table, for as long as Brightside is dimming it.
///
/// Gamma is applied by the display pipeline after everything is composited, so the dimming can't
/// be interrupted by full screen transitions, Spaces or Mission Control, and it doesn't show up
/// in screenshots or screen sharing. macOS also resets gamma to the display's calibration when
/// the process exits, including on a crash, so a display can't be left stuck dark.
///
/// The channel only takes the table over while dimming, and only gives back what it took: on
/// release it restores the baseline only if the display still shows what Brightside wrote, so
/// it never overwrites another app's newer adjustments.
@MainActor
final class GammaChannel {
    enum Check {
        /// The display shows what Brightside last wrote.
        case intact
        /// Something else (macOS after sleep, or another app) changed the table; it has been
        /// adopted as the new baseline and the dimming re-applied on top.
        case readopted
        /// The table couldn't be read or written.
        case failed
    }

    private let display: DisplayID
    /// The undimmed table, captured when dimming began or re-adopted since.
    private var baseline: GammaTable
    private var lastWritten: GammaTable?
    private(set) var level: Double = 0

    /// Captures the display's current table as the baseline. Returns nil if it has none.
    init?(display: DisplayID) {
        guard let baseline = GammaTable.current(of: display) else { return nil }
        self.display = display
        self.baseline = baseline
    }

    /// Dims the baseline by `level` (0 = untouched, 1 = black). Returns false if the display
    /// refused, leaving the previous state on screen.
    func apply(level: Double) -> Bool {
        let level = min(max(level, 0), 1)
        let table = baseline.scaled(by: CGGammaValue(1 - level))
        guard table.write(to: display) else { return false }
        lastWritten = table
        self.level = level
        return true
    }

    /// Verifies the display still shows Brightside's table, re-applying if not.
    ///
    /// Adopting a table as the new baseline must never adopt Brightside's own dimmed output, or
    /// each check would dim the display further. So a table close to what was written counts as
    /// intact (displays may quantize what they store), and one matching the baseline (macOS reset
    /// it, e.g. after sleep or another display's change) is simply dimmed again.
    func check() -> Check {
        guard let current = GammaTable.current(of: display) else { return .failed }
        if let lastWritten, current.matches(lastWritten, tolerance: 0.01) {
            return .intact
        }
        if !current.matches(baseline, tolerance: 0.01) {
            baseline = current
        }
        return apply(level: level) ? .readopted : .failed
    }

    /// Restores the baseline if the display still shows Brightside's table; otherwise leaves the
    /// newer table alone.
    func release() {
        defer { lastWritten = nil }
        guard let lastWritten, let current = GammaTable.current(of: display), current.matches(lastWritten) else { return }
        _ = baseline.write(to: display)
    }
}
