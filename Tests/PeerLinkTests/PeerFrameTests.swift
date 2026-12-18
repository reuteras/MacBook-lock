import Foundation
import XCTest
@testable import PeerLink
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

final class PeerFrameTests: XCTestCase {
    private let key = PeerFrame.makeKey()
    private let sender = UUID()

    func testRoundTrip() throws {
        let payload = Data(#"{"hello":"world"}"#.utf8)
        let frame = try PeerFrame.seal(type: .state, senderID: sender, payload: payload, key: key)
        XCTAssertEqual(frame.count, PeerFrame.minSize + payload.count)
        let header = try PeerFrame.parseHeader(frame)
        XCTAssertEqual(header.type, .state)
        XCTAssertEqual(header.senderID, sender)
        XCTAssertEqual(try PeerFrame.open(frame, key: key), payload)
    }

    func testNonceIsFreshPerMessage() throws {
        let payload = Data("x".utf8)
        let first = try PeerFrame.seal(type: .state, senderID: sender, payload: payload, key: key)
        let second = try PeerFrame.seal(type: .state, senderID: sender, payload: payload, key: key)
        XCTAssertNotEqual(try PeerFrame.parseHeader(first).nonce, try PeerFrame.parseHeader(second).nonce)
    }

    func testWrongKeyFails() throws {
        let frame = try PeerFrame.seal(type: .state, senderID: sender, payload: Data("x".utf8), key: key)
        XCTAssertThrowsError(try PeerFrame.open(frame, key: PeerFrame.makeKey())) {
            XCTAssertEqual($0 as? PeerRejection, .auth)
        }
    }

    func testEveryHeaderByteIsAuthenticated() throws {
        // Bytes 0...5 fail earlier checks; flip the rest and expect an authentication failure.
        let frame = [UInt8](try PeerFrame.seal(type: .state, senderID: sender, payload: Data("x".utf8), key: key))
        for index in 6..<frame.count {
            var tampered = frame
            tampered[index] ^= 0x01
            XCTAssertThrowsError(try PeerFrame.open(Data(tampered), key: key), "byte \(index)")
        }
    }

    func testSizeLimits() throws {
        let largest = Data(repeating: 0x20, count: PeerFrame.maxPayloadSize)
        let frame = try PeerFrame.seal(type: .state, senderID: sender, payload: largest, key: key)
        XCTAssertEqual(frame.count, PeerFrame.maxSize)
        XCTAssertNoThrow(try PeerFrame.open(frame, key: key))
        XCTAssertThrowsError(
            try PeerFrame.seal(type: .state, senderID: sender, payload: largest + Data([0x20]), key: key)
        )
    }

    func testRejectsWrongKeySizeAndNonceSize() {
        XCTAssertThrowsError(try PeerFrame.seal(
            type: .state, senderID: sender, payload: Data(), key: SymmetricKey(size: .bits128)
        ))
        XCTAssertThrowsError(try PeerFrame.seal(
            type: .state, senderID: sender, payload: Data(), key: key, nonce: [1, 2, 3]
        ))
    }

    func testUUIDBytesRoundTrip() throws {
        let id = UUID()
        XCTAssertEqual(PeerFrame.uuid(from: PeerFrame.uuidBytes(id)), id)
        let fixed = try XCTUnwrap(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF"))
        XCTAssertEqual(PeerFrame.uuidBytes(fixed), hex("00112233445566778899aabbccddeeff"))
    }

    /// A cheap stand-in for the fuzz target (spec §13.3): random and mutated datagrams must be
    /// rejected without crashing, and never accepted.
    func testRandomInputIsRejected() throws {
        var receiver = PeerReceiver(senderID: sender, key: key)
        var machine = PeerStateMachine()
        let now: Int64 = 1_765_894_125_000
        let valid = [UInt8](try PeerFrame.seal(
            type: .state, senderID: sender,
            payload: try PeerJSON.encode(machine.nextPayload(reason: .heartbeat, nowMs: now)), key: key
        ))
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            var bytes: [UInt8]
            if Bool.random(using: &generator) {
                bytes = (0..<Int.random(in: 0...600, using: &generator)).map { _ in UInt8.random(in: 0...255) }
            } else {
                bytes = valid
                for _ in 0..<Int.random(in: 1...4, using: &generator) {
                    bytes[Int.random(in: 0..<bytes.count, using: &generator)] ^= UInt8.random(in: 1...255)
                }
            }
            // Two changes to the same byte can cancel out and give back the valid frame,
            // which must be accepted: skip those.
            if bytes == valid { continue }
            XCTAssertThrowsError(try receiver.receive(Data(bytes), nowMs: now))
        }
        XCTAssertNoThrow(try receiver.receive(Data(valid), nowMs: now))
    }

    /// Every byte of a frame is authenticated: any other value at any position is rejected.
    func testEveryChangedByteIsRejected() throws {
        var receiver = PeerReceiver(senderID: sender, key: key)
        var machine = PeerStateMachine()
        let now: Int64 = 1_765_894_125_000
        let valid = [UInt8](try PeerFrame.seal(
            type: .state, senderID: sender,
            payload: try PeerJSON.encode(machine.nextPayload(reason: .heartbeat, nowMs: now)), key: key
        ))
        for index in valid.indices {
            for change in UInt8(1)...UInt8(255) {
                var bytes = valid
                bytes[index] ^= change
                XCTAssertThrowsError(
                    try receiver.receive(Data(bytes), nowMs: now), "byte \(index) changed by \(change)"
                )
            }
        }
        XCTAssertNoThrow(try receiver.receive(Data(valid), nowMs: now))
    }
}
