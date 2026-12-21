import BrightsideCore
import Foundation
import os

/// Reads and writes a monitor's backlight over DDC/CI.
///
/// DDC is slow (tens of milliseconds per message) and monitors reply "busy" when rushed, so all
/// traffic, for every monitor and every worker, runs on one serial queue. A worker replaced after
/// a reconnect therefore can't overlap with its successor. Writes coalesce: holding a brightness key or dragging a
/// slider sends only the latest value once the bus is free, never a backlog.
final class DDCBrightness: @unchecked Sendable {
    private struct State {
        var maximum: UInt16 = 100
        var pending: UInt16?
        var draining = false
        /// Set when the channel may no longer reach this monitor; nothing more is sent.
        var invalidated = false
    }

    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "ddc")
    // Timings that a real LG HDR 4K needed to answer reliably. Faster reads return null messages.
    private static let requestRepeats = 2
    private static let gapBetweenRequests: useconds_t = 10_000
    private static let replyDelay: useconds_t = 50_000
    private static let retryDelay: useconds_t = 20_000
    private static let readAttempts = 5
    private static let gapBetweenWrites: useconds_t = 20_000

    private static let queue = DispatchQueue(label: "app.brightside.ddc", qos: .userInitiated)

    private let service: CFTypeRef
    private let displayID: DisplayID
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(service: CFTypeRef, displayID: DisplayID) {
        self.service = service
        self.displayID = displayID
    }

    /// Drops unsent writes and refuses new traffic, e.g. after a reconnect or wake may have
    /// changed which monitor this channel reaches. Every transfer re-checks this, so a request
    /// already under way stops at its next message; one I2C call already executing can't be
    /// recalled.
    func invalidate() {
        state.withLock { state in
            state.invalidated = true
            state.pending = nil
        }
    }

    private var isInvalidated: Bool {
        state.withLock { $0.invalidated }
    }

    /// The monitor's current brightness in `0...1`, or nil if it didn't answer.
    func read() async -> Double? {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: self.readNow()) }
        }
    }

    /// Queues `value` (in `0...1`) to be sent, replacing any value not yet sent.
    func write(_ value: Double) {
        let shouldStart = state.withLock { state in
            guard !state.invalidated else { return false }
            state.pending = UInt16((min(max(value, 0), 1) * Double(state.maximum)).rounded())
            let alreadyDraining = state.draining
            state.draining = true
            return !alreadyDraining
        }
        if shouldStart {
            Self.queue.async { self.drain() }
        }
    }

    private func readNow() -> Double? {
        let request = DDC.getRequest(code: DDC.brightness)
        for attempt in 1...Self.readAttempts {
            for _ in 0..<Self.requestRepeats {
                guard !isInvalidated else { return nil }
                _ = IOAVServiceAPI.write(service, request)
                usleep(Self.gapBetweenRequests)
            }
            usleep(Self.replyDelay)
            guard !isInvalidated else { return nil }
            if let reply = IOAVServiceAPI.read(service, count: DDC.replyLength),
                let reading = DDC.parseReply(reply, code: DDC.brightness)
            {
                state.withLock { $0.maximum = reading.maximum }
                Self.log.info("display \(self.displayID): read \(reading.current)/\(reading.maximum) on attempt \(attempt)")
                return Double(reading.current) / Double(reading.maximum)
            }
            usleep(Self.retryDelay)
        }
        Self.log.error("display \(self.displayID): no brightness reply after \(Self.readAttempts) attempts")
        return nil
    }

    private func drain() {
        while let raw = takePending() {
            let request = DDC.setRequest(code: DDC.brightness, value: raw)
            var sent = false
            for _ in 0..<Self.requestRepeats {
                guard !isInvalidated else { break }
                sent = IOAVServiceAPI.write(service, request) || sent
                usleep(Self.gapBetweenRequests)
            }
            Self.log.debug("display \(self.displayID): wrote \(raw) (\(sent ? "ok" : "failed", privacy: .public))")
            usleep(Self.gapBetweenWrites)
        }
    }

    private func takePending() -> UInt16? {
        state.withLock { state in
            guard !state.invalidated, let pending = state.pending else {
                state.draining = false
                return nil
            }
            state.pending = nil
            return pending
        }
    }
}
