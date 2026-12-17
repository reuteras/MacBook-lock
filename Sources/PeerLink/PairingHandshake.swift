import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Pairing (spec §9): an ephemeral P-256 key exchange in which the Mac commits to its key before
// it sees the agent's, so a man in the middle has one 1-in-a-million guess at making the two
// comparison codes equal. Both sides derive the pairing key and the code from the transcript.

/// The cleartext pairing messages (spec §9.3). They share the first 22 bytes of a frame.
public enum PairingMessageType: UInt8, Sendable, CaseIterable {
    /// Mac → agent: `pairing_id` and the commitment.
    case hello = 0x10
    /// Agent → Mac: the agent's public key and nonce.
    case key = 0x11
    /// Mac → agent: the Mac's public key and nonce, which must match the commitment.
    case reveal = 0x12

    /// The exact size of the message.
    public var size: Int {
        switch self {
        case .hello: PairingWire.prefixSize + 32
        case .key, .reveal: PairingWire.prefixSize + PairingWire.publicKeySize + PairingWire.nonceSize
        }
    }
}

/// Why a pairing message was refused. Raw values are the names used in `vectors.json`.
///
/// `size`, `magic`, `version` and `type` mean the datagram is not the expected pairing message:
/// drop it. The others mean someone sent a message for this attempt that does not fit it, which
/// may be an attack: abort the attempt and tell the user (spec §9.3).
public enum PairingRejection: String, Error, Sendable, CaseIterable {
    case size
    case magic
    case version
    /// Not the message type expected at this step.
    case type
    /// `pairing_id` is not the one of this attempt.
    case pairingID = "pairing_id"
    /// `sender_id` is our own, or not the one that started this attempt.
    case sender
    /// The public key is not a valid uncompressed P-256 point.
    case point
    /// PAIR_REVEAL does not match the commitment in PAIR_HELLO.
    case commitment
    /// A different message arrived for a step that already has one.
    case conflict

    /// Whether the attempt must be aborted (see the type's documentation).
    public var abortsAttempt: Bool {
        switch self {
        case .size, .magic, .version, .type: false
        case .pairingID, .sender, .point, .commitment, .conflict: true
        }
    }
}

/// What a completed exchange yields on both sides.
public struct PairingResult: Sendable {
    /// The new 256-bit pairing key. Store it only after the user confirmed the code and
    /// PAIR_CONFIRM was acknowledged (spec §9.2).
    public let key: SymmetricKey
    /// Six digits, with leading zeros.
    public let code: String
    /// The other side's `sender_id`.
    public let peerID: UUID
    /// SHA-256 of PAIR_HELLO ‖ PAIR_KEY ‖ PAIR_REVEAL.
    public let transcriptHash: [UInt8]

    /// The code as shown to the user: `123 456`.
    public var displayCode: String {
        "\(code.prefix(3)) \(code.suffix(3))"
    }
}

/// Mac side of the exchange. Send ``hello`` (again every second) until ``receiveKey(_:)``
/// succeeds, then send ``reveal`` (again every second) until PAIR_CONFIRM is acknowledged.
public struct PairingInitiator: Sendable {
    public let senderID: UUID
    public let pairingID: [UInt8]
    /// PAIR_HELLO, ready to send.
    public let hello: Data
    /// PAIR_REVEAL, once PAIR_KEY has arrived.
    public private(set) var reveal: Data?
    public private(set) var result: PairingResult?
    private let privateKey: P256.KeyAgreement.PrivateKey // gitleaks:allow (a declaration, not a key)
    private let nonce: [UInt8]
    private var keyMessage: Data?

    public init(senderID: UUID) {
        self.init(
            senderID: senderID,
            privateKey: P256.KeyAgreement.PrivateKey(),
            nonce: PeerFrame.randomBytes(PairingWire.nonceSize),
            pairingID: PeerFrame.randomBytes(PairingWire.pairingIDSize)
        )
    }

    /// Fixed inputs, for the test vectors only.
    init(senderID: UUID, privateKey: P256.KeyAgreement.PrivateKey, nonce: [UInt8], pairingID: [UInt8]) {
        precondition(nonce.count == PairingWire.nonceSize && pairingID.count == PairingWire.pairingIDSize)
        self.senderID = senderID
        self.privateKey = privateKey
        self.nonce = nonce
        self.pairingID = pairingID
        let publicKey = privateKey.publicKey.x963Representation
        var hello = PairingWire.prefix(.hello, senderID: senderID, pairingID: pairingID)
        hello.append(contentsOf: PairingWire.commitment(publicKey: [UInt8](publicKey), nonce: nonce))
        self.hello = hello
    }

