/// What a display says about itself in its EDID, as reported by both CoreGraphics
/// (`CGDisplayVendorNumber` and friends) and the IORegistry framebuffer's `ProductAttributes`.
public struct DisplayIdentity: Hashable, Sendable {
    public let vendor: UInt32
    public let model: UInt32
    /// 0 when the display doesn't report one.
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

    func isSameModel(as other: DisplayIdentity) -> Bool {
        vendor == other.vendor && model == other.model
    }
}

public enum DisplayServiceMatcher {
    /// Assigns DDC channels (`candidates`) to `displays`, one to one. Returns, for each display,
    /// the index of its candidate or nil.
    ///
    /// Adjusting the wrong monitor is worse than not adjusting one, so:
    /// - A display and candidate whose serial numbers are both known must agree exactly.
    /// - Without serials to compare, a pairing on vendor and model alone is accepted only if it
    ///   is the only display and the only candidate of that model.
    /// - A candidate is never given to two displays.
    public static func assign(_ displays: [DisplayIdentity], to candidates: [DisplayIdentity]) -> [Int?] {
        var result = [Int?](repeating: nil, count: displays.count)
        var taken = Set<Int>()

        // Pass 1: identical vendor, model and a known serial.
        for (index, display) in displays.enumerated() where display.serial != 0 {
            let matches = candidates.indices.filter { candidates[$0] == display }
            let claimants = displays.filter { $0 == display }.count
            if matches.count == 1, claimants == 1 {
                result[index] = matches[0]
                taken.insert(matches[0])
            }
        }

        // Pass 2: same model where at least one side lacks a serial, unambiguous on both sides.
        for (index, display) in displays.enumerated() where result[index] == nil {
            let open = candidates.indices.filter { !taken.contains($0) && candidates[$0].isSameModel(as: display) }
            let rivals = displays.indices.filter { result[$0] == nil && displays[$0].isSameModel(as: display) }
            guard open.count == 1, rivals.count == 1 else { continue }
            let candidate = candidates[open[0]]
            let serialsConflict = display.serial != 0 && candidate.serial != 0 && display.serial != candidate.serial
            guard !serialsConflict else { continue }
            result[index] = open[0]
            taken.insert(open[0])
        }
        return result
    }
}

/// Pairs DDC proxies with framebuffers through the IORegistry topology.
///
/// On Apple Silicon, display coprocessor N drives framebuffer `dispextN` and owns the DDC proxy
/// under `dcpextN`. An index claimed by more than one framebuffer or proxy is ambiguous and is
/// left unpaired, so its monitor falls back to software dimming.
public enum DDCTopology {
    /// N from a registry entry name that is exactly `prefix` followed by digits:
    /// "dispext0" -> 0, but "dispext0:dcpav-service-epic:0" -> nil.
    public static func coprocessorIndex(in name: String, prefix: String) -> Int? {
        guard name.hasPrefix(prefix) else { return nil }
        let digits = name.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// For each proxy's coprocessor index, the identity of the monitor it reaches, or nil.
    ///
    /// Pass every framebuffer and proxy found on a coprocessor, including ones whose identity
    /// couldn't be read (nil): ambiguity is judged on all claimants before any details are
    /// considered, so an unreadable duplicate can't make a shared index look unique.
    public static func pair(framebuffers: [(index: Int, identity: DisplayIdentity?)], proxies: [Int]) -> [DisplayIdentity?] {
        var claimants: [Int: [DisplayIdentity?]] = [:]
        for framebuffer in framebuffers {
            claimants[framebuffer.index, default: []].append(framebuffer.identity)
        }
        return proxies.map { index in
            guard proxies.filter({ $0 == index }).count == 1, let matches = claimants[index], matches.count == 1 else { return nil }
            return matches[0]
        }
    }
}
