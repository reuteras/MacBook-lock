import Foundation
@testable import PeerLink
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Builds `vectors.json`. Everything is fixed (key, ids, nonces, timestamps), so the output is
/// byte-for-byte reproducible.
enum VectorGenerator {
    static let keyHex = (0..<32).map { String(format: "%02x", $0) }.joined()
    static let senderID = "8F2C1A4E-5B3D-4C6E-9A7F-0B1C2D3E4F50"
    static let agentID = "1D7E0C33-2A90-4B5F-8E61-C4A2F0B9D817"
    static let strangerID = "00000000-0000-4000-8000-000000000001"
    static let nowMs: Int64 = 1_765_894_125_000
    static let sessionA = "b3f1c2d4e5a6f708"
    static let sessionB = "0a1b2c3d4e5f6071"

    // swiftlint:disable:next function_body_length
    static func make() throws -> VectorFile {
        let key = SymmetricKey(data: hex(keyHex))
        var frames: [FrameVector] = []
        var nonceCounter: UInt8 = 0

        func nonce() -> [UInt8] {
            nonceCounter += 1
            return [UInt8](repeating: nonceCounter, count: 12)
        }

        /// A plain seal; recorded with its inputs so encoders can check their bytes.
        @discardableResult
        func sealed(
            _ name: String, expect: String, type: PeerMessageType = .state, sender: String = senderID,
            payload: String, direction: String = "to_agent", receiver: String = "state",
            key sealKey: SymmetricKey? = nil
        ) throws -> Data {
            let nonceBytes = nonce()
            let frame = try PeerFrame.seal(
                type: type, senderID: UUID(uuidString: sender)!, // swiftlint:disable:this force_unwrapping
                payload: Data(payload.utf8), key: sealKey ?? key, nonce: nonceBytes
            )
            let plain = sealKey == nil
            frames.append(FrameVector(
                name: name, direction: direction, receiver: direction == "to_agent" ? receiver : nil,
                frameHex: frame.hexString, expect: expect,
                msgType: plain ? type.rawValue : nil, senderId: plain ? sender : nil,
                nonceHex: plain ? nonceBytes.hexString : nil, payload: plain ? payload : nil
            ))
            return frame
        }

        /// A frame derived from another by changing bytes; no encoder inputs recorded.
        func raw(_ name: String, expect: String, receiver: String = "state", _ bytes: [UInt8]) {
            frames.append(FrameVector(
                name: name, direction: "to_agent", receiver: receiver, frameHex: bytes.hexString, expect: expect
            ))
        }

        let first = try sealed(
            "heartbeat seq 1 establishes session A", expect: "accept",
            payload: state(sessionA, seq: 1, ts: nowMs - 1_500, reason: "heartbeat")
        )
        let second = try sealed(
            "state_change seq 2 (away, episode 1)", expect: "accept",
            payload: state(sessionA, seq: 2, ts: nowMs - 1_000, reason: "state_change", away: true, episode: 1)
        )
        raw("exact replay of seq 1", expect: "replay", [UInt8](first))
        try sealed(
            "seq 2 again with a fresh nonce", expect: "replay",
            payload: state(sessionA, seq: 2, ts: nowMs - 900, reason: "heartbeat", away: true, episode: 1)
        )
        try sealed(
            "ts 60 s in the past", expect: "clock_skew",
            payload: state(sessionA, seq: 3, ts: nowMs - 60_000, reason: "heartbeat")
        )
        try sealed(
            "ts 31 s in the future", expect: "clock_skew",
            payload: state(sessionA, seq: 3, ts: nowMs + 31_000, reason: "heartbeat")
        )
        let confirm = try sealed(
            "pair_confirm seq 3 to the pairing receiver", expect: "accept", type: .pairConfirm,
            payload: state(sessionA, seq: 3, ts: nowMs - 800, reason: "pair_confirm", peerName: "Test MacBook"),
            receiver: "pair_confirm"
        )
        raw("PAIR_CONFIRM to the paired receiver", expect: "unknown_type", [UInt8](confirm))
        raw("STATE to the pairing receiver", expect: "unknown_type", receiver: "pair_confirm", [UInt8](second))
        try sealed(
            "STATE frame with reason pair_confirm", expect: "schema",
            payload: state(sessionA, seq: 4, ts: nowMs - 700, reason: "pair_confirm", peerName: "x")
        )
        try sealed(
            "PAIR_CONFIRM frame without peer_name", expect: "schema", type: .pairConfirm,
            payload: state(sessionA, seq: 4, ts: nowMs - 700, reason: "pair_confirm"), receiver: "pair_confirm"
        )
        try sealed("payload is not JSON", expect: "schema", payload: "not json")
        try sealed(
            "payload v = 2", expect: "schema",
            payload: state(sessionA, seq: 4, ts: nowMs - 700, reason: "heartbeat").replacingOccurrences(
                of: "\"v\":1", with: "\"v\":2")
        )
        try sealed(
            "unknown reason", expect: "schema",
            payload: state(sessionA, seq: 4, ts: nowMs - 700, reason: "unlock")
        )
        try sealed(
            "session id not 16 hex digits", expect: "schema",
            payload: state("B3F1C2D4E5A6F708", seq: 4, ts: nowMs - 700, reason: "heartbeat")
        )

        var flipped = [UInt8](second)
        flipped[PeerFrame.headerSize] ^= 0x01
        raw("ciphertext bit flipped", expect: "auth", flipped)
        flipped = [UInt8](second)
        flipped[flipped.count - 1] ^= 0x80
        raw("tag bit flipped", expect: "auth", flipped)
        flipped = [UInt8](second)
        flipped[22] ^= 0x01
        raw("nonce (AAD) bit flipped", expect: "auth", flipped)
        try sealed(
            "sealed with another key", expect: "auth",
            payload: state(sessionA, seq: 4, ts: nowMs - 700, reason: "heartbeat"),
            key: SymmetricKey(data: [UInt8](repeating: 0xAA, count: 32))
        )
        try sealed(
            "unknown sender_id", expect: "unknown_sender", sender: strangerID,
            payload: state(sessionA, seq: 4, ts: nowMs - 700, reason: "heartbeat")
        )
        flipped = [UInt8](second)
        flipped[6] ^= 0x01
        raw("sender_id bit flipped", expect: "unknown_sender", flipped)

        var header = [UInt8](second)
        header[0] = 0x4E
        raw("bad magic", expect: "magic", header)
        header = [UInt8](second)
        header[4] = 0x02
        raw("version 2", expect: "version", header)
        header = [UInt8](second)
        header[5] = 0x02
        raw("ACK type sent to an agent", expect: "unknown_type", header)
        header = [UInt8](second)
        header[5] = 0x7F
        raw("unknown msg_type", expect: "unknown_type", header)
        raw("truncated to 49 bytes", expect: "size", Array([UInt8](second).prefix(PeerFrame.minSize - 1)))
        raw("empty datagram", expect: "size", [])
        raw("513 bytes", expect: "size", [UInt8](second) + [UInt8](repeating: 0, count: 513 - second.count))

        try sealed(
            "new session B (Mac app restarted)", expect: "accept",
            payload: state(sessionB, seq: 1, ts: nowMs - 500, reason: "heartbeat")
        )
        try sealed(
            "session A again, older than session B", expect: "replay",
            payload: state(sessionA, seq: 10, ts: nowMs - 600, reason: "heartbeat", away: true, episode: 1)
        )
        try sealed(
            "session B seq 2, every flag set", expect: "accept",
            payload: state(
                sessionB, seq: 2, ts: nowMs, reason: "lock_now",
                away: true, sleeping: true, disabled: true, episode: 4_294_967_295
            )
        )
        try sealed(
            "session B seq 3, padded to the minimum size (receivers ignore pad)", expect: "accept",
            payload: try utf8(StatePayload(
                session: sessionB, seq: 3, timestamp: nowMs, state: PeerFlags(), reason: .heartbeat,
                episode: 4_294_967_295, intervalMs: 5_000
            ).encodedPadded())
        )
        try sealed(
            "ACK from agent", expect: "accept", type: .ack, sender: agentID,
            payload: #"{"v":1,"ack_session":"0a1b2c3d4e5f6071","ack_seq":2,"ts":1765894125014,"#
                + #""pc":{"locked":true,"last_lock_reason":"lock_now","agent_version":"1.0.0"}}"#,
            direction: "to_mac"
        )
        try sealed(
            "ACK from a paused agent", expect: "accept", type: .ack, sender: agentID,
            payload: #"{"v":1,"ack_session":"0a1b2c3d4e5f6071","ack_seq":2,"ts":1765894125020,"#
                + #""pc":{"locked":false,"last_lock_reason":"away","paused_until":1765897725020,"#
                + #""agent_version":"1.0.0"}}"#,
            direction: "to_mac"
        )
        try sealed(
            "ACK with a lock result: locked, for the lock_now at session B seq 2", expect: "accept",
            type: .ack, sender: agentID,
            payload: #"{"v":1,"ack_session":"0a1b2c3d4e5f6071","ack_seq":3,"ts":1765894125030,"#
                + #""pc":{"locked":true,"lock":"locked","lock_req":{"session":"0a1b2c3d4e5f6071","seq":2},"#
                + #""last_lock_reason":"lock_now","agent_version":"1.0.0"}}"#,
            direction: "to_mac"
        )
        try sealed(
            "ACK with a lock result: failed, for the lock_now at session B seq 2", expect: "accept",
            type: .ack, sender: agentID,
            payload: #"{"v":1,"ack_session":"0a1b2c3d4e5f6071","ack_seq":3,"ts":1765894125040,"#
                + #""pc":{"locked":false,"lock":"failed","lock_req":{"session":"0a1b2c3d4e5f6071","seq":2},"#
                + #""last_lock_reason":"lock_now","agent_version":"1.0.0"}}"#,
            direction: "to_mac"
        )

        return VectorFile(
            description: [
                "Peer Lock test vectors, see docs/peer-lock.md section 14.",
                "Generated by Tests/PeerLinkTests/VectorGenerator.swift; do not edit by hand.",
                "AES-256-GCM key = key_hex. The Mac's sender_id is sender_id; the agent is paired with only that Mac.",
                "Frames: two fresh receivers for that Mac and key, clock now_ms: 'state' (paired, accepts STATE)",
                "and 'pair_confirm' (pairing in progress, accepts PAIR_CONFIRM). Deliver the to_agent frames in",
                "file order, each to the receiver it names. expect is 'accept' or the first failing check of 8.6.",
                "Frames with msg_type/sender_id/nonce_hex/payload must encode to exactly frame_hex.",
                "Handshake: section 9. Fixed ephemeral keys and nonces give exactly these messages, key and code.",
                "Handshake rejects: give 'messages' in order to one fresh side built from the handshake inputs.",
                "Agent: a message whose byte 5 is 0x12 goes to the PAIR_REVEAL step, any other to PAIR_HELLO.",
                "Mac: it has sent hello_hex; every message goes to the PAIR_KEY step.",
                "All but the last message must be accepted; the last gives expect ('accept' or a rejection).",
                "Budget (13.3): smallest_state is the smallest STATE plaintext the Mac sends (padded to",
                "min_state_plaintext_bytes); largest_ack is the largest ACK plaintext allowed (every field at its",
                "longest, agent_version max_agent_version_length characters). largest_ack must not exceed",
                "smallest_state, and an agent's own largest ACK must not exceed min_state_plaintext_bytes."
            ],
            keyHex: keyHex,
            senderId: senderID,
            nowMs: nowMs,
            skewWindowMs: PeerTiming.defaultSkewWindowMs,
            frames: frames,
            handshake: try HandshakeVectors.make(),
            handshakeRejects: try HandshakeVectors.rejects(),
            budget: try budget()
        )
    }

