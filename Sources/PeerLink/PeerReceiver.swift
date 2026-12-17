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

    /// The one message type this receiver opens: `.state` for the paired Mac with the stored key,
    /// `.pairConfirm` for a pairing in progress with the pending key. The key is chosen by type,
    /// never by trying several (§8.6 step 2), because the Mac's `sender_id` is the same across
    /// re-pairing.
    public let accepts: PeerMessageType
    public let senderID: UUID
    public let skewWindowMs: Int64
    private let key: SymmetricKey
    private var guardState: ReplayGuard
    /// Rejections per class, for the status window.
    public private(set) var counters: [PeerRejection: Int] = [:]

    public init(
        accepts: PeerMessageType = .state,
        senderID: UUID,
        key: SymmetricKey,
        skewWindowMs: Int64 = PeerTiming.defaultSkewWindowMs
    ) {
        precondition(accepts == .state || accepts == .pairConfirm)
        self.accepts = accepts
        self.senderID = senderID
        self.key = key
        self.skewWindowMs = skewWindowMs
        self.guardState = ReplayGuard(skewWindowMs: skewWindowMs)
    }

    /// The receiver for the newly paired Mac once a pairing completes: same key, and the replay
    /// guard that accepted PAIR_CONFIRM carries over (§8.7).
    public func promotedToState() -> PeerReceiver {
        var next = PeerReceiver(accepts: .state, senderID: senderID, key: key, skewWindowMs: skewWindowMs)
        next.guardState = guardState
        return next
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
        // 1. Size, magic, version, and the one type this receiver accepts.
        let header = try PeerFrame.parseHeader(datagram)
        guard header.type == accepts else { throw .unknownType }
        // 2. Known sender.
        guard header.senderID == senderID else { throw .unknownSender }
        // 3. Authenticate and decrypt.
        let plaintext = try PeerFrame.open(datagram, key: key)
        // 4. Schema.
        guard let payload = PeerJSON.decode(StatePayload.self, from: plaintext),
            payload.isValid(for: accepts)
        else { throw .schema }
        // 5 + 6. Clock skew, then replay.
        try guardState.accept(
            session: payload.session, seq: payload.seq, timestamp: payload.timestamp, nowMs: nowMs
        )
        return Accepted(senderID: header.senderID, type: accepts, payload: payload)
    }
}
