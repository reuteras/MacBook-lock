import XCTest
@testable import PeerLink

/// Spec §10 and the policy rows of the manual test matrix (§15).
final class LockPolicyTests: XCTestCase {
    private var mac = PeerStateMachine(session: "aaaaaaaaaaaaaaaa")
    private var now: Int64 = 1_000_000

    /// Applies an event on the Mac and delivers the resulting (or a heartbeat) payload.
    private func send(
        _ policy: inout LockPolicy, // codespell:ignore inout
        _ event: PeerStateMachine.Event? = nil,
        reason: PeerReason? = nil
    ) -> LockReason? {
        var sendReason = reason ?? .heartbeat
        if let event, let changed = mac.handle(event), reason == nil {
            sendReason = changed
        }
        now += 1_000
        return policy.receive(mac.nextPayload(reason: sendReason, nowMs: now))
    }

    /// Scenarios 1, 3, 4: only `away` locks; sleep, wake and goodbye never do.
    func testLocksOnAwayOnly() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .willSleep))
        XCTAssertNil(send(&policy, .didWake))
        XCTAssertNil(send(&policy, .disabled(true)))
        XCTAssertNil(send(&policy, .disabled(false)))
        XCTAssertNil(send(&policy, reason: .goodbye))
        XCTAssertEqual(send(&policy, .away(true)), .away)
    }

    /// Scenarios 5 and 6: one lock per episode; a new episode locks again.
    func testEpisodeLocksOnce() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertEqual(send(&policy, .away(true)), .away)
        XCTAssertNil(send(&policy))  // burst copy / heartbeat while still away
        XCTAssertNil(send(&policy))  // user unlocked the PC; Mac still away
        XCTAssertNil(send(&policy, .away(false)))
        XCTAssertEqual(send(&policy, .away(true)), .away)
    }

    /// Scenario 9: the first message after an agent restart is a baseline.
    func testRestartMidEpisodeDoesNotLock() {
        _ = mac.handle(.away(true))
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .away(false)))
        XCTAssertEqual(send(&policy, .away(true)), .away)
    }

    /// A restarted Mac app starts again at episode 1 in a new session: that is a new episode.
    func testNewSessionIsNewEpisode() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertEqual(send(&policy, .away(true)), .away)
        mac = PeerStateMachine(session: "bbbbbbbbbbbbbbbb")
        XCTAssertEqual(send(&policy, .away(true)), .away)
    }

    /// `away` together with `disabled` never comes from a correct Mac; it does not lock.
    func testDisabledSuppressesAway() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy, .disabled(true)))
        XCTAssertNil(send(&policy, .away(true)))
        XCTAssertEqual(send(&policy, .disabled(false)), .away)
    }

    /// Scenario 8.
    func testLockNowAlwaysLocksAndConsumesEpisode() {
        var policy = LockPolicy()
        XCTAssertEqual(send(&policy, reason: .lockNow), .lockNow, "even as the first message")
        XCTAssertEqual(send(&policy, reason: .lockNow), .lockNow)
        XCTAssertEqual(send(&policy, .away(true), reason: .lockNow), .lockNow)
        XCTAssertNil(send(&policy))
    }

    func testTestAndPairConfirmNeverLock() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .away(true), reason: .test))
        XCTAssertEqual(send(&policy), .away, "the test message did not consume the episode")
        now += 1_000
        XCTAssertNil(policy.receive(mac.nextPayload(reason: .pairConfirm, nowMs: now, peerName: "Mac")))
    }
}
