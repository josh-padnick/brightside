import CoreGraphics

/// Matches `CGDirectDisplayID`, which is what `NSScreen` reports as `NSScreenNumber`.
public typealias DisplayID = UInt32

/// A display and its frame in Cocoa global coordinates (origin at the bottom-left of the
/// primary display, y growing upward), as reported by `NSScreen.frame`.
public struct DisplayFrame: Equatable, Sendable {
    public let id: DisplayID
    public let frame: CGRect

    public init(id: DisplayID, frame: CGRect) {
        self.id = id
        self.frame = frame
    }
}

public enum FocusResolver {
    /// Returns the display the cursor is on.
    ///
    /// `NSEvent.mouseLocation` uses Cocoa coordinates, so the top row of pixels on a display
    /// reports `y == frame.maxY` and the right-most column reports `x < frame.maxX`. That makes
    /// the hit test half-open on x (`[minX, maxX)`) and on y (`(minY, maxY]`), the same rule
    /// `NSMouseInRect` uses for unflipped views. Adjacent displays therefore never both claim
    /// a shared edge.
    ///
    /// If the point lands in no display (which can happen briefly while displays are being
    /// reconfigured), the nearest display wins so focus never disappears.
    public static func display(containing point: CGPoint, in displays: [DisplayFrame]) -> DisplayID? {
        if let hit = displays.first(where: { contains($0.frame, point) }) {
            return hit.id
        }
        return displays.min { distanceSquared(from: point, to: $0.frame) < distanceSquared(from: point, to: $1.frame) }?.id
    }

    static func contains(_ rect: CGRect, _ point: CGPoint) -> Bool {
        point.x >= rect.minX && point.x < rect.maxX && point.y > rect.minY && point.y <= rect.maxY
    }

    static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
