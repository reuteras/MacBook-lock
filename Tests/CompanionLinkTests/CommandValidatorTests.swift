import Foundation
import XCTest
@testable import CompanionLink

final class CommandValidatorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_000_000)
    private let macID = "MAC-1"

    private func command(for target: String? = nil, schema: Int = 1) -> LockCommandRecord {
        LockCommandRecord(schema: schema, macID: target ?? macID, issuedAt: now, source: .iphone, fromName: "iPhone")
    }

    private func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    func testFreshCommandLocks() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "a", createdAt: at(-2), now: now), .lock)
        XCTAssertTrue(validator.hasHandled("a"))
    }

    func testOtherMacsCommandIsLeftAlone() {
        var validator = CommandValidator(macID: macID)
        let verdict = validator.evaluate(command(for: "MAC-2"), id: "a", createdAt: now, now: now)
        XCTAssertEqual(verdict, .notMine)
        XCTAssertFalse(verdict.deletesRecord)
        XCTAssertFalse(validator.hasHandled("a"))
    }

    func testOtherMacsNewerSchemaIsNotRejected() {
        var validator = CommandValidator(macID: macID)
        let verdict = validator.evaluate(command(for: "MAC-2", schema: 2), id: "a", createdAt: now, now: now)
        XCTAssertEqual(verdict, .notMine)
    }

    func testUnknownSchemaIsRejected() {
        var validator = CommandValidator(macID: macID)
        let verdict = validator.evaluate(command(schema: 2), id: "a", createdAt: now, now: now)
        XCTAssertEqual(verdict, .refuse(.rejected))
        XCTAssertTrue(verdict.deletesRecord)
    }

    func testExpiryEdges() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "old", createdAt: at(-60.001), now: now), .refuse(.expired))
        XCTAssertEqual(validator.evaluate(command(), id: "edge", createdAt: at(-60), now: now), .lock)
    }

    func testFutureSkewEdges() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "far", createdAt: at(30.001), now: now), .refuse(.expired))
        XCTAssertEqual(validator.evaluate(command(), id: "edge", createdAt: at(30), now: now), .lock)
    }

    func testDuplicateIsDeletedWithoutLockingOrReporting() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "a", createdAt: now, now: now), .lock)
        let again = validator.evaluate(command(), id: "a", createdAt: now, now: at(20))
        XCTAssertEqual(again, .duplicate)
        XCTAssertTrue(again.deletesRecord)
    }

    func testRedeliveredCommandIsNotReportedAsExpired() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "a", createdAt: now, now: now), .lock)
        // The same record shows up again in a later fetch, long after it expired.
        XCTAssertEqual(validator.evaluate(command(), id: "a", createdAt: now, now: at(3_600)), .duplicate)
    }

    func testRateLimit() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "a", createdAt: now, now: now), .lock)
        XCTAssertEqual(validator.evaluate(command(), id: "b", createdAt: at(5), now: at(9.9)), .refuse(.rateLimited))
        XCTAssertEqual(validator.evaluate(command(), id: "c", createdAt: at(10), now: at(10)), .lock)
    }

    func testRefusalsDoNotStartTheRateLimit() {
        var validator = CommandValidator(macID: macID)
        XCTAssertEqual(validator.evaluate(command(), id: "old", createdAt: at(-120), now: now), .refuse(.expired))
        XCTAssertEqual(validator.evaluate(command(), id: "new", createdAt: now, now: now), .lock)
    }

    func testRemembersOnlyTheLastHundredIDs() {
        var validator = CommandValidator(macID: macID)
        for index in 0...CommandValidator.rememberedIDs {
            _ = validator.evaluate(command(), id: "id\(index)", createdAt: at(-120), now: now)
        }
        XCTAssertFalse(validator.hasHandled("id0"))
        XCTAssertTrue(validator.hasHandled("id1"))
        XCTAssertTrue(validator.hasHandled("id\(CommandValidator.rememberedIDs)"))
    }
}
