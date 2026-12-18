import Foundation
import XCTest
@testable import CompanionLink

final class CompanionRecordsTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_766_000_000)

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    private func fullStatus() -> CompanionStatus {
        CompanionStatus(
            macName: "MacBook Air",
            appVersion: "1.4.0",
            updatedAt: date,
            power: .awake,
            screenLocked: false,
            guarding: .paused,
            pausedUntil: date.addingTimeInterval(900),
            proximity: .near,
            rssi: -55,
            deviceName: "Apple Watch",
            lastLockAt: date.addingTimeInterval(-60),
            lastLockReason: .signalLost,
            lastLockVerified: true,
            lastCommandID: "C0FFEE",
            lastCommandResult: .rateLimited,
            peer: .pcDidNotLock
        )
    }

    func testStatusUsesSpecFieldNames() throws {
        let json = try JSONSerialization.jsonObject(with: encoder().encode(fullStatus())) as? [String: Any]
        let keys = Set(try XCTUnwrap(json).keys)
        XCTAssertEqual(keys, [
            "schema", "mac_name", "app_version", "updated_at", "heartbeat_s", "power", "screen_locked",
            "guarding", "paused_until", "proximity", "rssi", "device_name", "last_lock_at",
            "last_lock_reason", "last_lock_verified", "last_command_id", "last_command_result", "peer"
        ])
        XCTAssertEqual(json?["last_command_result"] as? String, "rate_limited")
        XCTAssertEqual(json?["peer"] as? String, "pc_did_not_lock")
        XCTAssertEqual(json?["last_lock_reason"] as? String, "signal_lost")
        XCTAssertEqual(json?["heartbeat_s"] as? Int, 900)
    }

    func testStatusRoundTrips() throws {
        let status = fullStatus()
        XCTAssertEqual(try decoder().decode(CompanionStatus.self, from: encoder().encode(status)), status)
    }

    func testMinimalStatusDecodesWithOptionalsMissing() throws {
        let json = """
        {"schema":1,"mac_name":"Mac","app_version":"1.0","updated_at":1766000000,"heartbeat_s":900,
            "power":"awake","screen_locked":true,"guarding":"on","proximity":"far"}
        """
        let status = try decoder().decode(CompanionStatus.self, from: Data(json.utf8))
        XCTAssertTrue(status.screenLocked)
        XCTAssertNil(status.rssi)
        XCTAssertNil(status.lastCommandResult)
    }

    func testUnknownEnumValuesDecodeAsUnknown() throws {
        let json = """
        {"schema":1,"mac_name":"Mac","app_version":"9.0","updated_at":1766000000,"heartbeat_s":900,
            "power":"hibernating","screen_locked":false,"guarding":"holiday","proximity":"teleported",
            "last_lock_reason":"cosmic_ray","last_command_result":"queued","peer":"three_pcs","extra":42}
        """
        let status = try decoder().decode(CompanionStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.power, .unknown)
        XCTAssertEqual(status.guarding, .unknown)
        XCTAssertEqual(status.proximity, .unknown)
        XCTAssertEqual(status.lastLockReason, .unknown)
        XCTAssertEqual(status.lastCommandResult, .unknown)
        XCTAssertEqual(status.peer, .unknown)
    }

    func testWrongTypeFailsToDecode() {
        let json = """
        {"schema":1,"mac_name":"Mac","app_version":"1.0","updated_at":1766000000,"heartbeat_s":900,
            "power":"awake","screen_locked":"yes","guarding":"on","proximity":"far"}
        """
        XCTAssertThrowsError(try decoder().decode(CompanionStatus.self, from: Data(json.utf8)))
    }

    func testCommandUsesSpecFieldNamesAndHasNoActionField() throws {
        let command = LockCommandRecord(macID: "MAC-1", issuedAt: date, source: .watch, fromName: "Apple Watch")
        let json = try JSONSerialization.jsonObject(with: encoder().encode(command)) as? [String: Any]
        XCTAssertEqual(Set(try XCTUnwrap(json).keys), ["schema", "mac_id", "issued_at", "source", "from_name"])
        XCTAssertEqual(try decoder().decode(LockCommandRecord.self, from: encoder().encode(command)), command)
    }

    func testSchemaSupport() {
        XCTAssertTrue(CompanionSchema.isSupported(1))
        XCTAssertFalse(CompanionSchema.isSupported(0))
        XCTAssertFalse(CompanionSchema.isSupported(2))
    }

    func testRSSIRoundsToFiveDBm() {
        XCTAssertEqual(CompanionStatus.roundedRSSI(-55), -55)
        XCTAssertEqual(CompanionStatus.roundedRSSI(-57), -55)
        XCTAssertEqual(CompanionStatus.roundedRSSI(-58), -60)
        XCTAssertEqual(CompanionStatus.roundedRSSI(-62), -60)
        XCTAssertEqual(CompanionStatus.roundedRSSI(-63), -65)
        XCTAssertEqual(CompanionStatus.roundedRSSI(0), 0)
        XCTAssertEqual(CompanionStatus.roundedRSSI(3), 5)
    }
}