    /// The size rule of spec §13.3, with the two payloads at its edges.
    static func budget() throws -> BudgetVector {
        let smallest = try StatePayload(
            session: sessionB, seq: 1, timestamp: nowMs, state: PeerFlags(), reason: .goodbye,
            episode: 0, intervalMs: PeerTiming.heartbeatIntervalRangeMs.lowerBound
        ).encodedPadded()
        let largest = try PeerJSON.encode(AckPayload.largest)
        return BudgetVector(
            minStatePlaintextBytes: StatePayload.minPlaintextSize,
            maxAgentVersionLength: AckPayload.maxAgentVersionLength,
            smallestState: try utf8(smallest),
            smallestStateBytes: smallest.count,
            largestAck: try utf8(largest),
            largestAckBytes: largest.count
        )
    }

    static func state(
        _ session: String, seq: UInt64, ts timestamp: Int64, reason: String,
        away: Bool = false, sleeping: Bool = false, disabled: Bool = false,
        episode: UInt32 = 0, peerName: String? = nil
    ) -> String {
        var json = #"{"v":1,"session":"\#(session)","seq":\#(seq),"ts":\#(timestamp),"#
            + #""state":{"away":\#(away),"sleeping":\#(sleeping),"disabled":\#(disabled)},"#
            + #""reason":"\#(reason)","episode":\#(episode),"interval_ms":5000"#
        if let peerName {
            json += #","peer_name":"\#(peerName)""#
        }
        return json + "}"
    }
}

struct NotUTF8Error: Error {}

/// The payload as text; JSON from `PeerJSON` is always UTF-8.
func utf8(_ data: Data) throws -> String {
    guard let text = String(bytes: data, encoding: .utf8) else { throw NotUTF8Error() }
    return text
}

// MARK: - Hex helpers

func hex(_ string: String) -> [UInt8] {
    var bytes: [UInt8] = []
    var index = string.startIndex
    while index < string.endIndex {
        let next = string.index(index, offsetBy: 2)
        bytes.append(UInt8(string[index..<next], radix: 16)!) // swiftlint:disable:this force_unwrapping
        index = next
    }
    return bytes
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
