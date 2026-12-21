import BrightsideCore
import CoreGraphics

/// Dims one display by scaling its gamma table.
///
/// Gamma is applied by the display pipeline after everything is composited, so the dimming can't
/// be interrupted by full screen transitions, Spaces or Mission Control, and it doesn't show up
/// in screenshots or screen sharing. macOS restores the original table as soon as the process
/// exits, including on a crash, so a display can't be left stuck dark.
@MainActor
final class GammaChannel {
    private let display: DisplayID
    private let red: [CGGammaValue]
    private let green: [CGGammaValue]
    private let blue: [CGGammaValue]
    /// The factor last written, to detect when macOS resets the table (e.g. after sleep).
    private(set) var factor: Double = 1

    /// Captures the display's current table as the undimmed original. Returns nil for displays
    /// without a gamma table, such as AirPlay, Sidecar and DisplayLink.
    init?(display: DisplayID) {
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 1 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success, count > 1 else { return nil }
        self.display = display
        self.red = Array(red.prefix(Int(count)))
        self.green = Array(green.prefix(Int(count)))
        self.blue = Array(blue.prefix(Int(count)))
    }

    /// Scales the original table by `factor` (1 = original, 0 = black). Returns false if the
    /// display refused it.
    @discardableResult
    func apply(factor: Double) -> Bool {
        let factor = min(max(factor, 0), 1)
        let scale = CGGammaValue(factor)
        var r = red.map { $0 * scale }
        var g = green.map { $0 * scale }
        var b = blue.map { $0 * scale }
        guard CGSetDisplayTransferByTable(display, UInt32(r.count), &r, &g, &b) == .success else { return false }
        self.factor = factor
        return true
    }

    /// Whether the display still shows the table last written. macOS resets gamma on some
    /// events, such as waking from sleep.
    var isIntact: Bool {
        var r = [CGGammaValue](repeating: 0, count: red.count)
        var g = r
        var b = r
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, UInt32(red.count), &r, &g, &b, &count) == .success, count == UInt32(red.count) else {
            return false
        }
        let expected = Double(red[red.count - 1]) * factor
        return abs(Double(r[r.count - 1]) - expected) < 0.005
    }
}
