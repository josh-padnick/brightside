/// What a display says about itself in its EDID, as reported by both CoreGraphics
/// (`CGDisplayVendorNumber` and friends) and the IORegistry framebuffer's `ProductAttributes`.
public struct DisplayIdentity: Hashable, Sendable {
    public let vendor: UInt32
    public let model: UInt32
    public let serial: UInt32

    public init(vendor: UInt32, model: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.model = model
        self.serial = serial
    }

    /// A stable key for per-display preferences that survives reconnects and reboots, unlike a
    /// `CGDirectDisplayID`.
    public var key: String {
        "\(vendor)-\(model)-\(serial)"
    }
}

public enum DisplayServiceMatcher {
    /// Picks which of `candidates` drives `display`, returning its index.
    ///
    /// An exact vendor, model and serial match wins. Without one, a single candidate with the same
    /// vendor and model is accepted, since some monitors report no serial on one side. Anything
    /// ambiguous returns nil: adjusting the wrong monitor is worse than not adjusting one.
    public static func match(_ display: DisplayIdentity, in candidates: [DisplayIdentity]) -> Int? {
        let exact = candidates.indices.filter { candidates[$0] == display }
        if exact.count == 1 {
            return exact[0]
        }
        guard exact.isEmpty else { return nil }
        let sameModel = candidates.indices.filter {
            candidates[$0].vendor == display.vendor && candidates[$0].model == display.model
        }
        return sameModel.count == 1 ? sameModel[0] : nil
    }
}
