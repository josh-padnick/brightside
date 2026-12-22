import AppKit
import Testing

@testable import BrightsideCore

@Suite struct BrightnessKeyDecoderTests {
    /// Builds `data1` the way the HID system does for an aux control button.
    private func data1(keyType: Int, down: Bool, repeating: Bool = false) -> Int {
        keyType << 16 | (down ? 0x0A : 0x0B) << 8 | (repeating ? 1 : 0)
    }

    @Test func decodesBrightnessUpAndDown() {
        #expect(
            BrightnessKeyDecoder.decodeSystemDefined(subtype: 8, data1: data1(keyType: 2, down: true))
                == BrightnessKeyPress(direction: .up, isDown: true, isRepeat: false))
        #expect(
            BrightnessKeyDecoder.decodeSystemDefined(subtype: 8, data1: data1(keyType: 3, down: false))
                == BrightnessKeyPress(direction: .down, isDown: false, isRepeat: false))
        #expect(
            BrightnessKeyDecoder.decodeSystemDefined(subtype: 8, data1: data1(keyType: 2, down: true, repeating: true))
                == BrightnessKeyPress(direction: .up, isDown: true, isRepeat: true))
    }

    @Test func ignoresOtherMediaKeysAndSubtypes() {
        // Volume up (0), play (16), keyboard illumination up (21).
        for keyType in [0, 16, 21] {
            #expect(BrightnessKeyDecoder.decodeSystemDefined(subtype: 8, data1: data1(keyType: keyType, down: true)) == nil)
        }
        // Subtype 7 is a mouse button change, not a key.
        #expect(BrightnessKeyDecoder.decodeSystemDefined(subtype: 7, data1: data1(keyType: 2, down: true)) == nil)
        // An unknown state byte.
        #expect(BrightnessKeyDecoder.decodeSystemDefined(subtype: 8, data1: 2 << 16 | 0x05 << 8) == nil)
    }

    @Test func decodesRealSystemDefinedEvents() throws {
        // Round-trip through AppKit and CoreGraphics like the event tap sees them.
        let event = try #require(
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, subtype: 8, data1: data1(keyType: 3, down: true), data2: -1))
        let cgEvent = try #require(event.cgEvent)
        #expect(cgEvent.type.rawValue == UInt32(BrightnessKeyDecoder.systemDefinedEventType))
        let decoded = try #require(NSEvent(cgEvent: cgEvent))
        #expect(
            BrightnessKeyDecoder.decodeSystemDefined(subtype: Int(decoded.subtype.rawValue), data1: decoded.data1)
                == BrightnessKeyPress(direction: .down, isDown: true, isRepeat: false))
    }

    @Test func decodesBrightnessKeyCodes() {
        #expect(
            BrightnessKeyDecoder.decodeKey(keyCode: 144, isDown: true, isRepeat: false)
                == BrightnessKeyPress(direction: .up, isDown: true, isRepeat: false))
        #expect(
            BrightnessKeyDecoder.decodeKey(keyCode: 145, isDown: false, isRepeat: false)
                == BrightnessKeyPress(direction: .down, isDown: false, isRepeat: false))
        #expect(BrightnessKeyDecoder.decodeKey(keyCode: 122, isDown: true, isRepeat: false) == nil)  // F1
    }
}