    /// Handles PAIR_KEY. A repeat of the same message returns the same result.
    public mutating func receiveKey(_ datagram: Data) throws(PairingRejection) -> PairingResult {
        // Parse first: a stray datagram is dropped, only a well-formed different PAIR_KEY conflicts.
        let message = try PairingWire.parse(datagram, expecting: .key)
        if let keyMessage, let result {
            guard datagram == keyMessage else { throw .conflict }
            return result
        }
        guard message.pairingID == pairingID else { throw .pairingID }
        guard message.senderID != senderID else { throw .sender }
        let peerKey = try PairingWire.publicKey(Array(message.body.prefix(PairingWire.publicKeySize)))

        var reveal = PairingWire.prefix(.reveal, senderID: senderID, pairingID: pairingID)
        reveal.append(privateKey.publicKey.x963Representation)
        reveal.append(contentsOf: nonce)
        let result = try PairingWire.derive(
            privateKey: privateKey, peerKey: peerKey, peerID: message.senderID,
            transcript: [hello, datagram, reveal]
        )
        self.keyMessage = datagram
        self.reveal = reveal
        self.result = result
        return result
    }
}

/// Agent side of the exchange, for one pairing window. Reference for the Windows agent.
public struct PairingResponder: Sendable {
    public let senderID: UUID
    /// The Mac that started this attempt, once PAIR_HELLO has arrived.
    public private(set) var peerID: UUID?
    public private(set) var result: PairingResult?
    private let privateKey: P256.KeyAgreement.PrivateKey // gitleaks:allow (a declaration, not a key)
    private let nonce: [UInt8]
    private var hello: Data?
    private var keyMessage: Data?
    private var reveal: Data?

    public init(senderID: UUID) {
        self.init(
            senderID: senderID,
            privateKey: P256.KeyAgreement.PrivateKey(),
            nonce: PeerFrame.randomBytes(PairingWire.nonceSize)
        )
    }

    /// Fixed inputs, for the test vectors only.
    init(senderID: UUID, privateKey: P256.KeyAgreement.PrivateKey, nonce: [UInt8]) {
        precondition(nonce.count == PairingWire.nonceSize)
        self.senderID = senderID
        self.privateKey = privateKey
        self.nonce = nonce
    }

    /// Handles PAIR_HELLO and returns PAIR_KEY to send back. The first PAIR_HELLO binds the
    /// attempt; a repeat of it gets the same reply, and any other one is a ``PairingRejection/conflict``.
    public mutating func receiveHello(_ datagram: Data) throws(PairingRejection) -> Data {
        let message = try PairingWire.parse(datagram, expecting: .hello)
        if let hello, let keyMessage {
            guard datagram == hello else { throw .conflict }
            return keyMessage
        }
        guard message.senderID != senderID else { throw .sender }
        var reply = PairingWire.prefix(.key, senderID: senderID, pairingID: message.pairingID)
        reply.append(privateKey.publicKey.x963Representation)
        reply.append(contentsOf: nonce)
        hello = datagram
        keyMessage = reply
        peerID = message.senderID
        return reply
    }

    /// Handles PAIR_REVEAL: checks the commitment and derives the key and code. A repeat of the
    /// same message returns the same result.
    public mutating func receiveReveal(_ datagram: Data) throws(PairingRejection) -> PairingResult {
        guard let hello, let keyMessage, let peerID else { throw .type }
        let message = try PairingWire.parse(datagram, expecting: .reveal)
        if let reveal, let result {
            guard datagram == reveal else { throw .conflict }
            return result
        }
        let helloMessage = try PairingWire.parse(hello, expecting: .hello)
        guard message.pairingID == helloMessage.pairingID else { throw .pairingID }
        guard message.senderID == peerID else { throw .sender }

        let publicKeyBytes = Array(message.body.prefix(PairingWire.publicKeySize))
        let peerNonce = Array(message.body.suffix(PairingWire.nonceSize))
        let expected = PairingWire.commitment(publicKey: publicKeyBytes, nonce: peerNonce)
        guard PairingWire.constantTimeEqual(expected, helloMessage.body) else { throw .commitment }
        let peerKey = try PairingWire.publicKey(publicKeyBytes)

        let result = try PairingWire.derive(
            privateKey: privateKey, peerKey: peerKey, peerID: peerID,
            transcript: [hello, keyMessage, datagram]
        )
        self.reveal = datagram
        self.result = result
        return result
    }
}

