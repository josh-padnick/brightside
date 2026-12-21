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
    @Test func stepsInSixteenths() {
        #expect(BrightnessStepper.step(from: 0.5, direction: .up, fine: false) == 0.5625)
        #expect(BrightnessStepper.step(from: 0.5, direction: .down, fine: false) == 0.4375)
    }

    @Test func fineStepsInSixtyFourths() {
        #expect(BrightnessStepper.step(from: 0.5, direction: .up, fine: true) == 0.515625)
    }

    @Test func snapsOffGridValuesToTheNeighboringStep() {
        // 0.53 sits between 0.5 and 0.5625.
        #expect(BrightnessStepper.step(from: 0.53, direction: .up, fine: false) == 0.5625)
        #expect(BrightnessStepper.step(from: 0.53, direction: .down, fine: false) == 0.5)
    }

    @Test func toleratesFloatNoiseOnGridValues() {
        // The built-in display reported exactly this; it must be treated as step 5.
        #expect(BrightnessStepper.step(from: 0.3124999, direction: .up, fine: false) == 0.375)
        #expect(BrightnessStepper.step(from: 0.3125001, direction: .down, fine: false) == 0.25)
    }

    @Test func clampsAtTheEnds() {
        #expect(BrightnessStepper.step(from: 1, direction: .up, fine: false) == 1)
        #expect(BrightnessStepper.step(from: 0, direction: .down, fine: false) == 0)
        #expect(BrightnessStepper.step(from: .nan, direction: .up, fine: false) == 0.0625)
    }

    @Test func walksTheWholeRangeInSixteenPresses() {
        var value = 0.0
        for _ in 0..<16 {
            value = BrightnessStepper.step(from: value, direction: .up, fine: false)
        }
        #expect(value == 1)
    }
}
