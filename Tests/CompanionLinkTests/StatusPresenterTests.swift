import Foundation
import XCTest
@testable import CompanionLink

final class StatusPresenterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_000_000)

    /// Formats as minutes relative to `now`, so tests need no time zone.
    private var presenter: StatusPresenter {
        let base = now
        return StatusPresenter { "T\(Int($0.timeIntervalSince(base) / 60))" }
    }

    private func status(
        locked: Bool = false,
        guarding: Guarding = .active,
        power: MacPower = .awake,
        proximity: Proximity = .near,
        rssi: Int? = -58
    ) -> CompanionStatus {
        CompanionStatus(
            macName: "Mac",
            appVersion: "1.0",
            updatedAt: now,
            power: power,
            screenLocked: locked,
            guarding: guarding,
            proximity: proximity,
            rssi: rssi,
            deviceName: "Watch"
        )
    }

    private func show(_ status: CompanionStatus?, age: TimeInterval = 60) -> StatusPresentation {
        presenter.present(status, modifiedAt: now.addingTimeInterval(-age), now: now)
    }

    func testNoRecordIsNotSetUp() {
        let shown = show(nil)
        XCTAssertEqual(shown.icon, .notSetUp)
        XCTAssertEqual(shown.headline, "Not set up")
    }

    func testNewerSchemaAsksForUpdate() {
        var newer = status()
        newer.schema = 2
        XCTAssertEqual(show(newer).icon, .updateNeeded)
        let unreadable = presenter.present(nil, unsupportedSchema: 3, modifiedAt: now, now: now)
        XCTAssertEqual(unreadable.headline, "Update the app")
    }

    func testLockedShowsLastLock() {
        var locked = status(locked: true)
        locked.lastLockAt = now.addingTimeInterval(-600)
        locked.lastLockReason = .deviceFar
        let shown = show(locked)
        XCTAssertEqual(shown.icon, .locked)
        XCTAssertEqual(shown.headline, "Locked")
        XCTAssertEqual(shown.detail, "Locked T-10 · device moved away")
    }

    func testLockedWithoutLastLock() {
        XCTAssertEqual(show(status(locked: true)).detail, "Screen is locked")
    }

    func testUnlockedGuarding() {
        let shown = show(status())
        XCTAssertEqual(shown.headline, "Unlocked")
        XCTAssertEqual(shown.detail, "Guarding · Watch near (\u{2212}58 dBm)")
        XCTAssertFalse(shown.isStale)
    }

    func testLostDeviceHasNoRSSI() {
        XCTAssertEqual(show(status(proximity: .lost, rssi: -90)).detail, "Guarding · Watch not in range")
    }

    func testPaused() {
        var paused = status(guarding: .paused)
        paused.pausedUntil = now.addingTimeInterval(1_800)
        let shown = show(paused)
        XCTAssertEqual(shown.headline, "Unlocked · paused")
        XCTAssertEqual(shown.detail, "Paused until T30")
    }

    func testOverrideAndOff() {
        XCTAssertEqual(show(status(guarding: .override)).detail, "Automatic locking is off (override)")
        XCTAssertEqual(show(status(guarding: .off)).headline, "Unlocked · off")
        XCTAssertEqual(show(status(guarding: .off)).detail, "Automatic locking is off")
    }

    func testAsleepWinsOverLocked() {
        let shown = show(status(locked: true, power: .sleeping), age: 120)
        XCTAssertEqual(shown.icon, .asleep)
        XCTAssertEqual(shown.detail, "Since T-2")
    }

    func testStaleShowsLastSeenAndLastKnownState() {
        let shown = show(status(locked: true), age: 40 * 60)
        XCTAssertEqual(shown.icon, .stale)
        XCTAssertTrue(shown.isStale)
        XCTAssertEqual(shown.headline, "Last seen T-40")
        XCTAssertEqual(shown.detail, "Locked · may be offline")
    }

    func testOutcomeWaitsForTheRightCommand() {
        var answered = status(locked: true)
        XCTAssertNil(StatusPresenter.outcome(of: "a", in: answered))
        answered.lastCommandID = "b"
        answered.lastCommandResult = .locked
        XCTAssertNil(StatusPresenter.outcome(of: "a", in: answered))
        XCTAssertEqual(StatusPresenter.outcome(of: "b", in: answered), "Locked")
        answered.lastCommandResult = .notLocked
        XCTAssertEqual(StatusPresenter.outcome(of: "b", in: answered), "Mac did not lock")
        XCTAssertNil(StatusPresenter.outcome(of: "b", in: nil))
    }
}
