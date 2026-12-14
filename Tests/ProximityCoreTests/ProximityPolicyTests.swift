import Foundation
import XCTest
@testable import ProximityCore

final class ProximityPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func makePolicy(
        lockRSSI: Int = -80,
        hysteresis: Int = 6,
        lockDelay: TimeInterval = 10,
        lostTimeout: TimeInterval = 30,
        window: Int = 1
    ) -> ProximityPolicy {
        ProximityPolicy(configuration: ProximityConfiguration(
            lockRSSI: lockRSSI,
            hysteresis: hysteresis,
            lockDelay: lockDelay,
            signalLostTimeout: lostTimeout,
            smoothingWindow: window
        ))
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    func testStartsSearchingAndNeverLocksWithoutSignal() {
        var policy = makePolicy()
        XCTAssertEqual(policy.status, .searching)
        for second in stride(from: 0.0, through: 120, by: 1) {
            XCTAssertEqual(policy.tick(at: at(second)), .none)
        }
        XCTAssertFalse(policy.isArmed)
    }

    func testNearArms() {
        var policy = makePolicy()
        XCTAssertEqual(policy.record(rssi: -50, at: at(0)), .none)
        XCTAssertTrue(policy.isArmed)
        XCTAssertEqual(policy.status, .near(rssi: -50))
    }

    func testDoesNotLockWhenFarFromTheStart() {
        var policy = makePolicy()
        for second in 0..<60 {
            XCTAssertEqual(policy.record(rssi: -95, at: at(Double(second))), .none)
        }
        XCTAssertEqual(policy.status, .far(rssi: -95))
    }

    func testLocksAfterBeingFarForLockDelay() {
        var policy = makePolicy(lockDelay: 10)
        _ = policy.record(rssi: -50, at: at(0))
        XCTAssertEqual(policy.record(rssi: -90, at: at(1)), .none)
        XCTAssertEqual(policy.record(rssi: -90, at: at(5)), .none)
        XCTAssertEqual(policy.record(rssi: -90, at: at(10.9)), .none)
        XCTAssertEqual(policy.record(rssi: -90, at: at(11)), .lock(.deviceFar(rssi: -90)))
        XCTAssertFalse(policy.isArmed)
        // Disarmed: staying far does not lock again.
        XCTAssertEqual(policy.record(rssi: -90, at: at(30)), .none)
    }

    func testComingBackResetsCountdown() {
        var policy = makePolicy(lockDelay: 10)
        _ = policy.record(rssi: -50, at: at(0))
        _ = policy.record(rssi: -90, at: at(1))
        _ = policy.record(rssi: -50, at: at(8))
        XCTAssertEqual(policy.record(rssi: -90, at: at(9)), .none)
        XCTAssertEqual(policy.record(rssi: -90, at: at(15)), .none)
        XCTAssertEqual(policy.record(rssi: -90, at: at(19)), .lock(.deviceFar(rssi: -90)))
    }

    func testHysteresisBandDoesNotRearm() {
        var policy = makePolicy(lockRSSI: -80, hysteresis: 6, lockDelay: 0)
        _ = policy.record(rssi: -50, at: at(0))
        XCTAssertEqual(policy.record(rssi: -85, at: at(1)), .lock(.deviceFar(rssi: -85)))
        // -77 is above the lock threshold but below -74, the "near again" level.
        _ = policy.record(rssi: -77, at: at(2))
        XCTAssertFalse(policy.isArmed)
        XCTAssertEqual(policy.status, .far(rssi: -77))
        XCTAssertEqual(policy.record(rssi: -85, at: at(3)), .none)
        // Coming properly close re-arms.
        _ = policy.record(rssi: -70, at: at(4))
        XCTAssertTrue(policy.isArmed)
        XCTAssertEqual(policy.record(rssi: -85, at: at(5)), .lock(.deviceFar(rssi: -85)))
    }

    func testHysteresisBandStopsCountdown() {
        var policy = makePolicy(lockRSSI: -80, hysteresis: 6, lockDelay: 5)
        _ = policy.record(rssi: -50, at: at(0))
        _ = policy.record(rssi: -85, at: at(1))
        _ = policy.record(rssi: -77, at: at(4))
        XCTAssertEqual(policy.record(rssi: -85, at: at(7)), .none)
        XCTAssertEqual(policy.record(rssi: -85, at: at(12)), .lock(.deviceFar(rssi: -85)))
    }

    func testLocksWhenSignalLost() {
        var policy = makePolicy(lostTimeout: 30)
        _ = policy.record(rssi: -50, at: at(0))
        XCTAssertEqual(policy.tick(at: at(29)), .none)
        XCTAssertEqual(policy.status, .near(rssi: -50))
        XCTAssertEqual(policy.tick(at: at(30)), .lock(.signalLost(seconds: 30)))
        XCTAssertEqual(policy.status, .lost)
        XCTAssertEqual(policy.tick(at: at(60)), .none)
    }

    func testLostTimeoutZeroDisablesLostLock() {
        var policy = makePolicy(lostTimeout: 0)
        _ = policy.record(rssi: -50, at: at(0))
        for second in 1...300 {
            XCTAssertEqual(policy.tick(at: at(Double(second))), .none)
        }
        XCTAssertEqual(policy.status, .lost)
    }

    func testSignalReturnAfterLostRearmsOnlyWhenNear() {
        var policy = makePolicy(lockDelay: 0, lostTimeout: 30)
        _ = policy.record(rssi: -50, at: at(0))
        XCTAssertEqual(policy.tick(at: at(31)), .lock(.signalLost(seconds: 31)))
        XCTAssertEqual(policy.record(rssi: -90, at: at(32)), .none)
        XCTAssertFalse(policy.isArmed)
        _ = policy.record(rssi: -60, at: at(33))
        XCTAssertTrue(policy.isArmed)
    }

    func testSmoothingIgnoresSingleSpike() {
        var policy = makePolicy(lockDelay: 0, window: 5)
        for second in 0..<5 { _ = policy.record(rssi: -60, at: at(Double(second))) }
        // One terrible reading averages to -66: still near.
        XCTAssertEqual(policy.record(rssi: -90, at: at(5)), .none)
        XCTAssertEqual(policy.smoothedRSSI, -66)
        XCTAssertTrue(policy.isArmed)
    }

    func testInvalidReadingsIgnored() {
        var policy = makePolicy()
        XCTAssertEqual(policy.record(rssi: 127, at: at(0)), .none)
        XCTAssertEqual(policy.status, .searching)
        XCTAssertNil(policy.smoothedRSSI)
    }

    func testRestartTimingGivesGraceAfterWake() {
        var policy = makePolicy(lostTimeout: 30)
        _ = policy.record(rssi: -50, at: at(0))
        // Mac slept for an hour.
        policy.restartTiming(at: at(3600))
        XCTAssertEqual(policy.tick(at: at(3601)), .none)
        XCTAssertEqual(policy.tick(at: at(3630)), .lock(.signalLost(seconds: 30)))
    }

    func testResetDisarms() {
        var policy = makePolicy()
        _ = policy.record(rssi: -50, at: at(0))
        policy.reset()
        XCTAssertFalse(policy.isArmed)
        XCTAssertEqual(policy.status, .searching)
        XCTAssertEqual(policy.tick(at: at(100)), .none)
    }

    func testShrinkingWindowDropsOldSamples() {
        var policy = makePolicy(window: 5)
        for (index, rssi) in [-40, -50, -60, -70, -80].enumerated() {
            _ = policy.record(rssi: rssi, at: at(Double(index)))
        }
        policy.configuration.smoothingWindow = 2
        XCTAssertEqual(policy.smoothedRSSI, -75)
    }
}
