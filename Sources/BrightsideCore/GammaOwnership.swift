/// One display's red, green and blue gamma tables.
public struct GammaTable: Equatable, Sendable {
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]

    public init(red: [Float], green: [Float], blue: [Float]) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public func scaled(by factor: Float) -> GammaTable {
        GammaTable(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
    }

    /// Whether every entry of every channel is within `tolerance` of `other`'s.
    public func matches(_ other: GammaTable, tolerance: Float) -> Bool {
        func close(_ a: [Float], _ b: [Float]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
        }
        return close(red, other.red) && close(green, other.green) && close(blue, other.blue)
    }
}

/// Reads and writes one display's gamma table.
public protocol GammaDisplay {
    func readGamma() -> GammaTable?
    func writeGamma(_ table: GammaTable) -> Bool
}

/// Dims a display through its gamma table without ever disturbing a table someone else set.
///
/// One rule decides ownership everywhere: the display's table is Brightside's if it matches the
/// last table Brightside wrote, within `tolerance` (displays may quantize what they store).
/// - Before every write, the current table is read. If it isn't Brightside's, someone else
///   changed it, and it becomes the new undimmed baseline: Brightside dims on top of the other
///   app's table instead of overwriting it. A table matching the baseline (macOS reset it, e.g.
///   after sleep) is simply dimmed again.
/// - Because a table is only adopted when it isn't Brightside's, Brightside's own output can
///   never become the baseline, so dimming can't compound.
/// - Releasing restores the baseline only if the table is still Brightside's. If the table can't
///   be read or the restore fails, ownership is kept so the release can be retried.
public struct GammaOwnership<Display: GammaDisplay> {
    public enum ApplyResult: Equatable, Sendable {
        case applied
        /// Someone else had changed the table; it's now the baseline and dimmed.
        case rebased
        case failed
    }

    public enum ReleaseResult: Equatable, Sendable {
        /// The baseline is back on screen.
        case restored
        /// The table had been changed by someone else, and was left alone.
        case leftExternalTable
        /// Nothing was dimmed.
        case nothingToRelease
        /// The table couldn't be read or written; still owned, so retry later.
        case retry
    }

    public static var tolerance: Float { 0.004 }

    public let display: Display
    public private(set) var baseline: GammaTable?
    public private(set) var lastWritten: GammaTable?
    /// The dimming currently written, 0 when nothing is owned.
    public private(set) var level: Double = 0

    public init(display: Display) {
        self.display = display
    }

    public var ownsTable: Bool { lastWritten != nil }

    /// Dims to `level` (0 exclusive...1), claiming the table if not already owned.
    public mutating func apply(level: Double) -> ApplyResult {
        guard let current = display.readGamma() else { return .failed }
        var result = ApplyResult.applied
        if let lastWritten, let baseline {
            if !current.matches(lastWritten, tolerance: Self.tolerance) {
                if !current.matches(baseline, tolerance: Self.tolerance) {
                    self.baseline = current
                }
                result = .rebased
            }
        } else {
            baseline = current
        }
        guard let baseline else { return .failed }
        let level = min(max(level, 0), 1)
        let table = baseline.scaled(by: Float(1 - level))
        guard display.writeGamma(table) else {
            // Nothing new was written, so ownership is exactly what it was before.
            return .failed
        }
        lastWritten = table
        self.level = level
        return result
    }

    /// Re-applies the current level if the table changed behind Brightside's back.
    public mutating func check() -> ApplyResult {
        guard ownsTable else { return .applied }
        guard let current = display.readGamma() else { return .failed }
        if let lastWritten, current.matches(lastWritten, tolerance: Self.tolerance) {
            return .applied
        }
        return apply(level: level)
    }

    /// Gives the table back, restoring the baseline only if the table is still Brightside's.
    public mutating func release() -> ReleaseResult {
        guard let lastWritten, let baseline else { return .nothingToRelease }
        guard let current = display.readGamma() else { return .retry }
        if current.matches(lastWritten, tolerance: Self.tolerance) {
            guard display.writeGamma(baseline) else { return .retry }
            forget()
            return .restored
        }
        forget()
        return .leftExternalTable
    }

    private mutating func forget() {
        baseline = nil
        lastWritten = nil
        level = 0
    }
}

/// Hands gamma ownership from one owner to the next for each display.
///
/// When the display list is rebuilt (after wake or a configuration change), each display gets a
/// new owner. If the old owner couldn't give its table back, a fresh owner would read the
/// still-dimmed table as its baseline and dim it again. Instead, an owner whose release must be
/// retried is kept for its display and handed to that display's next owner, which continues from
/// the true baseline.
public struct GammaOwners<Display: GammaDisplay> {
    private var pending: [DisplayID: GammaOwnership<Display>] = [:]

    public init() {}

    /// Displays with a release still to retry.
    public var pendingDisplays: Set<DisplayID> { Set(pending.keys) }

    /// The owner a display should use: its pending owner if one is waiting, else a new one.
    public mutating func acquire(for id: DisplayID, display: Display) -> GammaOwnership<Display> {
        pending.removeValue(forKey: id) ?? GammaOwnership(display: display)
    }

    /// Releases an owner, keeping it for its display if the release must be retried. Returns
    /// whether nothing is owned any more.
    @discardableResult
    public mutating func release(_ owner: GammaOwnership<Display>, for id: DisplayID) -> Bool {
        var owner = owner
        switch owner.release() {
        case .restored, .leftExternalTable, .nothingToRelease:
            return true
        case .retry:
            pending[id] = owner
            return false
        }
    }

    /// Retries every pending release.
    public mutating func retryPending() {
        for (id, owner) in pending {
            pending.removeValue(forKey: id)
            release(owner, for: id)
        }
    }
}
