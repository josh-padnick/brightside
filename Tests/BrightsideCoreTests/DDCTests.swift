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
    private let dell = DisplayIdentity(vendor: 4268, model: 41234, serial: 1)

    @Test func matchesExactly() {
        #expect(DisplayServiceMatcher.assign([lg, dell], to: [dell, lg]) == [1, 0])
    }

    @Test func acceptsAUniqueModelMatchWhenOneSideHasNoSerial() {
        let noSerial = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        #expect(DisplayServiceMatcher.assign([lg], to: [noSerial]) == [0])
        #expect(DisplayServiceMatcher.assign([noSerial], to: [lg]) == [0])
    }

    @Test func rejectsConflictingSerials() {
        let otherUnit = DisplayIdentity(vendor: 7789, model: 30471, serial: 999)
        #expect(DisplayServiceMatcher.assign([lg], to: [otherUnit]) == [nil])
    }

    @Test func neverGivesOneChannelToTwoDisplays() {
        // Two identical monitors without serials, but only one exposes DDC.
        let twin = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        #expect(DisplayServiceMatcher.assign([twin, twin], to: [twin]) == [nil, nil])
        // Two serial-less twins with two channels: still ambiguous which is which.
        #expect(DisplayServiceMatcher.assign([twin, twin], to: [twin, twin]) == [nil, nil])
    }

    @Test func distinguishesIdenticalModelsBySerial() {
        let a = DisplayIdentity(vendor: 7789, model: 30471, serial: 1)
        let b = DisplayIdentity(vendor: 7789, model: 30471, serial: 2)
        #expect(DisplayServiceMatcher.assign([a, b], to: [b, a]) == [1, 0])
        // One unit's channel is missing: the other must not borrow a mismatched one.
        #expect(DisplayServiceMatcher.assign([a, b], to: [b]) == [nil, 0])
    }

    @Test func refusesDuplicateKnownSerials() {
        // Two displays claiming the same full identity can't be told apart.
        #expect(DisplayServiceMatcher.assign([lg, lg], to: [lg]) == [nil, nil])
        // Two channels claiming the same identity: also ambiguous.
        #expect(DisplayServiceMatcher.assign([lg], to: [lg, lg]) == [nil])
    }

    @Test func refusesASerialLessDisplayWithSeveralCandidates() {
        let noSerial = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        let a = DisplayIdentity(vendor: 7789, model: 30471, serial: 1)
        let b = DisplayIdentity(vendor: 7789, model: 30471, serial: 2)
        #expect(DisplayServiceMatcher.assign([noSerial], to: [a, b]) == [nil])
    }

    @Test func fallsBackForTheRemainingPairAfterAnExactMatch() {
        // One unit matches exactly; the other has no serial and is the only one left.
        let noSerial = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        let channelWithoutSerial = DisplayIdentity(vendor: 7789, model: 30471, serial: 0)
        #expect(DisplayServiceMatcher.assign([lg, noSerial], to: [channelWithoutSerial, lg]) == [1, 0])
    }

    @Test func findsNothingForAnUnknownMonitor() {
        #expect(DisplayServiceMatcher.assign([lg], to: []) == [nil])
        #expect(DisplayServiceMatcher.assign([lg], to: [DisplayIdentity(vendor: 1, model: 2, serial: 3)]) == [nil])
    }

    @Test func keyIsStable() {
        #expect(lg.key == "7789-30471-172827")
    }
}

@Suite struct DDCTopologyTests {
    private let lg = DisplayIdentity(vendor: 7789, model: 30471, serial: 172827)
    private let dell = DisplayIdentity(vendor: 4268, model: 41234, serial: 1)

    @Test func parsesOnlyExactCoprocessorNames() {
        #expect(DDCTopology.coprocessorIndex(in: "dispext0", prefix: "dispext") == 0)
        #expect(DDCTopology.coprocessorIndex(in: "dcpext12", prefix: "dcpext") == 12)
        #expect(DDCTopology.coprocessorIndex(in: "dispext0:dcpav-service-epic:0", prefix: "dispext") == nil)
        #expect(DDCTopology.coprocessorIndex(in: "dispext", prefix: "dispext") == nil)
        #expect(DDCTopology.coprocessorIndex(in: "disp0", prefix: "dispext") == nil)
        #expect(DDCTopology.coprocessorIndex(in: "dcpext٣", prefix: "dcpext") == nil)  // non-ASCII digit
    }

    @Test func pairsProxiesWithTheirCoprocessorsFramebuffer() {
        // Registry order doesn't matter: each proxy finds its own coprocessor's framebuffer.
        let pairs = DDCTopology.pair(framebuffers: [(1, dell), (0, lg)], proxies: [0, 1])
        #expect(pairs == [lg, dell])
    }

    @Test func leavesProxiesWithoutAFramebufferUnpaired() {
        #expect(DDCTopology.pair(framebuffers: [(0, lg)], proxies: [2]) == [nil])
    }

    @Test func countsUnreadableClaimantsAsAmbiguity() {
        // Two framebuffers share an index but only one has a readable identity.
        #expect(DDCTopology.pair(framebuffers: [(0, lg), (0, nil)], proxies: [0]) == [nil])
        // A lone framebuffer whose identity can't be read pairs with nothing.
        #expect(DDCTopology.pair(framebuffers: [(0, nil)], proxies: [0]) == [nil])
    }

    @Test func refusesAnIndexClaimedTwice() {
        // Two framebuffers on one coprocessor: ambiguous.
        #expect(DDCTopology.pair(framebuffers: [(0, lg), (0, dell)], proxies: [0]) == [nil])
        // Two proxies on one coprocessor: also ambiguous, for both.
        #expect(DDCTopology.pair(framebuffers: [(0, lg)], proxies: [0, 0]) == [nil, nil])
    }
}
