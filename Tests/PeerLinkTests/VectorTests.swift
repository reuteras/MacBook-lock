import Foundation
import XCTest
@testable import PeerLink
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Shared interoperability vectors (spec §14). The Windows agent's tests read the same file.
///
/// Regenerate after a deliberate format change with
/// `PEERLINK_WRITE_VECTORS=1 swift test --filter VectorTests`, then review the diff.
final class VectorTests: XCTestCase {
    static let fileURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("PeerLinkVectors/vectors.json")

    func testVectorFileIsUpToDate() throws {
        let generated = try Self.encode(VectorGenerator.make())
        if ProcessInfo.processInfo.environment["PEERLINK_WRITE_VECTORS"] == "1" {
            try generated.write(to: Self.fileURL)
        }
        let committed = try Data(contentsOf: Self.fileURL)
        XCTAssertEqual(
            String(bytes: committed, encoding: .utf8),
            String(bytes: generated, encoding: .utf8),
            "vectors.json differs from the generator; regenerate deliberately or fix the code"
        )
    }

    func testFramesThroughReceiver() throws {
        let file = try Self.loadVectors()
        let sender = try XCTUnwrap(UUID(uuidString: file.senderId))
        let key = SymmetricKey(data: hex(file.keyHex))
        var receivers = [
            "state": PeerReceiver(accepts: .state, senderID: sender, key: key, skewWindowMs: file.skewWindowMs),
            "pair_confirm": PeerReceiver(
                accepts: .pairConfirm, senderID: sender, key: key, skewWindowMs: file.skewWindowMs
            )
        ]
        for vector in file.frames where vector.direction == "to_agent" {
            let name = try XCTUnwrap(vector.receiver, vector.name)
            var receiver = try XCTUnwrap(receivers[name], vector.name)
            let result: String
            do {
                _ = try receiver.receive(Data(hex(vector.frameHex)), nowMs: file.nowMs)
                result = "accept"
            } catch {
                result = error.rawValue
            }
            receivers[name] = receiver
            XCTAssertEqual(result, vector.expect, vector.name)
        }
    }

    func testEncodingMatches() throws {
        let file = try Self.loadVectors()
        let key = SymmetricKey(data: hex(file.keyHex))
        var checked = 0
        for vector in file.frames {
            guard let typeByte = vector.msgType, let sender = vector.senderId,
                let nonce = vector.nonceHex, let payload = vector.payload
            else { continue }
            let frame = try PeerFrame.seal(
                type: try XCTUnwrap(PeerMessageType(rawValue: typeByte)),
                senderID: try XCTUnwrap(UUID(uuidString: sender)),
                payload: Data(payload.utf8),
                key: key,
                nonce: hex(nonce)
            )
            XCTAssertEqual(frame.hexString, vector.frameHex, vector.name)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 5)
    }

    func testAckFramesOpen() throws {
        let file = try Self.loadVectors()
        let key = SymmetricKey(data: hex(file.keyHex))
        let acks = file.frames.filter { $0.direction == "to_mac" }
        XCTAssertFalse(acks.isEmpty)
        for vector in acks {
            let plaintext = try PeerFrame.open(Data(hex(vector.frameHex)), key: key)
            let ack = try XCTUnwrap(PeerJSON.decode(AckPayload.self, from: plaintext), vector.name)
            XCTAssertTrue(ack.isValid, vector.name)
        }
    }

