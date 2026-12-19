import Foundation
import XCTest
@testable import PeerLink

/// Random-input tests for the pairing parser (spec §13.3, AC3), like
/// `PeerFrameTests.testRandomInputIsRejected` for frames. Random and mutated datagrams go to
/// both roles at every step: none may crash, and none may complete a pairing it should not.
final class PairingFuzzTests: XCTestCase {
    private static let rounds = 5_000

    /// A genuine exchange: the messages, and each side just before the step under test.
    private struct Exchange {
        let hello: Data
        let keyMessage: Data
        let reveal: Data
        let waitingForHello: PairingResponder
        let waitingForKey: PairingInitiator
        let waitingForReveal: PairingResponder
        let result: PairingResult

        init() throws {
            let mac = PairingInitiator(senderID: UUID())
            var agent = PairingResponder(senderID: UUID())
            waitingForHello = agent
            waitingForKey = mac
            hello = mac.hello
            keyMessage = try agent.receiveHello(hello)
            waitingForReveal = agent
            var macCopy = mac
            result = try macCopy.receiveKey(keyMessage)
            reveal = try XCTUnwrap(macCopy.reveal)
        }
    }

    /// Any change to PAIR_REVEAL is refused: every byte is bound by the commitment, the
    /// `pairing_id` or the sender check.
    func testMutatedRevealIsRejected() throws {
        let exchange = try Exchange()
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<Self.rounds {
            let bytes = datagram(near: exchange.reveal, using: &generator)
            if bytes == exchange.reveal { continue }
            var agent = exchange.waitingForReveal
            XCTAssertThrowsError(try agent.receiveReveal(bytes))
            XCTAssertNil(agent.result)
        }
        var agent = exchange.waitingForReveal
        XCTAssertEqual(try agent.receiveReveal(exchange.reveal).transcriptHash, exchange.result.transcriptHash)
    }

    /// A changed PAIR_KEY may only be accepted if the header and `pairing_id` are intact, and it
    /// never yields the genuine transcript, so the codes on the two screens would differ.
    func testMutatedKeyNeverCompletesTheGenuinePairing() throws {
        let exchange = try Exchange()
        let bound = Array(exchange.keyMessage[0..<6]) + Array(exchange.keyMessage[22..<PairingWire.prefixSize])
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<Self.rounds {
            let bytes = datagram(near: exchange.keyMessage, using: &generator)
            if bytes == exchange.keyMessage { continue }
            var mac = exchange.waitingForKey
            guard let result = try? mac.receiveKey(bytes) else {
                XCTAssertNil(mac.reveal)
                continue
            }
            XCTAssertEqual(bytes.count, PairingMessageType.key.size)
            XCTAssertEqual(Array(bytes[0..<6]) + Array(bytes[22..<PairingWire.prefixSize]), bound)
            XCTAssertNotEqual(result.transcriptHash, exchange.result.transcriptHash)
        }
    }

    /// PAIR_HELLO carries no secret, so a changed one may start an attempt, but only with an
    /// intact header, and the reply is always a well-formed PAIR_KEY.
    func testMutatedHelloGetsAWellFormedReplyOrNone() throws {
        let exchange = try Exchange()
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<Self.rounds {
            let bytes = datagram(near: exchange.hello, using: &generator)
            var agent = exchange.waitingForHello
            guard let reply = try? agent.receiveHello(bytes) else {
                XCTAssertNil(agent.peerID)
                continue
            }
            XCTAssertEqual(bytes.count, PairingMessageType.hello.size)
            XCTAssertEqual(Array(bytes[0..<6]), Array(exchange.hello[0..<6]))
            XCTAssertEqual(reply.count, PairingMessageType.key.size)
        }
    }

    /// Messages that arrive at the wrong step are dropped, whatever they contain.
    func testRandomInputAtTheWrongStepIsRejected() throws {
        let exchange = try Exchange()
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<Self.rounds {
            let messages = [exchange.hello, exchange.keyMessage, exchange.reveal]
            let bytes = datagram(near: messages[Int.random(in: 0..<3, using: &generator)], using: &generator)
            // The agent has had no PAIR_HELLO, so any PAIR_REVEAL is out of order.
            var fresh = exchange.waitingForHello
            XCTAssertThrowsError(try fresh.receiveReveal(bytes))
            // The Mac waits for PAIR_KEY: anything with another type byte is dropped.
            if bytes.count > 5, bytes[5] != PairingMessageType.key.rawValue {
                var mac = exchange.waitingForKey
                XCTAssertThrowsError(try mac.receiveKey(bytes))
            }
        }
    }

    /// Either random bytes of a random length (up to just past the largest datagram), or the
    /// valid message with one to four bytes changed, cut short or extended.
    private func datagram(near valid: Data, using generator: inout SystemRandomNumberGenerator) -> Data {
        switch Int.random(in: 0..<4, using: &generator) {
        case 0:
            let count = Int.random(in: 0...(PeerFrame.maxSize + 8), using: &generator)
            return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
        case 1:
            return valid.prefix(Int.random(in: 0..<valid.count, using: &generator))
        case 2:
            var bytes = valid
            bytes.append(contentsOf: (0..<Int.random(in: 1...8, using: &generator)).map { _ in
                UInt8.random(in: 0...255, using: &generator)
            })
            return bytes
        default:
            var bytes = [UInt8](valid)
            for _ in 0..<Int.random(in: 1...4, using: &generator) {
                let index = Int.random(in: 0..<bytes.count, using: &generator)
                bytes[index] ^= UInt8.random(in: 1...255, using: &generator)
            }
            return Data(bytes)
        }
    }
}
