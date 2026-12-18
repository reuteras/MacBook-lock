import Foundation
import XCTest
@testable import CompanionLink

final class StatusFreshnessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_000_000)

    private func fresh(age: TimeInterval, heartbeat: Int = 900) -> Bool {
        StatusFreshness.isFresh(modifiedAt: now.addingTimeInterval(-age), heartbeatSeconds: heartbeat, now: now)
    }

    func testDefaultLimitIs32Minutes() {
        XCTAssertEqual(StatusFreshness.limit(heartbeatSeconds: 900), 32 * 60)
    }

    func testFreshUntilTheLimit() {
        let limit: TimeInterval = 32 * 60
        XCTAssertTrue(fresh(age: limit - 1))
        XCTAssertFalse(fresh(age: limit))
    }

    func testHeartbeatIsClamped() {
        XCTAssertEqual(StatusFreshness.limit(heartbeatSeconds: 1_000_000), 2 * 3_600 + 120)
        XCTAssertEqual(StatusFreshness.limit(heartbeatSeconds: 0), 2 * 60 + 120)
        XCTAssertEqual(StatusFreshness.limit(heartbeatSeconds: -5), 2 * 60 + 120)
    }

    func testFutureModificationDateCountsAsFresh() {
        XCTAssertTrue(fresh(age: -300))
    }
}