@Suite struct BrightnessStepperTests {
    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func stepsInFourPercent() {
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .up, size: .standard, fine: false), 0.56))
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .down, size: .standard, fine: false), 0.48))
    }

    @Test func fineStepsInOnePercent() {
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .up, size: .standard, fine: true), 0.53))
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .down, size: .standard, fine: true), 0.51))
    }

    @Test func snapsOffGridValuesToTheNeighboringStep() {
        // 0.5 sits between 0.48 and 0.52.
        #expect(close(BrightnessStepper.step(from: 0.5, direction: .up, size: .standard, fine: false), 0.52))
        #expect(close(BrightnessStepper.step(from: 0.5, direction: .down, size: .standard, fine: false), 0.48))
    }

    @Test func toleratesFloatNoiseOnGridValues() {
        // Float32 rounding of 40% must still count as exactly 40%.
        #expect(close(BrightnessStepper.step(from: Double(Float(0.4)), direction: .up, size: .standard, fine: false), 0.44))
        #expect(close(BrightnessStepper.step(from: 0.3999999, direction: .up, size: .standard, fine: false), 0.44))
        #expect(close(BrightnessStepper.step(from: 0.4000001, direction: .down, size: .standard, fine: false), 0.36))
    }

    @Test func clampsAtTheEnds() {
        #expect(BrightnessStepper.step(from: 1, direction: .up, size: .standard, fine: false) == 1)
        #expect(BrightnessStepper.step(from: 0, direction: .down, size: .standard, fine: false) == 0)
        #expect(close(BrightnessStepper.step(from: .nan, direction: .up, size: .standard, fine: false), 0.04))
    }

    @Test(arguments: StepSize.allCases, [false, true])
    func walksTheWholeRangeBothWays(size: StepSize, fine: Bool) {
        let presses = fine ? size.fineSteps : size.steps
        var value = 0.0
        for press in 1...presses {
            value = BrightnessStepper.step(from: value, direction: .up, size: size, fine: fine)
            #expect(close(value, Double(press) / Double(presses)))
        }
        #expect(value == 1)
        for _ in 0..<presses {
            value = BrightnessStepper.step(from: value, direction: .down, size: size, fine: fine)
        }
        #expect(value == 0)
    }

    @Test func titlesShowThePercentage() {
        #expect(StepSize.allCases.map(\.title) == ["2%", "4%", "6.25%", "10%"])
    }
}

@Suite struct KeyOwnershipTests {
    private func down(_ direction: BrightnessDirection = .up) -> BrightnessKeyPress {
        BrightnessKeyPress(direction: direction, isDown: true, isRepeat: false)
    }
    private func repeating(_ direction: BrightnessDirection = .up) -> BrightnessKeyPress {
        BrightnessKeyPress(direction: direction, isDown: true, isRepeat: true)
    }
    private func up(_ direction: BrightnessDirection = .up) -> BrightnessKeyPress {
        BrightnessKeyPress(direction: direction, isDown: false, isRepeat: false)
    }

    @Test func pressRepeatsAndReleaseFollowTheKeyDown() {
        var ownership = KeyOwnership()
        #expect(ownership.route(down()) { 5 } == .brightside(5))
        // The cursor moves to the laptop mid-press.
        #expect(ownership.route(repeating()) { nil } == .brightside(5))
        #expect(ownership.route(up()) { nil } == .brightside(5))
        // The next press is decided afresh.
        #expect(ownership.route(down()) { nil } == .system)
        #expect(ownership.route(up()) { 5 } == .system)
    }

    @Test func targetIsOnlyConsultedOnKeyDown() {
        var ownership = KeyOwnership()
        var consulted = 0
        _ = ownership.route(down()) {
            consulted += 1
            return 5
        }
        _ = ownership.route(repeating()) {
            consulted += 1
            return nil
        }
        _ = ownership.route(up()) {
            consulted += 1
            return nil
        }
        #expect(consulted == 1)
    }

    @Test func orphanRepeatsAndReleasesPassThrough() {
        var ownership = KeyOwnership()
        // The tap started, or was restarted, mid-press: macOS saw the key-down.
        #expect(ownership.route(repeating()) { 5 } == .system)
        #expect(ownership.route(up()) { 5 } == .system)
    }

    @Test func directionsAreIndependent() {
        var ownership = KeyOwnership()
        #expect(ownership.route(down(.up)) { 5 } == .brightside(5))
        #expect(ownership.route(down(.down)) { nil } == .system)
        #expect(ownership.route(up(.up)) { nil } == .brightside(5))
        #expect(ownership.route(up(.down)) { 5 } == .system)
    }

    @Test func resetForgetsPressesInProgress() {
        var ownership = KeyOwnership()
        _ = ownership.route(down()) { 5 }
        ownership.reset()
        #expect(ownership.route(up()) { 5 } == .system)
    }
}
