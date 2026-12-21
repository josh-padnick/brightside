import Foundation

/// Decides which display is focused, ignoring brief visits to another display.
///
/// Sweeping the cursor across a display on the way somewhere else should not flash that
/// display bright. A new display only takes focus after the cursor has stayed on it for
/// `delay` seconds. The first observation commits immediately so the app starts in a
/// sensible state.
public struct FocusDebouncer: Equatable, Sendable {
    public var delay: TimeInterval
    public private(set) var focused: DisplayID?
    private var candidate: DisplayID?
    private var candidateSince: TimeInterval = 0

    public init(delay: TimeInterval) {
        self.delay = delay
    }

    /// The time at which a pending switch becomes due, so the caller can re-check then even
    /// if the cursor stops moving.
    public var pendingDeadline: TimeInterval? {
        candidate == nil ? nil : candidateSince + delay
    }

    /// Records that the cursor is on `display` at `time` and returns the focused display.
    @discardableResult
    public mutating func observe(_ display: DisplayID?, at time: TimeInterval) -> DisplayID? {
        guard let display else {
            return focused
        }
        if focused == nil || display == focused {
            focused = display
            candidate = nil
            return focused
        }
        if candidate != display {
            candidate = display
            candidateSince = time
        }
        if time - candidateSince >= delay {
            focused = display
            candidate = nil
        }
        return focused
    }

    /// Forgets all history, e.g. after displays are added or removed.
    public mutating func reset() {
        focused = nil
        candidate = nil
    }
}
