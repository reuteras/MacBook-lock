import XCTest
@testable import PeerLink

final class ReplayGuardTests: XCTestCase {
    private let now: Int64 = 1_765_894_125_000
    private let sessionA = "aaaaaaaaaaaaaaaa"
    private let sessionB = "bbbbbbbbbbbbbbbb"

    /// Offers one message; returns the rejection, or nil when accepted.
    private func offer(
        _ guardState: inout ReplayGuard, // codespell:ignore inout
        _ session: String,
        seq: UInt64,
        at timestamp: Int64,
        now clock: Int64? = nil
    ) -> PeerRejection? {
        do {
            try guardState.accept(session: session, seq: seq, timestamp: timestamp, nowMs: clock ?? now)
            return nil
        } catch {
            return error
        }
    }

    func testFirstMessageEstablishesSessionAtAnySeq() {
        var guardState = ReplayGuard()
        XCTAssertNil(offer(&guardState, sessionA, seq: 1842, at: now))
        XCTAssertEqual(guardState.currentSession, sessionA)
        XCTAssertEqual(guardState.lastSeq, 1842)
    }

    func testSeqMustIncrease() {
        var guardState = ReplayGuard()
        XCTAssertNil(offer(&guardState, sessionA, seq: 5, at: now))
        XCTAssertEqual(offer(&guardState, sessionA, seq: 5, at: now), .replay)
        XCTAssertEqual(offer(&guardState, sessionA, seq: 4, at: now), .replay)
        XCTAssertNil(offer(&guardState, sessionA, seq: 9, at: now))
    }

    func testSkewWindowIsInclusive() {
        var guardState = ReplayGuard(skewWindowMs: 30_000)
        XCTAssertNil(offer(&guardState, sessionA, seq: 1, at: now - 30_000))
        XCTAssertNil(offer(&guardState, sessionA, seq: 2, at: now + 30_000))
        XCTAssertEqual(offer(&guardState, sessionA, seq: 3, at: now + 30_001), .clockSkew)
    }

    func testRejectedMessageDoesNotChangeState() {
        var guardState = ReplayGuard()
        XCTAssertNil(offer(&guardState, sessionA, seq: 1, at: now))
        XCTAssertEqual(offer(&guardState, sessionA, seq: 99, at: now - 99_000), .clockSkew)
        XCTAssertEqual(guardState.lastSeq, 1)
    }

    func testOlderSessionCannotRollBack() {
        var guardState = ReplayGuard()
        XCTAssertNil(offer(&guardState, sessionA, seq: 1, at: now - 2_000))
        XCTAssertNil(offer(&guardState, sessionB, seq: 1, at: now - 1_000))
        XCTAssertEqual(offer(&guardState, sessionA, seq: 50, at: now - 1_500), .replay)
        XCTAssertEqual(guardState.currentSession, sessionB)
    }

    func testHostileTimestampsDoNotTrap() {
        var guardState = ReplayGuard()
        XCTAssertEqual(offer(&guardState, sessionA, seq: 1, at: .max), .clockSkew)
        XCTAssertEqual(offer(&guardState, sessionA, seq: 1, at: .min), .clockSkew)
        XCTAssertEqual(offer(&guardState, sessionA, seq: 1, at: .max, now: -1), .clockSkew)
    }

    func testTimeoutFloor() {
        XCTAssertEqual(PeerTiming.minimumTimeoutMs(intervalMs: 2_000), 10_000)
        XCTAssertEqual(PeerTiming.minimumTimeoutMs(intervalMs: 5_000), 15_000)
        XCTAssertEqual(PeerTiming.effectiveTimeoutMs(configured: 5_000, intervalMs: 30_000), 90_000)
        XCTAssertEqual(PeerTiming.effectiveTimeoutMs(configured: 9_000_000, intervalMs: 5_000), 600_000)
    }
}
