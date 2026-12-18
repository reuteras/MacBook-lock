import Foundation
import XCTest
@testable import PeerLink

/// Per-request lock outcomes on the Mac (spec §11.3, issue #23).
final class LockRequestTrackerTests: XCTestCase {
    private let session = "0a1b2c3d4e5f6071"
    private let start: Int64 = 1_765_894_125_000
    private let interval = PeerTiming.defaultHeartbeatIntervalMs

    /// A tracker with one request whose burst starts at `seq` 10.
    private func tracker(lockNow: Bool = false) -> LockRequestTracker {
        var tracker = LockRequestTracker()
        tracker.sent(session: session, firstSeq: 10, nowMs: start, isLockNow: lockNow)
        return tracker
    }

    private func ack(
        seq: UInt64, locked: Bool = false, lock: PeerLockResult? = nil, requestSeq: UInt64? = nil,
        requestSession: String? = nil, pausedUntil: Int64? = nil
    ) -> AckPayload {
        let request = requestSeq.map { PeerLockRequest(session: requestSession ?? session, seq: $0) }
        return AckPayload(
            ackSession: session, ackSeq: seq, timestamp: start,
            pcStatus: PCStatus(
                locked: locked, pausedUntil: pausedUntil, agentVersion: "0.4.0", lock: lock, lockRequest: request
            )
        )
    }

    func testStartsPending() {
        XCTAssertNil(LockRequestTracker().outcome)
        XCTAssertEqual(tracker().outcome, .pending)
    }

    func testPendingThenLockedForAnyCopyOfTheBurst() {
        var tracker = tracker()
        XCTAssertNil(tracker.received(ack(seq: 10, lock: .pending, requestSeq: 11), nowMs: start + 100))
        XCTAssertEqual(tracker.outcome, .pending)
        XCTAssertEqual(
            tracker.received(ack(seq: 13, locked: true, lock: .locked, requestSeq: 11), nowMs: start + 5_000),
            .confirmed
        )
    }

    func testFailedIsReported() {
        var tracker = tracker()
        XCTAssertEqual(tracker.received(ack(seq: 12, lock: .failed, requestSeq: 10), nowMs: start + 4_000), .failed)
        XCTAssertNil(tracker.received(ack(seq: 13, lock: .failed, requestSeq: 10), nowMs: start + 9_000), "once")
    }

    func testLateLockReplacesFailed() {
        var tracker = tracker()
        _ = tracker.received(ack(seq: 12, lock: .failed, requestSeq: 10), nowMs: start + 4_000)
        // The lock event arrived after all (agent: within 60 s), same lock_req.
        XCTAssertEqual(
            tracker.received(ack(seq: 20, locked: true, lock: .locked, requestSeq: 10), nowMs: start + 40_000),
            .confirmed
        )
    }

    func testOnlyTheAgentsResultChangesAFailure() {
        var tracker = tracker()
        _ = tracker.received(ack(seq: 12, lock: .failed, requestSeq: 10), nowMs: start + 4_000)
        // No lock result (legacy rule) or a pause does not turn a failure into something else.
        XCTAssertNil(tracker.received(ack(seq: 13, locked: true), nowMs: start + 5_000))
        XCTAssertNil(tracker.received(ack(seq: 14, pausedUntil: start + 3_600_000), nowMs: start + 6_000))
        XCTAssertNil(tracker.received(ack(seq: 15, locked: true, lock: .locked, requestSeq: 4), nowMs: start + 7_000))
        XCTAssertEqual(tracker.outcome, .failed)
    }

    func testResultForAnOlderRequestIsIgnored() {
        var tracker = tracker()
        // The PC still reports its previous lock (seq 4) and is locked now: not this request.
        XCTAssertNil(tracker.received(ack(seq: 12, locked: true, lock: .locked, requestSeq: 4), nowMs: start + 5_000))
        XCTAssertNil(tracker.received(
            ack(seq: 12, locked: true, lock: .locked, requestSeq: 11, requestSession: "ffffffffffffffff"),
            nowMs: start + 5_000
        ))
        XCTAssertEqual(tracker.outcome, .pending)
    }

