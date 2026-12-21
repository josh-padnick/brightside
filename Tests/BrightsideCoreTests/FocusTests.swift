import CoreGraphics
import Foundation
import Testing

@testable import BrightsideCore

// A MacBook (1728x1117 points) with a 4K monitor to its right whose bottom edge sits 200pt lower.
private let laptop = DisplayFrame(id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
private let monitor = DisplayFrame(id: 2, frame: CGRect(x: 1728, y: -200, width: 1920, height: 1080))
private let displays = [laptop, monitor]

@Suite struct FocusResolverTests {
    @Test func findsTheDisplayUnderTheCursor() {
        #expect(FocusResolver.display(containing: CGPoint(x: 500, y: 500), in: displays) == 1)
        #expect(FocusResolver.display(containing: CGPoint(x: 2500, y: 0), in: displays) == 2)
    }

    @Test func sharedVerticalEdgeBelongsToTheRightDisplay() {
        #expect(FocusResolver.display(containing: CGPoint(x: 1727.5, y: 500), in: displays) == 1)
        #expect(FocusResolver.display(containing: CGPoint(x: 1728, y: 500), in: displays) == 2)
    }

    @Test func topRowCountsAsInsideAndBottomEdgeDoesNot() {
        // Cocoa reports the top pixel row as y == maxY.
        #expect(FocusResolver.display(containing: CGPoint(x: 10, y: 1117), in: displays) == 1)
        let stacked = [
            DisplayFrame(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100)),
            DisplayFrame(id: 2, frame: CGRect(x: 0, y: 100, width: 100, height: 100)),
        ]
        #expect(FocusResolver.display(containing: CGPoint(x: 50, y: 100), in: stacked) == 1)
        #expect(FocusResolver.display(containing: CGPoint(x: 50, y: 100.5), in: stacked) == 2)
    }

    @Test func fallsBackToTheNearestDisplayOutsideAllFrames() {
        // In the gap below the laptop: 150pt from the laptop, 728pt from the monitor.
        #expect(FocusResolver.display(containing: CGPoint(x: 1000, y: -150), in: displays) == 1)
        // Same gap, but 1pt from the monitor's left edge.
        #expect(FocusResolver.display(containing: CGPoint(x: 1727, y: -190), in: displays) == 2)
        #expect(FocusResolver.display(containing: CGPoint(x: 9000, y: 9000), in: displays) == 2)
    }

    @Test func noDisplaysMeansNoFocus() {
        #expect(FocusResolver.display(containing: .zero, in: []) == nil)
    }
}

@Suite struct FocusDebouncerTests {
    @Test func firstObservationCommitsImmediately() {
        var debouncer = FocusDebouncer(delay: 1)
        #expect(debouncer.observe(1, at: 0) == 1)
        #expect(debouncer.pendingDeadline == nil)
    }

    @Test func switchesOnlyAfterTheCursorStays() {
        var debouncer = FocusDebouncer(delay: 0.3)
        debouncer.observe(1, at: 0)
        #expect(debouncer.observe(2, at: 1.0) == 1)
        #expect(debouncer.pendingDeadline == 1.3)
        #expect(debouncer.observe(2, at: 1.2) == 1)
        #expect(debouncer.observe(2, at: 1.3) == 2)
        #expect(debouncer.pendingDeadline == nil)
    }

    @Test func briefVisitIsIgnored() {
        var debouncer = FocusDebouncer(delay: 0.3)
        debouncer.observe(1, at: 0)
        debouncer.observe(2, at: 1.0)
        #expect(debouncer.observe(1, at: 1.1) == 1)
        #expect(debouncer.pendingDeadline == nil)
        // Returning to display 2 later starts a fresh wait instead of reusing the old one.
        #expect(debouncer.observe(2, at: 1.5) == 1)
        #expect(debouncer.observe(2, at: 1.7) == 1)
        #expect(debouncer.observe(2, at: 1.8) == 2)
    }

    @Test func movingToAThirdDisplayRestartsTheWait() {
        var debouncer = FocusDebouncer(delay: 0.3)
        debouncer.observe(1, at: 0)
        debouncer.observe(2, at: 1.0)
        #expect(debouncer.observe(3, at: 1.2) == 1)
        #expect(debouncer.observe(3, at: 1.4) == 1)
        #expect(debouncer.observe(3, at: 1.5) == 3)
    }

    @Test func zeroDelaySwitchesImmediately() {
        var debouncer = FocusDebouncer(delay: 0)
        debouncer.observe(1, at: 0)
        #expect(debouncer.observe(2, at: 0.01) == 2)
    }

    @Test func unknownDisplayKeepsCurrentFocus() {
        var debouncer = FocusDebouncer(delay: 0)
        debouncer.observe(1, at: 0)
        #expect(debouncer.observe(nil, at: 1) == 1)
    }

    @Test func resetForgetsEverything() {
        var debouncer = FocusDebouncer(delay: 0.3)
        debouncer.observe(1, at: 0)
        debouncer.observe(2, at: 1)
        debouncer.reset()
        #expect(debouncer.focused == nil)
        #expect(debouncer.pendingDeadline == nil)
        #expect(debouncer.observe(2, at: 1.01) == 2)
    }
}
