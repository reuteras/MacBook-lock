import Foundation
@testable import PeerLink
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The `handshake` and `handshake_rejects` parts of `vectors.json` (spec §9, §14).
enum HandshakeVectors {
    static let macID = VectorGenerator.senderID
    static let agentID = VectorGenerator.agentID
    static let pairingID = [UInt8](repeating: 0x5A, count: 16)
    static let macPrivateKey = [UInt8](repeating: 0x11, count: 32)
    static let agentPrivateKey = [UInt8](repeating: 0x22, count: 32)
    static let macNonce = [UInt8](repeating: 0xA1, count: 16)
    static let agentNonce = [UInt8](repeating: 0xB2, count: 16)

    /// A valid point with a small x, so that x + p still fits in 32 bytes.
    static let smallX = hex("0000000000000000000000000000000000000000000000000000000000000005")
    static let smallXY = hex("459243b9aa581806fe913bce99817ade11ca503c64d9a3c533415c083248fbcc")
    static let smallXPlusP = hex("ffffffff00000001000000000000000000000001000000000000000000000004")

    static func initiator() throws -> PairingInitiator {
        PairingInitiator(
            senderID: try uuid(macID),
            privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: macPrivateKey),
            nonce: macNonce,
            pairingID: pairingID
        )
    }

    static func responder() throws -> PairingResponder {
        PairingResponder(
            senderID: try uuid(agentID),
            privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: agentPrivateKey),
            nonce: agentNonce
        )
    }

    static func make() throws -> HandshakeVector {
        var mac = try initiator()
        var agent = try responder()
        let keyMessage = try agent.receiveHello(mac.hello)
        let macResult = try mac.receiveKey(keyMessage)
        let reveal = try unwrap(mac.reveal)
        let agentResult = try agent.receiveReveal(reveal)
        guard macResult.code == agentResult.code,
            macResult.key.withUnsafeBytes({ Array($0) }) == agentResult.key.withUnsafeBytes({ Array($0) })
        else { throw VectorError.mismatch }

        let macKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: macPrivateKey)
        let agentKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: agentPrivateKey)
        let secret = try macKey.sharedSecretFromKeyAgreement(with: agentKey.publicKey)
        return HandshakeVector(
            macSenderId: macID,
            agentSenderId: agentID,
            pairingIdHex: pairingID.hexString,
            macPrivateKeyHex: macPrivateKey.hexString,
            macPublicKeyHex: macKey.publicKey.x963Representation.hexString,
            macNonceHex: macNonce.hexString,
            agentPrivateKeyHex: agentPrivateKey.hexString,
            agentPublicKeyHex: agentKey.publicKey.x963Representation.hexString,
            agentNonceHex: agentNonce.hexString,
            commitmentHex: Array(mac.hello.suffix(32)).hexString,
            helloHex: mac.hello.hexString,
            pairKeyHex: keyMessage.hexString,
            revealHex: reveal.hexString,
            transcriptHashHex: macResult.transcriptHash.hexString,
            sharedSecretHex: secret.withUnsafeBytes { Array($0) }.hexString,
            pairingKeyHex: macResult.key.withUnsafeBytes { Array($0) }.hexString,
            code: macResult.code
        )
    }

    // swiftlint:disable:next function_body_length
    static func rejects() throws -> [HandshakeRejectVector] {
        var mac = try initiator()
        var agent = try responder()
        let hello = [UInt8](mac.hello)
        let keyMessage = [UInt8](try agent.receiveHello(mac.hello))
        _ = try mac.receiveKey(Data(keyMessage))
        let reveal = [UInt8](try unwrap(mac.reveal))
        let otherID = PeerFrame.uuidBytes(try uuid(VectorGenerator.strangerID))
        let macIDBytes = PeerFrame.uuidBytes(try uuid(macID))
        let macPointY = [UInt8](try P256.KeyAgreement.PrivateKey(rawRepresentation: macPrivateKey)
            .publicKey.x963Representation)[33..<65]
        let macPointX = [UInt8](try P256.KeyAgreement.PrivateKey(rawRepresentation: macPrivateKey)
            .publicKey.x963Representation)[1..<33]

        var vectors: [HandshakeRejectVector] = []
        func add(_ name: String, to side: String, _ messages: [[UInt8]], expect: String) {
            vectors.append(HandshakeRejectVector(
                name: name, recipient: side, messagesHex: messages.map(\.hexString), expect: expect
            ))
        }
        func with(_ bytes: [UInt8], _ range: Range<Int>, _ replacement: [UInt8]) -> [UInt8] {
            var copy = bytes
            copy.replaceSubrange(range, with: replacement)
            return copy
        }
        /// A PAIR_HELLO committing to `point`, and the PAIR_REVEAL that reveals it.
        func committed(to point: [UInt8]) -> [[UInt8]] {
            let commitment = PairingWire.commitment(publicKey: point, nonce: macNonce)
            return [with(hello, 38..<70, commitment), with(reveal, 38..<103, point)]
        }

        let invalidPoints: [(String, [UInt8])] = [
            ("off the curve", [0x04] + smallX + with(smallXY, 31..<32, [smallXY[31] ^ 0x01])),
            ("x = valid x + p (not reduced)", [0x04] + smallXPlusP + smallXY),
            ("y >= p", [0x04] + macPointX + [UInt8](repeating: 0xFF, count: 32)),
            ("prefix 0x02", [0x02] + macPointX + macPointY),
            ("prefix 0x03", [0x03] + macPointX + macPointY),
            ("prefix 0x00", [0x00] + macPointX + macPointY),
            ("all zeros", [UInt8](repeating: 0, count: 65))
        ]

        // Agent, PAIR_HELLO step.
        add("agent: valid exchange", to: "agent", [hello, reveal], expect: "accept")
        add("agent: hello repeated", to: "agent", [hello, hello], expect: "accept")
        add("agent: reveal repeated", to: "agent", [hello, reveal, reveal], expect: "accept")
        add("agent: hello one byte short", to: "agent", [Array(hello.dropLast())], expect: "size")
        add("agent: hello one byte long", to: "agent", [hello + [0]], expect: "size")
        add("agent: hello shorter than the prefix", to: "agent", [Array(hello.prefix(37))], expect: "size")
        add("agent: bad magic", to: "agent", [with(hello, 0..<1, [0x4E])], expect: "magic")
        add("agent: version 2", to: "agent", [with(hello, 4..<5, [0x02])], expect: "version")
        add("agent: PAIR_KEY type sent to the agent", to: "agent", [with(hello, 5..<6, [0x11])], expect: "type")
        add("agent: reveal before hello", to: "agent", [reveal], expect: "type")
        add("agent: hello with the agent's own sender_id", to: "agent",
            [with(hello, 6..<22, PeerFrame.uuidBytes(try uuid(agentID)))], expect: "sender")
        add("agent: a second, different hello", to: "agent",
            [hello, with(hello, 22..<38, [UInt8](repeating: 0x5B, count: 16))], expect: "conflict")
        // Agent, PAIR_REVEAL step.
        add("agent: reveal with another pairing_id", to: "agent",
            [hello, with(reveal, 22..<38, [UInt8](repeating: 0x5B, count: 16))], expect: "pairing_id")
        add("agent: reveal from another sender", to: "agent",
            [hello, with(reveal, 6..<22, otherID)], expect: "sender")
        add("agent: reveal with another nonce", to: "agent",
            [hello, with(reveal, 103..<119, [UInt8](repeating: 0xA2, count: 16))], expect: "commitment")
        add("agent: reveal with another public key", to: "agent",
            [hello, with(reveal, 38..<103, [0x04] + smallX + smallXY)], expect: "commitment")
        add("agent: reveal one byte short", to: "agent", [hello, Array(reveal.dropLast())], expect: "size")
        add("agent: a second, different reveal", to: "agent",
            [hello, reveal, with(reveal, 103..<119, [UInt8](repeating: 0xA2, count: 16))], expect: "conflict")
        for (name, point) in invalidPoints {
            add("agent: revealed key \(name)", to: "agent", committed(to: point), expect: "point")
        }

        // Mac, PAIR_KEY step.
        add("mac: valid PAIR_KEY", to: "mac", [keyMessage], expect: "accept")
        add("mac: PAIR_KEY repeated", to: "mac", [keyMessage, keyMessage], expect: "accept")
        add("mac: PAIR_KEY one byte short", to: "mac", [Array(keyMessage.dropLast())], expect: "size")
        add("mac: hello type sent to the Mac", to: "mac", [with(keyMessage, 5..<6, [0x10])], expect: "type")
        add("mac: PAIR_KEY with another pairing_id", to: "mac",
            [with(keyMessage, 22..<38, [UInt8](repeating: 0x5B, count: 16))], expect: "pairing_id")
        add("mac: PAIR_KEY with the Mac's own sender_id", to: "mac",
            [with(keyMessage, 6..<22, macIDBytes)], expect: "sender")
        add("mac: a second, different PAIR_KEY", to: "mac",
            [keyMessage, with(keyMessage, 103..<119, [UInt8](repeating: 0xB3, count: 16))], expect: "conflict")
        for (name, point) in invalidPoints {
            add("mac: agent key \(name)", to: "mac", [with(keyMessage, 38..<103, point)], expect: "point")
        }
        return vectors
    }

    private static func uuid(_ string: String) throws -> UUID {
        try unwrap(UUID(uuidString: string))
    }

    private static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw VectorError.mismatch }
        return value
    }
}

enum VectorError: Error {
    case mismatch
}

struct HandshakeVector: Codable {
    var macSenderId: String
    var agentSenderId: String
    var pairingIdHex: String
    var macPrivateKeyHex: String
    var macPublicKeyHex: String
    var macNonceHex: String
    var agentPrivateKeyHex: String
    var agentPublicKeyHex: String
    var agentNonceHex: String
    var commitmentHex: String
    var helloHex: String
    var pairKeyHex: String
    var revealHex: String
    var transcriptHashHex: String
    var sharedSecretHex: String
    var pairingKeyHex: String
    var code: String
}

struct HandshakeRejectVector: Codable {
    var name: String
    /// `agent` or `mac`.
    var recipient: String
    var messagesHex: [String]
    /// `accept` or a ``PairingRejection`` raw value.
    var expect: String
}
