import Testing

@testable import BrightsideCore

@Suite struct ExtendedRangeTests {
    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func topOfTheRangeDrivesTheBacklightOnly() {
        #expect(ExtendedRange.backlight(for: 1) == 1)
        #expect(ExtendedRange.overlay(for: 1) == 0)
        #expect(close(ExtendedRange.backlight(for: 0.625), 0.5))
        #expect(ExtendedRange.overlay(for: 0.625) == 0)
    }

    @Test func backlightReachesZeroWhereTheExtensionStarts() {
        #expect(ExtendedRange.backlight(for: 0.25) == 0)
        #expect(close(ExtendedRange.overlay(for: 0.25), 0))
    }

    @Test func extensionDarkensGeometricallyToTheFloor() {
        // The four key presses below the backlight's minimum.
        let passed = [0.1875, 0.125, 0.0625, 0].map { 1 - ExtendedRange.overlay(for: $0) }
        #expect(passed.allSatisfy { $0 > 0 })
        #expect(close(passed.last!, ExtendedRange.minimumLight))
        // Every press keeps the same fraction of the previous step's light.
        let ratio = passed[0]
        for (previous, next) in zip(passed, passed.dropFirst()) {
            #expect(close(next / previous, ratio))
        }
        for level in [0.1875, 0.125, 0.0625, 0.0] {
            #expect(ExtendedRange.backlight(for: level) == 0)
        }
    }

    @Test func everyKeyStepChangesSomething() {
        // Walking the 16 steps never leaves both backlight and overlay unchanged.
        var previous = (ExtendedRange.backlight(for: 0), ExtendedRange.overlay(for: 0))
        for step in 1...16 {
            let level = Double(step) / 16
            let current = (ExtendedRange.backlight(for: level), ExtendedRange.overlay(for: level))
            #expect(current != previous)
            previous = current
        }
    }

    @Test func readingsMapBackIntoTheRange() {
        #expect(ExtendedRange.level(forBacklight: 1, remembered: nil) == 1)
        #expect(close(ExtendedRange.level(forBacklight: 0.5, remembered: nil), 0.625))
        #expect(ExtendedRange.level(forBacklight: 0, remembered: nil) == 0.25)
    }

    @Test func zeroBacklightKeepsARememberedExtensionLevel() {
        #expect(ExtendedRange.level(forBacklight: 0, remembered: 0.0625) == 0.0625)
        // A remembered level above the extension is stale: someone raised and lowered the
        // backlight with the monitor's buttons. Trust the hardware.
        #expect(ExtendedRange.level(forBacklight: 0, remembered: 0.8) == 0.25)
        // A nonzero reading means the extension isn't in use, whatever was remembered.
        #expect(close(ExtendedRange.level(forBacklight: 0.5, remembered: 0.0625), 0.625))
    }

    @Test func roundTripsAboveTheExtension() {
        for level in stride(from: 0.25, through: 1, by: 0.0625) {
            #expect(close(ExtendedRange.level(forBacklight: ExtendedRange.backlight(for: level), remembered: nil), level))
        }
    }
}
