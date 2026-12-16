import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Section numbers (§) in this module refer to docs/peer-lock.md.

/// Message types carried in byte 5 of a frame (spec §8.4).
public enum PeerMessageType: UInt8, Sendable, CaseIterable {
    /// Mac → agent: heartbeat or state change.
    case state = 0x01
    /// Agent → Mac: acknowledgement of an authenticated message.
    case ack = 0x02
    /// Mac → agent: proves both sides hold the same key after pairing.
    case pairConfirm = 0x03
}

/// Why a datagram was dropped. One counter per case on the receiving side (spec §8.6).
/// The raw values are the names used in `Tests/PeerLinkVectors/vectors.json`.
public enum PeerRejection: String, Error, Sendable, CaseIterable {
    /// Shorter than a header plus tag, or longer than ``PeerFrame/maxSize``.
    case size
    /// Does not start with `MBL1`.
    case magic
    /// Frame version is not ``PeerFrame/version``.
    case version
    /// `msg_type` is not one this side accepts.
    case unknownType = "unknown_type"
    /// `sender_id` is not a paired peer.
    case unknownSender = "unknown_sender"
    /// AES-GCM open failed: wrong key, or the header or ciphertext was changed.
    case auth
    /// Decrypted payload is not valid JSON for the message type, or `v` is unsupported.
    case schema
    /// Payload timestamp is outside the clock-skew window.
    case clockSkew = "clock_skew"
    /// Replay guard rejected `(session, seq)`.
    case replay
}

/// The wire format of one Peer Lock datagram (spec §8.2):
///
/// ```
/// offset  size  field
/// 0       4     magic       "MBL1"
/// 4       1     version     0x01
/// 5       1     msg_type
/// 6       16    sender_id
/// 22      12    nonce
/// 34      n     ciphertext  AES-256-GCM, AAD = bytes 0..<34
/// 34+n    16    tag
/// ```
public enum PeerFrame {
    public static let magic: [UInt8] = [0x4D, 0x42, 0x4C, 0x31]
    public static let version: UInt8 = 0x01
    public static let headerSize = 34
    public static let nonceSize = 12
    public static let tagSize = 16
    public static let maxSize = 512
    public static let minSize = headerSize + tagSize
    /// Largest JSON payload that still fits in one datagram.
    public static let maxPayloadSize = maxSize - minSize
    /// Size of a pairing key in bytes (AES-256).
    public static let keySize = 32

    /// The authenticated, unencrypted part of a frame.
    public struct Header: Equatable, Sendable {
        /// The raw `msg_type` byte; may be a type this side does not know.
        public let rawType: UInt8
        public let senderID: UUID
        public let nonce: [UInt8]

        public var type: PeerMessageType? { PeerMessageType(rawValue: rawType) }
    }

    public enum SealError: Error, Equatable {
        case payloadTooLarge(Int)
        case badKeySize(Int)
        case badNonceSize(Int)
    }

    /// Encrypts `payload` into a frame. `nonce` is for test vectors only: leave it out so a
    /// fresh random nonce is used for every message.
    public static func seal(
        type: PeerMessageType,
        senderID: UUID,
        payload: Data,
        key: SymmetricKey,
        nonce: [UInt8]? = nil
    ) throws -> Data {
        guard key.bitCount == keySize * 8 else { throw SealError.badKeySize(key.bitCount / 8) }
        guard payload.count <= maxPayloadSize else { throw SealError.payloadTooLarge(payload.count) }
        let nonceBytes = nonce ?? randomBytes(nonceSize)
        guard nonceBytes.count == nonceSize else { throw SealError.badNonceSize(nonceBytes.count) }

        var header = Data(magic)
        header.append(version)
        header.append(type.rawValue)
        header.append(contentsOf: uuidBytes(senderID))
        header.append(contentsOf: nonceBytes)

        let box = try AES.GCM.seal(
            payload,
            using: key,
            nonce: try AES.GCM.Nonce(data: nonceBytes),
            authenticating: header
        )
        var frame = header
        frame.append(box.ciphertext)
        frame.append(box.tag)
        return frame
    }

    /// Step 1 of §8.6: size, magic and version. Does not touch the key.
    public static func parseHeader(_ frame: Data) throws(PeerRejection) -> Header {
        let bytes = [UInt8](frame)
        guard bytes.count >= minSize, bytes.count <= maxSize else { throw .size }
        guard Array(bytes[0..<4]) == magic else { throw .magic }
        guard bytes[4] == version else { throw .version }
        return Header(
            rawType: bytes[5],
            senderID: uuid(from: Array(bytes[6..<22])),
            nonce: Array(bytes[22..<34])
        )
    }

    /// Step 3 of §8.6: authenticates header and ciphertext and returns the plaintext.
    /// Call ``parseHeader(_:)`` first; this repeats its checks so it is safe on its own.
    public static func open(_ frame: Data, key: SymmetricKey) throws(PeerRejection) -> Data {
        _ = try parseHeader(frame)
        let bytes = [UInt8](frame)
        let header = Data(bytes[0..<headerSize])
        let nonceBytes = bytes[22..<headerSize]
        let ciphertext = Data(bytes[headerSize..<(bytes.count - tagSize)])
        let tag = Data(bytes[(bytes.count - tagSize)...])
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonceBytes),
                ciphertext: ciphertext,
                tag: tag
            )
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw .auth
        }
    }

    // MARK: - Helpers

    static func uuidBytes(_ id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }

    static func uuid(from bytes: [UInt8]) -> UUID {
        precondition(bytes.count == 16)
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Bytes from the system CSPRNG (`SystemRandomNumberGenerator` is
    /// `arc4random_buf` on Apple platforms and `getrandom` on Linux).
    static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
}

extension PeerFrame {
    /// A new random 256-bit pairing key.
    public static func makeKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }
}
