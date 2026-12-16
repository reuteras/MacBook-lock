import Foundation
import XCTest
@testable import PeerLink

final class PeerStateMachineTests: XCTestCase {
    func testEpisodeCountsAwayRisingEdges() {
        var machine = PeerStateMachine()
        XCTAssertEqual(machine.handle(.detector(away: true)), .stateChange)
        XCTAssertEqual(machine.episode, 1)
        XCTAssertNil(machine.handle(.detector(away: true)))
        XCTAssertEqual(machine.episode, 1)
        XCTAssertEqual(machine.handle(.detector(away: false)), .stateChange)
        XCTAssertEqual(machine.handle(.detector(away: true)), .stateChange)
        XCTAssertEqual(machine.episode, 2)
    }

    func testFlagsAreIndependent() {
        var machine = PeerStateMachine()
        _ = machine.handle(.screen(locked: true))
        _ = machine.handle(.disabled(true))
        XCTAssertEqual(machine.flags, PeerFlags(away: false, macLocked: true, sleeping: false, disabled: true))
        XCTAssertNil(machine.handle(.screen(locked: true)))
    }

    func testSleepAndWakeAlwaysSend() {
        var machine = PeerStateMachine()
        XCTAssertEqual(machine.handle(.willSleep), .sleeping)
        XCTAssertTrue(machine.flags.sleeping)
        XCTAssertEqual(machine.handle(.willSleep), .sleeping)
        XCTAssertEqual(machine.handle(.didWake), .stateChange)
        XCTAssertFalse(machine.flags.sleeping)
    }

    func testPayloadsHaveIncreasingSeqAndValidate() throws {
        var machine = PeerStateMachine(intervalMs: 5_000)
        _ = machine.handle(.detector(away: true))
        let payloads = PeerTiming.burstOffsetsMs.map {
            machine.nextPayload(reason: .stateChange, nowMs: 1_000 + Int64($0))
        }
        XCTAssertEqual(payloads.map(\.seq), [1, 2, 3])
        XCTAssertTrue(payloads.allSatisfy { $0.session == machine.session && $0.state.away && $0.episode == 1 })
        XCTAssertTrue(payloads.allSatisfy { $0.isValid(for: .state) })

        let data = try PeerJSON.encode(payloads[0])
        XCTAssertEqual(PeerJSON.decode(StatePayload.self, from: data), payloads[0])
        let json = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        XCTAssertTrue(json.contains(#""mac_locked":false"#))
        XCTAssertTrue(json.contains(#""ts":1000"#))
        XCTAssertFalse(json.contains("peer_name"))
    }

    func testPairConfirmCarriesPeerName() {
        var machine = PeerStateMachine()
        let confirm = machine.nextPayload(reason: .pairConfirm, nowMs: 1, peerName: "Test Mac")
        XCTAssertEqual(confirm.peerName, "Test Mac")
        XCTAssertTrue(confirm.isValid(for: .pairConfirm))
        XCTAssertFalse(confirm.isValid(for: .state))
        XCTAssertNil(machine.nextPayload(reason: .heartbeat, nowMs: 2, peerName: "ignored").peerName)
    }

    func testIntervalIsClamped() {
        XCTAssertEqual(PeerStateMachine(intervalMs: 100).intervalMs, 2_000)
        XCTAssertEqual(PeerStateMachine(intervalMs: 999_999).intervalMs, 30_000)
    }

    func testSessionIsRandomHex() {
        let first = PeerSession.make()
        XCTAssertTrue(PeerSession.isValid(first))
        XCTAssertNotEqual(first, PeerSession.make())
        XCTAssertFalse(PeerSession.isValid("B3F1C2D4E5A6F708"))
        XCTAssertFalse(PeerSession.isValid("b3f1"))
    }
}