    func testNoResultTurnsUnconfirmedAfterTheTimeout() {
        var tracker = tracker()
        let timeout = LockRequestTracker.confirmTimeoutMs(intervalMs: interval)
        XCTAssertEqual(timeout, 10_000)
        XCTAssertNil(tracker.tick(nowMs: start + timeout - 1, intervalMs: interval))
        XCTAssertEqual(tracker.tick(nowMs: start + timeout, intervalMs: interval), .unconfirmed)
        XCTAssertNil(tracker.tick(nowMs: start + timeout + 5_000, intervalMs: interval), "reported once")
    }

    func testLateResultReplacesUnconfirmed() {
        var tracker = tracker()
        _ = tracker.tick(nowMs: start + 60_000, intervalMs: interval)
        XCTAssertEqual(
            tracker.received(ack(seq: 30, locked: true, lock: .locked, requestSeq: 10), nowMs: start + 61_000),
            .confirmed
        )
    }

    func testTimeoutFollowsTheHeartbeatInterval() {
        XCTAssertEqual(LockRequestTracker.confirmTimeoutMs(intervalMs: 2_000), 10_000)
        XCTAssertEqual(LockRequestTracker.confirmTimeoutMs(intervalMs: 30_000), 35_000)
    }

    func testPausedPCSkipsAnAutomaticLock() {
        var tracker = tracker()
        let until = start + 3_600_000
        XCTAssertEqual(tracker.received(ack(seq: 10, pausedUntil: until), nowMs: start + 100), .paused(untilMs: until))
        XCTAssertNil(tracker.tick(nowMs: start + 60_000, intervalMs: interval), "paused is not unconfirmed")
    }

    func testPauseDoesNotExcuseLockNow() {
        var tracker = tracker(lockNow: true)
        XCTAssertNil(tracker.received(ack(seq: 10, pausedUntil: start + 3_600_000), nowMs: start + 100))
        XCTAssertEqual(tracker.outcome, .pending)
    }

    func testAckForAnEarlierMessageSaysNothing() {
        var tracker = tracker()
        XCTAssertNil(tracker.received(ack(seq: 9, pausedUntil: start + 3_600_000), nowMs: start + 100))
        XCTAssertNil(tracker.received(ack(seq: 9), nowMs: start + 5_000), "legacy: ACK of an older message")
        XCTAssertEqual(tracker.outcome, .pending)
    }

    // MARK: - Agents without lock results (0.3.0 and older)

    func testLegacyAgentLockedInTheWindow() {
        var tracker = tracker()
        XCTAssertNil(tracker.received(ack(seq: 10, locked: true), nowMs: start + 100), "too early to trust")
        XCTAssertEqual(tracker.received(ack(seq: 12, locked: true), nowMs: start + 5_000), .confirmed)
    }

    func testLegacyAgentStillUnlocked() {
        var tracker = tracker()
        XCTAssertEqual(tracker.received(ack(seq: 12), nowMs: start + 5_000), .failed)
    }

    func testLegacyAgentAfterTheWindowSaysNothing() {
        var tracker = tracker()
        _ = tracker.tick(nowMs: start + 15_000, intervalMs: interval)
        XCTAssertNil(tracker.received(ack(seq: 20), nowMs: start + 25_000))
        XCTAssertEqual(tracker.outcome, .unconfirmed)
    }

    func testNewRequestReplacesTheOldOne() {
        var tracker = tracker()
        _ = tracker.received(ack(seq: 12, lock: .failed, requestSeq: 10), nowMs: start + 4_000)
        tracker.sent(session: session, firstSeq: 20, nowMs: start + 60_000, isLockNow: true)
        XCTAssertEqual(tracker.outcome, .pending)
        XCTAssertNil(tracker.received(ack(seq: 20, lock: .failed, requestSeq: 10), nowMs: start + 60_100))
        XCTAssertEqual(
            tracker.received(ack(seq: 21, locked: true, lock: .locked, requestSeq: 20), nowMs: start + 64_000),
            .confirmed
        )
    }
}
