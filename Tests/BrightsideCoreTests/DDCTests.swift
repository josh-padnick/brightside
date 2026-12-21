import Testing

@testable import BrightsideCore

@Suite struct DDCTests {
    @Test func encodesGetRequestWithChecksum() {
        // 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10 == 0xAC
        #expect(DDC.getRequest(code: 0x10) == [0x82, 0x01, 0x10, 0xAC])
    }

    @Test func encodesSetRequestWithChecksum() {
        let packet = DDC.setRequest(code: 0x10, value: 75)
        #expect(Array(packet.prefix(5)) == [0x84, 0x03, 0x10, 0x00, 0x4B])
        #expect(packet[5] == [0x6E, 0x51, 0x84, 0x03, 0x10, 0x00, 0x4B].reduce(0, ^))
        #expect(DDC.setRequest(code: 0x10, value: 0x1234)[3...4] == [0x12, 0x34])
    }

    // Captured from an LG HDR 4K over USB-C on an M5 MacBook Pro.
    private let brightnessReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x64, 0xA4]
    private let contrastReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x12, 0x00, 0x00, 0x64, 0x00, 0x40, 0x82]
    /// A busy monitor's null message, followed by stale bytes from an earlier contrast reply.
    private let nullReplyWithStaleTail: [UInt8] = [0x6E, 0x80, 0xBE, 0x00, 0x12, 0x00, 0x00, 0x64, 0x00, 0x40, 0x82]

    @Test func parsesRealReplies() {
        #expect(DDC.parseReply(brightnessReply, code: 0x10) == DDC.Reading(current: 100, maximum: 100))
        #expect(DDC.parseReply(contrastReply, code: 0x12) == DDC.Reading(current: 64, maximum: 100))
    }

    @Test func rejectsNullMessagesAndStaleReplies() {
        #expect(DDC.parseReply(nullReplyWithStaleTail, code: 0x10) == nil)
        #expect(DDC.parseReply(nullReplyWithStaleTail, code: 0x12) == nil)
        // A valid contrast reply is not a brightness reading.
        #expect(DDC.parseReply(contrastReply, code: 0x10) == nil)
    }

    @Test func rejectsCorruptReplies() {
        var corrupt = brightnessReply
        corrupt[9] = 0x63
        #expect(DDC.parseReply(corrupt, code: 0x10) == nil)
        #expect(DDC.parseReply(Array(brightnessReply.prefix(10)), code: 0x10) == nil)
        var unsupported = brightnessReply
        unsupported[3] = 0x01
        #expect(DDC.parseReply(unsupported, code: 0x10) == nil)
    }
}

@Suite struct DisplayServiceMatcherTests {
    private let lg = DisplayIdentity(vendor: 7789, model: 30471, serial: 172827)

    @Test func matchesExactly() {
        let other = DisplayIdentity(vendor: 4268, model: 41234, serial: 1)
        #expect(DisplayServiceMatcher.match(lg, in: [other, lg]) == 1)
    }

    @Test func acceptsAUniqueModelMatchWhenSerialsDisagree() {
        let noSerial = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        #expect(DisplayServiceMatcher.match(lg, in: [noSerial]) == 0)
    }

    @Test func refusesToGuessBetweenIdenticalMonitors() {
        let twin = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        #expect(DisplayServiceMatcher.match(twin, in: [twin, twin]) == nil)
        let a = DisplayIdentity(vendor: 7789, model: 30471, serial: 1)
        let b = DisplayIdentity(vendor: 7789, model: 30471, serial: 2)
        #expect(DisplayServiceMatcher.match(twin, in: [a, b]) == nil)
    }

    @Test func findsNothingForAnUnknownMonitor() {
        #expect(DisplayServiceMatcher.match(lg, in: []) == nil)
        #expect(DisplayServiceMatcher.match(lg, in: [DisplayIdentity(vendor: 1, model: 2, serial: 3)]) == nil)
    }

    @Test func keyIsStable() {
        #expect(lg.key == "7789-30471-172827")
    }
}
