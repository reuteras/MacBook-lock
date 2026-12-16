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
        return policy.receive(mac.nextPayload(reason: sendReason, nowMs: now), nowMs: now)
    }

    func testDefaultsLockOnAwayOnly() {
        XCTAssertEqual(LockPolicyOptions(), LockPolicyOptions(
            lockOnAway: true, lockOnMacLocked: false, lockOnSleeping: false, timeoutMs: nil, respectDisabled: true
        ))
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .screen(locked: true)))
        XCTAssertNil(send(&policy, .willSleep))
        XCTAssertNil(send(&policy, .didWake))
        XCTAssertEqual(send(&policy, .detector(away: true)), .away)
    }

    /// Scenarios 6 and 7: one lock per episode; a new episode locks again.
    func testEpisodeLocksOnce() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertEqual(send(&policy, .detector(away: true)), .away)
        XCTAssertNil(send(&policy))  // burst copy / heartbeat while still away
        XCTAssertNil(send(&policy))  // user unlocked the PC; Mac still away
        XCTAssertNil(send(&policy, .detector(away: false)))
        XCTAssertEqual(send(&policy, .detector(away: true)), .away)
    }

    /// Scenario 13: the first message after an agent restart is a baseline.
    func testRestartMidEpisodeDoesNotLock() {
        _ = mac.handle(.detector(away: true))
        _ = mac.handle(.screen(locked: true))
        var policy = LockPolicy(options: LockPolicyOptions(lockOnMacLocked: true))
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .detector(away: false)))
        XCTAssertEqual(send(&policy, .detector(away: true)), .away)
    }

    /// Scenario 8: emergency override.
    func testDisabledSuppressesAwayButNotMacLocked() {
        var policy = LockPolicy(options: LockPolicyOptions(lockOnMacLocked: true))
        XCTAssertNil(send(&policy, .disabled(true)))
        XCTAssertNil(send(&policy, .detector(away: true)))
        XCTAssertEqual(send(&policy, .screen(locked: true)), .macLocked)
        // Override removed while the user is still away: that episode now counts.
        XCTAssertEqual(send(&policy, .disabled(false)), .away)
    }

    func testDisabledIgnoredWhenNotRespected() {
        var policy = LockPolicy(options: LockPolicyOptions(respectDisabled: false))
        XCTAssertNil(send(&policy, .disabled(true)))
        XCTAssertEqual(send(&policy, .detector(away: true)), .away)
    }

    /// Scenarios 3 and 5: rising edges only.
    func testMacLockedAndSleepingAreEdges() {
        var policy = LockPolicy(options: LockPolicyOptions(lockOnMacLocked: true, lockOnSleeping: true))
        XCTAssertNil(send(&policy))
        XCTAssertEqual(send(&policy, .screen(locked: true)), .macLocked)
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .screen(locked: false)))
        XCTAssertEqual(send(&policy, .screen(locked: true)), .macLocked)
        XCTAssertEqual(send(&policy, .willSleep), .sleeping)
        XCTAssertNil(send(&policy, .willSleep))
    }

    func testLockNowAlwaysLocksAndConsumesEpisode() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertEqual(send(&policy, reason: .lockNow), .lockNow)
        XCTAssertEqual(send(&policy, reason: .lockNow), .lockNow)
        XCTAssertEqual(send(&policy, .detector(away: true), reason: .lockNow), .lockNow)
        XCTAssertNil(send(&policy))
    }

    func testTestMessagesNeverLockAndKeepEdges() {
        var policy = LockPolicy(options: LockPolicyOptions(lockOnMacLocked: true))
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, .screen(locked: true), reason: .test))
        XCTAssertEqual(send(&policy), .macLocked)
    }

    /// Scenarios 4 and 9: fail-closed timeout, once per silence.
    func testTimeoutFiresOncePerSilence() {
        var policy = LockPolicy(options: LockPolicyOptions(timeoutMs: 30_000))
        XCTAssertNil(policy.tick(nowMs: now + 999_999), "not armed before the first message")
        XCTAssertNil(send(&policy))
        let last = now
        XCTAssertNil(policy.tick(nowMs: last + 30_000))
        XCTAssertEqual(policy.tick(nowMs: last + 30_001), .timeout)
        XCTAssertNil(policy.tick(nowMs: last + 90_000))
        now = last + 100_000
        XCTAssertNil(send(&policy))
        XCTAssertEqual(policy.tick(nowMs: now + 30_001), .timeout)
    }

    func testTimeoutRespectsSenderIntervalFloor() {
        mac = PeerStateMachine(session: "aaaaaaaaaaaaaaaa", intervalMs: 20_000)
        var policy = LockPolicy(options: LockPolicyOptions(timeoutMs: 10_000))
        XCTAssertNil(send(&policy))
        XCTAssertNil(policy.tick(nowMs: now + 60_000))
        XCTAssertEqual(policy.tick(nowMs: now + 60_001), .timeout)
    }

    func testGoodbyeDisarmsTimeout() {
        var policy = LockPolicy(options: LockPolicyOptions(timeoutMs: 30_000))
        XCTAssertNil(send(&policy))
        XCTAssertNil(send(&policy, reason: .goodbye))
        XCTAssertNil(policy.tick(nowMs: now + 999_999))
    }

    func testTimeoutOffByDefault() {
        var policy = LockPolicy()
        XCTAssertNil(send(&policy))
        XCTAssertNil(policy.tick(nowMs: now + 999_999))
    }
}
