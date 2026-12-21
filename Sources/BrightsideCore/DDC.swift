/// DDC/CI message encoding for monitor control over I2C.
///
/// Messages go to the monitor at I2C address 0x37 with sub-address 0x51. Every message ends with
/// a checksum: the XOR of the destination address (0x6E for requests, 0x50 for replies) and every
/// byte before the checksum.
public enum DDC {
    public static let i2cAddress: UInt32 = 0x37
    public static let subAddress: UInt32 = 0x51
    /// VCP feature code for luminance, i.e. backlight brightness.
    public static let brightness: UInt8 = 0x10
    /// Length of a "Get VCP Feature" reply including its checksum.
    public static let replyLength = 11

    private static let requestChecksumSeed: UInt8 = 0x6E ^ 0x51
    private static let replyChecksumSeed: UInt8 = 0x50

    /// "Get VCP Feature" request for `code`.
    public static func getRequest(code: UInt8) -> [UInt8] {
        withRequestChecksum([0x82, 0x01, code])
    }

    /// "Set VCP Feature" request setting `code` to `value`.
    public static func setRequest(code: UInt8, value: UInt16) -> [UInt8] {
        withRequestChecksum([0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    public struct Reading: Equatable, Sendable {
        public let current: UInt16
        public let maximum: UInt16
    }

    /// Parses a "Get VCP Feature" reply for `code`.
    ///
    /// Returns nil for a busy monitor's null message, a corrupt reply, or a stale reply left over
    /// from a request for a different feature.
    public static func parseReply(_ bytes: [UInt8], code: UInt8) -> Reading? {
        guard bytes.count >= replyLength,
            bytes[0] == 0x6E,  // source: the display
            bytes[1] == 0x88,  // 8 data bytes follow
            bytes[2] == 0x02,  // opcode: VCP feature reply
            bytes[3] == 0x00,  // result: no error
            bytes[4] == code
        else { return nil }
        let checksum = bytes[0..<10].reduce(replyChecksumSeed, ^)
        guard checksum == bytes[10] else { return nil }
        let maximum = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let current = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        guard maximum > 0 else { return nil }
        return Reading(current: min(current, maximum), maximum: maximum)
    }

    private static func withRequestChecksum(_ body: [UInt8]) -> [UInt8] {
        body + [body.reduce(requestChecksumSeed, ^)]
    }
}
