import Testing

@testable import BrightsideCore

@Suite struct DimPlannerTests {
    private let settings = BrightsideSettings(
        keysFollowCursor: true, dimInactive: true, dimLevel: 0.6, fadeSpeed: .smooth, switchDelay: .short, stepSize: .standard)

    @Test func dimsEveryDisplayExceptTheFocusedOne() {
        let levels = DimPlanner.levels(for: [1, 2, 3], focused: 2, settings: settings)
        #expect(levels == [1: 0.6, 2: 0, 3: 0.6])
    }

    @Test func neverDimsInactiveDisplaysWhenThatIsOff() {
        var off = settings
        off.dimInactive = false
        #expect(DimPlanner.levels(for: [1, 2], focused: 1, settings: off) == [1: 0, 2: 0])
    }

    @Test func neverDimsASingleDisplayForInactivity() {
        #expect(DimPlanner.levels(for: [1], focused: 1, settings: settings) == [1: 0])
    }

    @Test func neverDimsEverythingWhenFocusIsUnknownOrGone() {
        #expect(DimPlanner.levels(for: [1, 2], focused: nil, settings: settings) == [1: 0, 2: 0])
        #expect(DimPlanner.levels(for: [1, 2], focused: 9, settings: settings) == [1: 0, 2: 0])
    }

    @Test func softwareBrightnessAppliesEvenToTheFocusedDisplay() {
        let levels = DimPlanner.levels(for: [1, 2], focused: 2, settings: settings, softwareDim: [2: DimPlanner.softwareLevel(for: 0.5)])
        #expect(abs(levels[2]! - 0.45) < 1e-12)
    }

    @Test func softwareBrightnessAndInactiveDimmingStackMultiplicatively() {
        // Half brightness passes 55% of the light; inactive dimming then passes 40% of that.
        let levels = DimPlanner.levels(for: [1, 2], focused: 2, settings: settings, softwareDim: [1: DimPlanner.softwareLevel(for: 0.5)])
        #expect(abs(levels[1]! - (1 - 0.55 * 0.4)) < 1e-12)
    }

    @Test func softwareLevelNeverGoesFullyBlack() {
        #expect(DimPlanner.softwareLevel(for: 1) == 0)
        #expect(DimPlanner.softwareLevel(for: 0) == DimPlanner.maxSoftwareDim)
        #expect(DimPlanner.softwareLevel(for: -3) == DimPlanner.maxSoftwareDim)
        #expect(DimPlanner.softwareLevel(for: 7) == 0)
    }
}
