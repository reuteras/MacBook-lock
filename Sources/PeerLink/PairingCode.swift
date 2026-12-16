import Foundation

/// The pairing string a user copies from the Mac to the agent (spec §9.2):
/// `mbl1:` + Base32(sender_id ‖ key ‖ crc16), in groups of four characters.
///
/// 16 + 32 + 2 = 50 bytes, which is exactly 80 Base32 characters (no padding), shown as
/// 20 groups: `mbl1:ABCD-EFGH-…`. The CRC catches typing mistakes; it is not a security check.
public struct PairingCode: Equatable, Sendable {
    public static let prefix = "mbl1:"
    static let payloadSize = 16 + PeerFrame.keySize
    /// Base32 characters for payload + CRC: (48 + 2) × 8 / 5.
    static let encodedLength = 80

    public let senderID: UUID
    /// The raw 32-byte key. Store it in the Keychain or DPAPI and drop this value.
    public let key: [UInt8]

    public init(senderID: UUID, key: [UInt8]) {
        precondition(key.count == PeerFrame.keySize)
        self.senderID = senderID
        self.key = key
    }

    public enum DecodeError: Error, Equatable {
        case missingPrefix
        case badCharacter
        case badLength
        case checksumMismatch
    }

    /// The string shown to the user.
    public var string: String {
        var bytes = PeerFrame.uuidBytes(senderID) + key
        let crc = Self.crc16(bytes)
        bytes.append(UInt8(crc >> 8))
        bytes.append(UInt8(crc & 0xFF))
        let encoded = Base32.encode(bytes)
        var groups: [Substring] = []
        var index = encoded.startIndex
        while index < encoded.endIndex {
            let end = encoded.index(index, offsetBy: 4, limitedBy: encoded.endIndex) ?? encoded.endIndex
            groups.append(encoded[index..<end])
            index = end
        }
        return Self.prefix + groups.joined(separator: "-")
    }

    /// Parses a pasted string. Case, spaces, line breaks and dashes are ignored.
    public init(parsing input: String) throws(DecodeError) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(Self.prefix) else { throw .missingPrefix }
        let body = trimmed.dropFirst(Self.prefix.count)
            .filter { !$0.isWhitespace && $0 != "-" }
            .uppercased()
        // 50 bytes are exactly 80 characters; checking first keeps the error message accurate.
        guard body.count == Self.encodedLength else { throw .badLength }
        guard let bytes = Base32.decode(body), bytes.count == Self.payloadSize + 2 else { throw .badCharacter }
        let payload = Array(bytes[0..<Self.payloadSize])
        let crc = UInt16(bytes[Self.payloadSize]) << 8 | UInt16(bytes[Self.payloadSize + 1])
        guard crc == Self.crc16(payload) else { throw .checksumMismatch }
        self.init(senderID: PeerFrame.uuid(from: Array(payload[0..<16])), key: Array(payload[16...]))
    }

    /// CRC-16/CCITT-FALSE: polynomial 0x1021, initial value 0xFFFF, no reflection, no final XOR.
    /// Check value: `crc16("123456789") == 0x29B1`.
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

/// RFC 4648 Base32, upper case, without padding. Small enough to not need a dependency.
enum Base32 {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    static func encode(_ bytes: [UInt8]) -> String {
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 0x1F)])
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 0x1F)])
        }
        // Every byte is from the ASCII alphabet above.
        return String(output.map { Character(Unicode.Scalar($0)) })
    }

    /// Returns nil on any character outside the alphabet, or on non-zero trailing bits.
    static func decode(_ string: String) -> [UInt8]? {
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for character in string.utf8 {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        guard bits < 5, buffer & ((1 << UInt32(bits)) - 1) == 0 else { return nil }
        return output
    }
}
