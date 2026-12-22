import Testing

@testable import BrightsideCore

@Suite struct ExtendedRangeTests {
    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func topOfTheRangeDrivesTheBacklightOnly() {
        #expect(ExtendedRange.backlight(for: 1) == 1)
        #expect(ExtendedRange.overlay(for: 1) == 0)
        #expect(close(ExtendedRange.backlight(for: 0.62), 0.5))
        #expect(ExtendedRange.overlay(for: 0.62) == 0)
    }

    @Test func backlightReachesZeroWhereTheExtensionStarts() {
        #expect(close(ExtendedRange.extensionShare, 0.24))
        #expect(ExtendedRange.backlight(for: 0.24) == 0)
        #expect(close(ExtendedRange.overlay(for: 0.24), 0))
    }

    @Test func extensionDarkensGeometricallyToTheFloor() {
        // The key presses below the backlight's minimum, from the top of the extension down.
        let steps = Double(BrightnessStepper.steps)
        let levels = (0..<ExtendedRange.extensionSteps).reversed().map { Double($0) / steps }
        let passed = levels.map { 1 - ExtendedRange.overlay(for: $0) }
        #expect(passed.allSatisfy { $0 > 0 })
        #expect(close(passed.last!, ExtendedRange.minimumLight))
        // Every press keeps the same fraction of the previous step's light.
        let ratio = passed[0]
        for (previous, next) in zip(passed, passed.dropFirst()) {
            #expect(close(next / previous, ratio))
        }
        for level in levels {
            #expect(ExtendedRange.backlight(for: level) == 0)
        }
    }

    @Test func everyKeyStepChangesSomething() {
        // Walking every key step never leaves both backlight and overlay unchanged.
        var previous = (ExtendedRange.backlight(for: 0), ExtendedRange.overlay(for: 0))
        for step in 1...BrightnessStepper.steps {
            let level = Double(step) / Double(BrightnessStepper.steps)
            let current = (ExtendedRange.backlight(for: level), ExtendedRange.overlay(for: level))
            #expect(current != previous)
            previous = current
        }
    }

    @Test func readingsMapBackIntoTheRange() {
        #expect(ExtendedRange.level(forBacklight: 1, remembered: nil) == 1)
        #expect(close(ExtendedRange.level(forBacklight: 0.5, remembered: nil), 0.62))
        #expect(close(ExtendedRange.level(forBacklight: 0, remembered: nil), 0.24))
    }

    @Test func zeroBacklightKeepsARememberedExtensionLevel() {
        #expect(ExtendedRange.level(forBacklight: 0, remembered: 0.08) == 0.08)
        // A remembered level above the extension is stale: someone raised and lowered the
        // backlight with the monitor's buttons. Trust the hardware.
        #expect(close(ExtendedRange.level(forBacklight: 0, remembered: 0.8), 0.24))
        // A nonzero reading means the extension isn't in use, whatever was remembered.
        #expect(close(ExtendedRange.level(forBacklight: 0.5, remembered: 0.08), 0.62))
    }

    @Test func roundedReadingsKeepTheRememberedLevel() {
        // The monitor stores whole percentages; reading one back must not move the level.
        for percent in 0...100 {
            let level = Double(percent) / 100
            let reading = (ExtendedRange.backlight(for: level) * 100).rounded() / 100
            #expect(ExtendedRange.level(forBacklight: reading, remembered: level) == level)
        }
        // A real change of one unit on the monitor's own buttons is still picked up.
        #expect(ExtendedRange.level(forBacklight: 0.51, remembered: 0.62) > 0.62)
    }

    @Test func roundTripsAboveTheExtension() {
        for step in ExtendedRange.extensionSteps...BrightnessStepper.steps {
            let level = Double(step) / Double(BrightnessStepper.steps)
            #expect(close(ExtendedRange.level(forBacklight: ExtendedRange.backlight(for: level), remembered: nil), level))
        }
    }
}
