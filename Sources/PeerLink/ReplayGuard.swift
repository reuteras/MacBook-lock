import Foundation

/// Timing defaults and ranges (spec §8.5). All values in milliseconds.
public enum PeerTiming {
    public static let defaultHeartbeatIntervalMs = 5_000
    public static let heartbeatIntervalRangeMs = 2_000...30_000
    /// Offsets of the copies sent on every state change.
    public static let burstOffsetsMs: [Int] = [0, 250, 750]
    public static let defaultTimeoutMs: Int64 = 30_000
    public static let maxTimeoutMs: Int64 = 600_000
    public static let defaultSkewWindowMs: Int64 = 30_000
    public static let skewWindowRangeMs: ClosedRange<Int64> = 5_000...300_000

    /// The smallest heartbeat timeout allowed for a sender interval: max(3 × interval, 10 s).
    public static func minimumTimeoutMs(intervalMs: Int) -> Int64 {
        max(3 * Int64(intervalMs), 10_000)
    }

    /// `configured` raised to the floor for `intervalMs` and capped at the maximum.
    public static func effectiveTimeoutMs(configured: Int64, intervalMs: Int) -> Int64 {
        min(max(configured, minimumTimeoutMs(intervalMs: intervalMs)), maxTimeoutMs)
    }
}

/// Replay protection for messages from one paired Mac (spec §8.7). Holds state in memory only:
/// after a restart, the first fresh message establishes the session.
public struct ReplayGuard: Sendable {
    public let skewWindowMs: Int64
    public private(set) var currentSession: String?
    public private(set) var lastSeq: UInt64 = 0
    public private(set) var sessionFirstTs: Int64 = 0

    public init(skewWindowMs: Int64 = PeerTiming.defaultSkewWindowMs) {
        self.skewWindowMs = skewWindowMs
    }

    /// Steps 5 and 6 of §8.6. On success, records `(session, seq)`; on failure, changes nothing.
    public mutating func accept(session: String, seq: UInt64, timestamp: Int64, nowMs: Int64) throws(PeerRejection) {
        // Overflow-safe: the timestamp comes from the network.
        let (difference, overflow) = timestamp.subtractingReportingOverflow(nowMs)
        guard !overflow, difference.magnitude <= skewWindowMs.magnitude else { throw .clockSkew }

        if session == currentSession {
            guard seq > lastSeq else { throw .replay }
            lastSeq = seq
            return
        }
        // A new session id. Reject it if it started before the current one, so a captured
        // message from an older session cannot roll state back.
        if currentSession != nil, timestamp < sessionFirstTs { throw .replay }
        currentSession = session
        lastSeq = seq
        sessionFirstTs = timestamp
    }
}
