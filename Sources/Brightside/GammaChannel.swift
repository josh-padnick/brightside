import BrightsideCore
import CoreGraphics

/// CoreGraphics access to one display's gamma table, for `GammaOwnership`.
///
/// Gamma is applied by the display pipeline after everything is composited, so dimming through
/// it can't be interrupted by full screen transitions, Spaces or Mission Control, and it doesn't
/// show up in screenshots or screen sharing.
struct CGGammaDisplay: GammaDisplay {
    let id: DisplayID

    /// False for displays without a gamma table, such as AirPlay, Sidecar and DisplayLink.
    static func isSupported(_ id: DisplayID) -> Bool {
        CGDisplayGammaTableCapacity(id) > 1
    }

    func readGamma() -> GammaTable? {
        let capacity = CGDisplayGammaTableCapacity(id)
        guard capacity > 1 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, capacity, &red, &green, &blue, &count) == .success, count > 1 else { return nil }
        let used = Int(min(count, capacity))
        return GammaTable(red: Array(red.prefix(used)), green: Array(green.prefix(used)), blue: Array(blue.prefix(used)))
    }

    func writeGamma(_ table: GammaTable) -> Bool {
        var red = table.red
        var green = table.green
        var blue = table.blue
        guard red.count > 1, green.count == red.count, blue.count == red.count else { return false }
        return CGSetDisplayTransferByTable(id, UInt32(red.count), &red, &green, &blue) == .success
    }
}