    /// Both roles, built only from the recorded inputs, produce the recorded bytes, key and code.
    func testHandshakeVector() throws {
        let vector = try Self.loadVectors().handshake
        var mac = PairingInitiator(
            senderID: try XCTUnwrap(UUID(uuidString: vector.macSenderId)),
            privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: hex(vector.macPrivateKeyHex)),
            nonce: hex(vector.macNonceHex),
            pairingID: hex(vector.pairingIdHex)
        )
        var agent = PairingResponder(
            senderID: try XCTUnwrap(UUID(uuidString: vector.agentSenderId)),
            privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: hex(vector.agentPrivateKeyHex)),
            nonce: hex(vector.agentNonceHex)
        )
        XCTAssertEqual(mac.hello.hexString, vector.helloHex)
        XCTAssertEqual(Array(mac.hello.suffix(32)).hexString, vector.commitmentHex)
        let keyMessage = try agent.receiveHello(Data(hex(vector.helloHex)))
        XCTAssertEqual(keyMessage.hexString, vector.pairKeyHex)
        let macResult = try mac.receiveKey(keyMessage)
        XCTAssertEqual(mac.reveal?.hexString, vector.revealHex)
        let agentResult = try agent.receiveReveal(Data(hex(vector.revealHex)))
        for result in [macResult, agentResult] {
            XCTAssertEqual(result.code, vector.code)
            XCTAssertEqual(result.transcriptHash.hexString, vector.transcriptHashHex)
            XCTAssertEqual(result.key.withUnsafeBytes { Array($0) }.hexString, vector.pairingKeyHex)
        }
        XCTAssertEqual(macResult.peerID.uuidString, vector.agentSenderId)
        XCTAssertEqual(agentResult.peerID.uuidString, vector.macSenderId)
    }

    func testHandshakeRejects() throws {
        let file = try Self.loadVectors()
        XCTAssertGreaterThan(file.handshakeRejects.count, 20)
        for vector in file.handshakeRejects {
            var mac = try HandshakeVectors.initiator()
            var agent = try HandshakeVectors.responder()
            var result = "accept"
            for (index, messageHex) in vector.messagesHex.enumerated() {
                let message = Data(hex(messageHex))
                do {
                    if vector.recipient == "mac" {
                        _ = try mac.receiveKey(message)
                    } else if message.count >= 6, message[5] == PairingMessageType.reveal.rawValue {
                        _ = try agent.receiveReveal(message)
                    } else {
                        _ = try agent.receiveHello(message)
                    }
                    result = "accept"
                } catch {
                    result = error.rawValue
                    XCTAssertEqual(index, vector.messagesHex.count - 1, "\(vector.name): earlier message refused")
                    break
                }
            }
            XCTAssertEqual(result, vector.expect, vector.name)
        }
    }

    func testBudget() throws {
        let budget = try Self.loadVectors().budget
        XCTAssertEqual(budget.smallestState.utf8.count, budget.smallestStateBytes)
        XCTAssertEqual(budget.largestAck.utf8.count, budget.largestAckBytes)
        XCTAssertGreaterThanOrEqual(budget.smallestStateBytes, budget.minStatePlaintextBytes)
        XCTAssertLessThanOrEqual(budget.largestAckBytes, budget.smallestStateBytes)
        let state = try XCTUnwrap(PeerJSON.decode(StatePayload.self, from: Data(budget.smallestState.utf8)))
        XCTAssertTrue(state.isValid(for: .state))
        let ack = try XCTUnwrap(PeerJSON.decode(AckPayload.self, from: Data(budget.largestAck.utf8)))
        XCTAssertTrue(ack.isValid)
        XCTAssertEqual(ack.pcStatus.agentVersion.count, budget.maxAgentVersionLength)
    }

    // MARK: - File format

    static func loadVectors() throws -> VectorFile {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(VectorFile.self, from: Data(contentsOf: fileURL))
    }

    static func encode(_ file: VectorFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Prettier style (super-linter checks it): `"key": value`, not Foundation's `"key" : value`.
        // Payload strings are escaped JSON, so the pattern cannot occur inside a value.
        let text = (String(bytes: try encoder.encode(file), encoding: .utf8) ?? "")
            .replacingOccurrences(of: "\" : ", with: "\": ")
        return Data((text + "\n").utf8)
    }
}

struct VectorFile: Codable {
    var description: [String]
    var keyHex: String
    var senderId: String
    var nowMs: Int64
    var skewWindowMs: Int64
    var frames: [FrameVector]
    var handshake: HandshakeVector
    var handshakeRejects: [HandshakeRejectVector]
    var budget: BudgetVector
}

/// Spec §13.3: no ACK is larger than the message it answers.
struct BudgetVector: Codable {
    var minStatePlaintextBytes: Int
    var maxAgentVersionLength: Int
    var smallestState: String
    var smallestStateBytes: Int
    var largestAck: String
    var largestAckBytes: Int
}

struct FrameVector: Codable {
    var name: String
    /// `to_agent`: deliver to one receiver in file order. `to_mac`: an ACK.
    var direction: String
    /// For `to_agent`: `state` or `pair_confirm`, the receiver to deliver to.
    var receiver: String?
    var frameHex: String
    /// `accept` or a ``PeerRejection`` raw value.
    var expect: String
    /// Set when the frame is a plain `seal` of these inputs, so encoders can check their output.
    var msgType: UInt8?
    var senderId: String?
    var nonceHex: String?
    var payload: String?
}
