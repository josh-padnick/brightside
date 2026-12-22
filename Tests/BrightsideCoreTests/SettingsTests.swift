import Foundation
import Testing

@testable import BrightsideCore

@Suite struct SettingsTests {
    private func freshDefaults() -> UserDefaults {
        let name = "BrightsideTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func missingValuesFallBackToDefaults() {
        #expect(SettingsStore(defaults: freshDefaults()).load() == .defaults)
    }

    @Test func roundTripsEverySetting() {
        let store = SettingsStore(defaults: freshDefaults())
        let custom = BrightsideSettings(
            keysFollowCursor: false, dimInactive: false, dimLevel: 0.35, fadeSpeed: .relaxed, switchDelay: .immediate, stepSize: .large)
        store.save(custom)
        #expect(store.load() == custom)
    }

    @Test func corruptValuesFallBackToDefaults() {
        let defaults = freshDefaults()
        defaults.set("bogus", forKey: "fadeSpeed")
        defaults.set("nope", forKey: "switchDelay")
        defaults.set("not a number", forKey: "dimLevel")
        defaults.set("yes", forKey: "keysFollowCursor")
        defaults.set(7, forKey: "stepSize")
        let loaded = SettingsStore(defaults: defaults).load()
        #expect(loaded == .defaults)
    }

    @Test func dimLevelIsClampedOnInitAndAssignment() {
        var settings = BrightsideSettings(
            keysFollowCursor: true, dimInactive: true, dimLevel: 5, fadeSpeed: .quick, switchDelay: .short, stepSize: .standard)
        #expect(settings.dimLevel == BrightsideSettings.dimLevelRange.upperBound)
        settings.dimLevel = -1
        #expect(settings.dimLevel == BrightsideSettings.dimLevelRange.lowerBound)
        settings.dimLevel = .nan
        #expect(settings.dimLevel == BrightsideSettings.defaults.dimLevel)
    }

    @Test func remembersBrightnessPerDisplay() {
        let store = SettingsStore(defaults: freshDefaults())
        #expect(store.brightness(for: "7789-30471-172827") == nil)
        store.setBrightness(0.25, for: "7789-30471-172827")
        store.setBrightness(2, for: "1552-41053-0")
        #expect(store.brightness(for: "7789-30471-172827") == 0.25)
        #expect(store.brightness(for: "1552-41053-0") == 1)
    }
}
