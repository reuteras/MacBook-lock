import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Agent side: validates an incoming datagram in the order of spec §8.6 and stops at the first
/// failure. Nothing that fails here may produce a reply.
///
/// This is the reference for the Windows agent, and what `vectors.json` is checked against.
public struct PeerReceiver: Sendable {
    public struct Accepted: Equatable, Sendable {
        public let senderID: UUID
        public let type: PeerMessageType
        public let payload: StatePayload
    }

    private struct Peer: Sendable {
        let key: SymmetricKey
        var guardState: ReplayGuard
    }

    public let skewWindowMs: Int64
    private var peers: [UUID: Peer] = [:]
    /// Rejections per class, for the status window.
    public private(set) var counters: [PeerRejection: Int] = [:]

    public init(skewWindowMs: Int64 = PeerTiming.defaultSkewWindowMs) {
        self.skewWindowMs = skewWindowMs
    }

    public var isEmpty: Bool { peers.isEmpty }

    /// Adds or replaces a paired Mac. Replacing resets its replay state.
    public mutating func pair(senderID: UUID, key: SymmetricKey) {
        peers[senderID] = Peer(key: key, guardState: ReplayGuard(skewWindowMs: skewWindowMs))
    }

    public mutating func unpair(senderID: UUID) {
        peers[senderID] = nil
    }

    /// Runs the validation steps; counts and rethrows the first failure.
    public mutating func receive(_ datagram: Data, nowMs: Int64) throws(PeerRejection) -> Accepted {
        do {
            return try validate(datagram, nowMs: nowMs)
        } catch {
            counters[error, default: 0] += 1
            throw error
        }
    }

    private mutating func validate(_ datagram: Data, nowMs: Int64) throws(PeerRejection) -> Accepted {
        // 1. Size, magic, version. An agent accepts only Mac → agent types.
        let header = try PeerFrame.parseHeader(datagram)
        guard let type = header.type, type == .state || type == .pairConfirm else { throw .unknownType }
        // 2. Known sender.
        guard var peer = peers[header.senderID] else { throw .unknownSender }
        // 3. Authenticate and decrypt.
        let plaintext = try PeerFrame.open(datagram, key: peer.key)
        // 4. Schema.
        guard let payload = PeerJSON.decode(StatePayload.self, from: plaintext),
              payload.isValid(for: type)
        else { throw .schema }
        // 5 + 6. Clock skew, then replay.
        try peer.guardState.accept(
            session: payload.session, seq: payload.seq, timestamp: payload.timestamp, nowMs: nowMs
        )
        peers[header.senderID] = peer
        return Accepted(senderID: header.senderID, type: type, payload: payload)
    }
}
