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
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .up, fine: false), 0.56))
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .down, fine: false), 0.48))
    }

    @Test func fineStepsInOnePercent() {
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .up, fine: true), 0.53))
        #expect(close(BrightnessStepper.step(from: 0.52, direction: .down, fine: true), 0.51))
    }

    @Test func snapsOffGridValuesToTheNeighboringStep() {
        // 0.5 sits between 0.48 and 0.52.
        #expect(close(BrightnessStepper.step(from: 0.5, direction: .up, fine: false), 0.52))
        #expect(close(BrightnessStepper.step(from: 0.5, direction: .down, fine: false), 0.48))
    }

    @Test func toleratesFloatNoiseOnGridValues() {
        // Float32 rounding of 40% must still count as exactly 40%.
        #expect(close(BrightnessStepper.step(from: Double(Float(0.4)), direction: .up, fine: false), 0.44))
        #expect(close(BrightnessStepper.step(from: 0.3999999, direction: .up, fine: false), 0.44))
        #expect(close(BrightnessStepper.step(from: 0.4000001, direction: .down, fine: false), 0.36))
    }

    @Test func clampsAtTheEnds() {
        #expect(BrightnessStepper.step(from: 1, direction: .up, fine: false) == 1)
        #expect(BrightnessStepper.step(from: 0, direction: .down, fine: false) == 0)
        #expect(close(BrightnessStepper.step(from: .nan, direction: .up, fine: false), 0.04))
    }

    @Test func walksTheWholeRangeInTwentyFivePresses() {
        var value = 0.0
        for _ in 0..<BrightnessStepper.steps {
            value = BrightnessStepper.step(from: value, direction: .up, fine: false)
        }
        #expect(value == 1)
    }
}
