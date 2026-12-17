import Foundation
import XCTest
@testable import PeerLink

/// The ACK's optional `paused_until` (spec §8.3, §10.1).
final class AckPayloadTests: XCTestCase {
    private func decode(_ pcObject: String) -> AckPayload? {
        let json = #"{"v":1,"ack_session":"0a1b2c3d4e5f6071","ack_seq":2,"ts":1000,"pc":"# + pcObject + "}"
        return PeerJSON.decode(AckPayload.self, from: Data(json.utf8))
    }

    func testPausedUntilIsOptional() throws {
        let plain = try XCTUnwrap(decode(#"{"locked":true,"agent_version":"1.0.0"}"#))
        XCTAssertTrue(plain.isValid)
        XCTAssertNil(plain.pcStatus.pausedUntil)
        XCTAssertFalse(plain.pcStatus.isPaused(nowMs: 0))

        let paused = try XCTUnwrap(decode(#"{"locked":false,"paused_until":5000,"agent_version":"1.0.0"}"#))
        XCTAssertTrue(paused.isValid)
        XCTAssertTrue(paused.pcStatus.isPaused(nowMs: 4_999))
        XCTAssertFalse(paused.pcStatus.isPaused(nowMs: 5_000), "a pause in the past means not paused")
    }

    func testNonPositivePausedUntilIsInvalid() throws {
        XCTAssertFalse(try XCTUnwrap(decode(#"{"locked":false,"paused_until":0,"agent_version":"1"}"#)).isValid)
        XCTAssertFalse(try XCTUnwrap(decode(#"{"locked":false,"paused_until":-1,"agent_version":"1"}"#)).isValid)
        XCTAssertNil(decode(#"{"locked":false,"paused_until":"soon","agent_version":"1"}"#))
    }

    func testEncodingLeavesOutAMissingPause() throws {
        let ack = AckPayload(
            ackSession: "0a1b2c3d4e5f6071", ackSeq: 1, timestamp: 1, pcStatus: PCStatus(locked: true, agentVersion: "1")
        )
        let json = try XCTUnwrap(String(bytes: try PeerJSON.encode(ack), encoding: .utf8))
        XCTAssertFalse(json.contains("paused_until"))
        XCTAssertFalse(json.contains("null"))
    }
}
