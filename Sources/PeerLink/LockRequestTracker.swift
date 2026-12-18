import Foundation

/// The outcome of the Mac's latest lock request to the PC (spec §11.3), from the ACKs that
/// answer it. Platform independent, so the Linux tests cover it.
///
/// A request is the burst the Mac sends when it locks (`state_change` with `away`) or on Lock
/// Now (`lock_now`). The agent may act on any copy of the burst, so an ACK's `lock_req` belongs
/// to the request when it names the request's session and a `seq` at or after its first copy.
public struct LockRequestTracker: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Sent; no result yet.
        case pending
        /// The agent reported `lock: locked` for this request.
        case confirmed
        /// The agent reported `lock: failed` for this request. The agent changes that to
        /// `locked` if the lock event still arrives within 60 s (spec §10.4), which then
        /// replaces it with ``confirmed``.
        case failed
        /// An automatic lock the PC skipped because its user paused locking (spec §10.2).
        case paused(untilMs: Int64)
        /// No result for this request within ``confirmTimeoutMs(intervalMs:)``. A late result
        /// still replaces it.
        case unconfirmed
    }

    public struct Request: Equatable, Sendable {
        public var session: String
        /// `seq` of the first copy of the burst.
        public var firstSeq: UInt64
        public var sentAtMs: Int64
        /// Lock Now locks the PC even while it is paused; an automatic lock does not.
        public var isLockNow: Bool
    }

    public private(set) var request: Request?
    public private(set) var outcome: Outcome?

    public init() {}

    /// How long to wait for a result: the agent's 3 s lock check, then the result rides on the
    /// ACK to the next heartbeat, plus 2 s for the network. At least 10 s.
    public static func confirmTimeoutMs(intervalMs: Int) -> Int64 {
        max(10_000, 3_000 + Int64(intervalMs) + 2_000)
    }

    /// Older agents send no `lock` result. For them, as before: an ACK at least this long after
    /// the request reports whether the PC locked (spec §10.4), and ACKs after `legacyWindowMs`
    /// say nothing about it.
    static let legacyMinDelayMs: Int64 = 3_500
    static let legacyWindowMs: Int64 = 20_000

    /// A new request replaces the previous one.
    public mutating func sent(session: String, firstSeq: UInt64, nowMs: Int64, isLockNow: Bool) {
        request = Request(session: session, firstSeq: firstSeq, sentAtMs: nowMs, isLockNow: isLockNow)
        outcome = .pending
    }

    /// Applies an accepted ACK. Returns the new outcome if it changed.
    public mutating func received(_ ack: AckPayload, nowMs: Int64) -> Outcome? {
        guard let request, outcome == .pending || outcome == .unconfirmed || outcome == .failed else { return nil }
        let status = ack.pcStatus
        let next: Outcome?
        if let result = status.lockResult, let lockRequest = status.lockRequest,
            lockRequest.session == request.session, lockRequest.seq >= request.firstSeq {
            switch result {
            case .pending: next = nil
            case .locked: next = .confirmed
            case .failed: next = .failed
            }
        } else if outcome == .failed {
            // Only the agent's own result for this request can change a failure.
            next = nil
        } else if ack.ackSeq >= request.firstSeq, !request.isLockNow, status.isPaused(nowMs: nowMs),
            let until = status.pausedUntil {
            // A paused PC skips automatic locks, so no result for this request will come.
            next = .paused(untilMs: until)
        } else if status.lock == nil, ack.ackSeq >= request.firstSeq {
            next = Self.legacyOutcome(status, elapsedMs: nowMs - request.sentAtMs)
        } else {
            next = nil
        }
        guard let next, next != outcome else { return nil }
        outcome = next
        return next
    }

    /// Call now and then: a request without a result turns unconfirmed after the timeout.
    public mutating func tick(nowMs: Int64, intervalMs: Int) -> Outcome? {
        guard let request, outcome == .pending,
            nowMs - request.sentAtMs >= Self.confirmTimeoutMs(intervalMs: intervalMs)
        else { return nil }
        outcome = .unconfirmed
        return .unconfirmed
    }

    /// An agent without `lock` results: `locked` only tells whether the session is locked, so
    /// trust it only in the window after the lock check has had time to finish.
    private static func legacyOutcome(_ status: PCStatus, elapsedMs: Int64) -> Outcome? {
        guard (legacyMinDelayMs...legacyWindowMs).contains(elapsedMs) else { return nil }
        return status.locked ? .confirmed : .failed
    }
}