/// Encoding, parsing and derivation shared by both roles (spec §9.3, §9.4).
enum PairingWire {
    static let prefixSize = 38
    static let pairingIDSize = 16
    static let nonceSize = 16
    static let publicKeySize = 65
    static let commitLabel = Array("MBL1 pair commit".utf8)
    static let keyInfo = Data("MBL1 pairing key".utf8)
    static let codeInfo = Data("MBL1 pairing code".utf8)

    struct Message {
        let senderID: UUID
        let pairingID: [UInt8]
        let body: [UInt8]
    }

    static func prefix(_ type: PairingMessageType, senderID: UUID, pairingID: [UInt8]) -> Data {
        var data = Data(PeerFrame.magic)
        data.append(PeerFrame.version)
        data.append(type.rawValue)
        data.append(contentsOf: PeerFrame.uuidBytes(senderID))
        data.append(contentsOf: pairingID)
        return data
    }

    /// Checks in order: size bounds, magic, version, type, exact size.
    static func parse(_ datagram: Data, expecting type: PairingMessageType) throws(PairingRejection) -> Message {
        let bytes = [UInt8](datagram)
        guard bytes.count >= prefixSize, bytes.count <= PeerFrame.maxSize else { throw .size }
        guard Array(bytes[0..<4]) == PeerFrame.magic else { throw .magic }
        guard bytes[4] == PeerFrame.version else { throw .version }
        guard bytes[5] == type.rawValue else { throw .type }
        guard bytes.count == type.size else { throw .size }
        return Message(
            senderID: PeerFrame.uuid(from: Array(bytes[6..<22])),
            pairingID: Array(bytes[22..<prefixSize]),
            body: Array(bytes[prefixSize...])
        )
    }

    static func commitment(publicKey: [UInt8], nonce: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: commitLabel + publicKey + nonce))
    }

    /// The P-256 field prime p, big-endian.
    static let fieldPrime: [UInt8] = [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
    ]

    /// An uncompressed X9.63 P-256 point: prefix `0x04`, both coordinates below p (checked
    /// here, not left to the library), and on the curve (CryptoKit checks that).
    static func publicKey(_ bytes: [UInt8]) throws(PairingRejection) -> P256.KeyAgreement.PublicKey {
        guard bytes.count == publicKeySize, bytes[0] == 0x04,
            isBelowFieldPrime(bytes[1..<33]), isBelowFieldPrime(bytes[33..<65])
        else { throw .point }
        do {
            return try P256.KeyAgreement.PublicKey(x963Representation: bytes)
        } catch {
            throw .point
        }
    }

    static func derive(
        privateKey: P256.KeyAgreement.PrivateKey,
        peerKey: P256.KeyAgreement.PublicKey,
        peerID: UUID,
        transcript messages: [Data]
    ) throws(PairingRejection) -> PairingResult {
        let transcript = Data(SHA256.hash(data: messages.reduce(Data(), +)))
        let secret: SharedSecret
        do {
            secret = try privateKey.sharedSecretFromKeyAgreement(with: peerKey)
        } catch {
            throw .point
        }
        let key = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: transcript, sharedInfo: keyInfo, outputByteCount: 32
        )
        let codeBytes = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: transcript, sharedInfo: codeInfo, outputByteCount: 8
        )
        let value = codeBytes.withUnsafeBytes { $0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        let digits = String(value % 1_000_000)
        return PairingResult(
            key: key,
            code: String(repeating: "0", count: 6 - digits.count) + digits,
            peerID: peerID,
            transcriptHash: [UInt8](transcript)
        )
    }

    /// Big-endian comparison of a 32-byte coordinate with p.
    static func isBelowFieldPrime(_ coordinate: ArraySlice<UInt8>) -> Bool {
        for (byte, prime) in zip(coordinate, fieldPrime) where byte != prime {
            return byte < prime
        }
        return false
    }

    static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
