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
        var receiver = PeerReceiver(skewWindowMs: file.skewWindowMs)
        let sender = try XCTUnwrap(UUID(uuidString: file.senderId))
        receiver.pair(senderID: sender, key: SymmetricKey(data: hex(file.keyHex)))
        for vector in file.frames where vector.direction == "to_agent" {
            let result: String
            do {
                _ = try receiver.receive(Data(hex(vector.frameHex)), nowMs: file.nowMs)
                result = "accept"
            } catch {
                result = error.rawValue
            }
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

    func testPairingVectors() throws {
        let file = try Self.loadVectors()
        for vector in file.pairing {
            let code = PairingCode(
                senderID: try XCTUnwrap(UUID(uuidString: vector.senderId)),
                key: hex(vector.keyHex)
            )
            XCTAssertEqual(code.string, vector.code)
            XCTAssertEqual(try PairingCode(parsing: vector.code), code)
        }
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
    var pairing: [PairingVector]
}

struct FrameVector: Codable {
    var name: String
    /// `to_agent`: deliver to one receiver in file order. `to_mac`: an ACK.
    var direction: String
    var frameHex: String
    /// `accept` or a ``PeerRejection`` raw value.
    var expect: String
    /// Set when the frame is a plain `seal` of these inputs, so encoders can check their output.
    var msgType: UInt8?
    var senderId: String?
    var nonceHex: String?
    var payload: String?
}

struct PairingVector: Codable {
    var senderId: String
    var keyHex: String
    var code: String
}
