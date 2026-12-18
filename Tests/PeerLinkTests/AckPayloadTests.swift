import Foundation
import XCTest
@testable import PeerLink

/// The ACK's optional fields (spec §8.3, §10.1, §10.4) and the size rule (spec §13.3).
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

    // MARK: - Lock result

    func testLockResultAndRequest() throws {
        let ack = try XCTUnwrap(decode(
            #"{"locked":true,"lock":"locked","lock_req":{"session":"0a1b2c3d4e5f6071","seq":7},"agent_version":"1"}"#
        ))
        XCTAssertTrue(ack.isValid)
        XCTAssertEqual(ack.pcStatus.lockResult, .locked)
        XCTAssertEqual(ack.pcStatus.lockRequest, PeerLockRequest(session: "0a1b2c3d4e5f6071", seq: 7))
    }

    func testUnknownLockValueIsIgnoredNotRejected() throws {
        let ack = try XCTUnwrap(decode(
            #"{"locked":false,"lock":"later","lock_req":{"session":"0a1b2c3d4e5f6071","seq":7},"agent_version":"1"}"#
        ))
        XCTAssertTrue(ack.isValid)
        XCTAssertNil(ack.pcStatus.lockResult)
    }

    func testLockAndRequestComeTogether() throws {
        XCTAssertFalse(try XCTUnwrap(decode(#"{"locked":false,"lock":"failed","agent_version":"1"}"#)).isValid)
        XCTAssertFalse(try XCTUnwrap(decode(
            #"{"locked":false,"lock_req":{"session":"0a1b2c3d4e5f6071","seq":7},"agent_version":"1"}"#
        )).isValid)
        XCTAssertFalse(try XCTUnwrap(decode(
            #"{"locked":false,"lock":"failed","lock_req":{"session":"0A1B","seq":0},"agent_version":"1"}"#
        )).isValid)
    }

    // MARK: - Size rule

    func testLargestAckFitsInTheSmallestState() throws {
        let largest = try PeerJSON.encode(AckPayload.largest)
        XCTAssertTrue(AckPayload.largest.isValid)
        XCTAssertLessThanOrEqual(largest.count, StatePayload.minPlaintextSize)
    }

    func testStatesArePaddedToTheMinimum() throws {
        for interval in [2_000, 30_000] {
            for seq: UInt64 in [1, 99, 100_000, .max] {
                let state = StatePayload(
                    session: "0a1b2c3d4e5f6071", seq: seq, timestamp: 1_765_894_125_000,
                    state: PeerFlags(), reason: .goodbye, episode: 0, intervalMs: interval
                )
                let padded = try state.encodedPadded()
                XCTAssertGreaterThanOrEqual(padded.count, StatePayload.minPlaintextSize)
                XCTAssertLessThanOrEqual(padded.count, StatePayload.minPlaintextSize + 9, "only as much as needed")
                let decoded = try XCTUnwrap(PeerJSON.decode(StatePayload.self, from: padded))
                XCTAssertTrue(decoded.isValid(for: .state))
                var unpadded = decoded
                unpadded.pad = nil
                XCTAssertEqual(unpadded, state)
            }
        }
    }

    func testLargeStatesAreNotPadded() throws {
        let state = StatePayload(
            session: "0a1b2c3d4e5f6071", seq: 1, timestamp: 1, state: PeerFlags(), reason: .pairConfirm,
            episode: 0, intervalMs: 5_000, peerName: String(repeating: "M", count: 64),
            pad: "leftover"
        )
        var bare = state
        bare.pad = nil
        let plain = try PeerJSON.encode(bare)
        if plain.count >= StatePayload.minPlaintextSize {
            XCTAssertEqual(try state.encodedPadded(), plain)
        } else {
            XCTAssertGreaterThanOrEqual(try state.encodedPadded().count, StatePayload.minPlaintextSize)
        }
        XCTAssertLessThanOrEqual(try state.encodedPadded().count + PeerFrame.minSize, PeerFrame.maxSize)
    }
}
