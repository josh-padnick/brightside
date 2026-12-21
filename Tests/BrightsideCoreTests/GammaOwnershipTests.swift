import Testing

@testable import BrightsideCore

/// A display whose gamma table other "apps" can change, that can quantize what it stores like
/// real hardware, and that can fail on demand.
private final class FakeDisplay: GammaDisplay {
    var table: GammaTable
    var quantum: Float = 0
    var readFails = false
    var writeFails = false
    var writes = 0

    init(table: GammaTable) {
        self.table = table
    }

    func readGamma() -> GammaTable? {
        readFails ? nil : table
    }

    func writeGamma(_ table: GammaTable) -> Bool {
        guard !writeFails else { return false }
        writes += 1
        func q(_ values: [Float]) -> [Float] {
            quantum == 0 ? values : values.map { ($0 / quantum).rounded() * quantum }
        }
        self.table = GammaTable(red: q(table.red), green: q(table.green), blue: q(table.blue))
        return true
    }
}

private func ramp(_ top: Float = 1, count: Int = 256) -> GammaTable {
    let values = (0..<count).map { Float($0) / Float(count - 1) * top }
    return GammaTable(red: values, green: values, blue: values)
}

private func top(_ table: GammaTable) -> Float { table.red.last! }

@Suite struct GammaOwnershipTests {
    @Test func dimsAndRestoresTheOriginal() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        #expect(gamma.apply(level: 0.5) == .applied)
        #expect(abs(top(display.table) - 0.5) < 1e-6)
        #expect(gamma.release() == .restored)
        #expect(display.table == ramp())
        #expect(!gamma.ownsTable)
    }

    @Test func doesNotTouchAnythingUntilDimming() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        #expect(gamma.release() == .nothingToRelease)
        #expect(display.writes == 0)
    }

    @Test func fadeFramesNeverCompound() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        for step in 1...12 {
            let level = Double(step) * 0.05
            #expect(gamma.apply(level: level) == .applied)
        }
        #expect(abs(top(display.table) - 0.4) < 1e-5)
    }

    @Test func quantizedReadbackStillCountsAsOurs() {
        let display = FakeDisplay(table: ramp())
        display.quantum = 1.0 / 1024
        var gamma = GammaOwnership(display: display)
        #expect(gamma.apply(level: 0.3) == .applied)
        #expect(gamma.check() == .applied)
        #expect(gamma.apply(level: 0.31) == .applied)
        #expect(gamma.release() == .restored)
        // The quantized original, not a dimmed table, is what's back.
        #expect(display.table.matches(ramp(), tolerance: 1.0 / 1024))
    }

    @Test func aSystemResetIsDimmedAgainWithoutChangingTheBaseline() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        _ = gamma.apply(level: 0.5)
        display.table = ramp()  // macOS reset it, e.g. after sleep.
        #expect(gamma.check() == .rebased)
        #expect(abs(top(display.table) - 0.5) < 1e-6)
        #expect(gamma.baseline == ramp())
    }

    @Test func anotherAppsTableBecomesTheBaselineMidFade() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        _ = gamma.apply(level: 0.5)
        display.table = ramp(0.8)  // Another app warms or dims the display.
        // The next fade frame dims on top of it instead of writing the old baseline back.
        #expect(gamma.apply(level: 0.25) == .rebased)
        #expect(abs(top(display.table) - 0.6) < 1e-5)
        // And releasing brings back the other app's table, not the stale original.
        #expect(gamma.release() == .restored)
        #expect(display.table == ramp(0.8))
    }

    @Test func releaseLeavesANewerExternalTableAlone() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        _ = gamma.apply(level: 0.5)
        display.table = ramp(0.9)
        #expect(gamma.release() == .leftExternalTable)
        #expect(display.table == ramp(0.9))
    }

    @Test func reacquiringNeverCapturesOurOwnOutput() {
        let display = FakeDisplay(table: ramp())
        display.quantum = 1.0 / 1024
        var gamma = GammaOwnership(display: display)
        for _ in 0..<5 {
            _ = gamma.apply(level: 0.5)
            #expect(gamma.release() == .restored)
        }
        #expect(display.table.matches(ramp(), tolerance: 1.0 / 1024))
    }

    @Test func failedRestoreKeepsOwnershipForARetry() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        _ = gamma.apply(level: 0.5)
        display.writeFails = true
        #expect(gamma.release() == .retry)
        #expect(gamma.ownsTable)
        display.writeFails = false
        #expect(gamma.release() == .restored)
        #expect(display.table == ramp())
    }

    @Test func unreadableTableKeepsOwnershipForARetry() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        _ = gamma.apply(level: 0.5)
        display.readFails = true
        #expect(gamma.release() == .retry)
        #expect(gamma.apply(level: 0.6) == .failed)
        #expect(gamma.ownsTable)
        #expect(gamma.level == 0.5)
        display.readFails = false
        #expect(gamma.release() == .restored)
    }

    @Test func failedWriteChangesNothing() {
        let display = FakeDisplay(table: ramp())
        var gamma = GammaOwnership(display: display)
        _ = gamma.apply(level: 0.5)
        display.writeFails = true
        #expect(gamma.apply(level: 0.7) == .failed)
        #expect(gamma.level == 0.5)
        display.writeFails = false
        #expect(gamma.check() == .applied)
    }
}
