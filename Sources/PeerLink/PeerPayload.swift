import Foundation

/// The state flags a Mac publishes (spec §6). Only `away` can make the agent lock.
public struct PeerFlags: Codable, Equatable, Sendable {
    /// MacBook Lock locked the Mac automatically, and the device has not come back yet.
    public var away: Bool
    /// The Mac is about to sleep. Informational: the agent never locks on it.
    public var sleeping: Bool
    /// Automatic locking is off on the Mac. Informational: while set, the Mac never sends `away`.
    public var disabled: Bool

    public init(away: Bool = false, sleeping: Bool = false, disabled: Bool = false) {
        self.away = away
        self.sleeping = sleeping
        self.disabled = disabled
    }

    enum CodingKeys: String, CodingKey {
        case away
        case sleeping
        case disabled
    }
}

/// Why a STATE message was sent (spec §8.3).
public enum PeerReason: String, Codable, Sendable, CaseIterable {
    case heartbeat
    case stateChange = "state_change"
    case lockNow = "lock_now"
    case sleeping
    case goodbye
    case test
    case pairConfirm = "pair_confirm"

    /// Reasons that always get an ACK, even past the 1/s ACK rate limit.
    public var alwaysAcknowledged: Bool {
        switch self {
        case .stateChange, .lockNow, .test, .pairConfirm: true
        case .heartbeat, .sleeping, .goodbye: false
        }
    }
}

/// Payload of STATE and PAIR_CONFIRM messages, Mac → agent.
public struct StatePayload: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    /// `v` on the wire.
    public var version: Int
    /// 64-bit random session id, 16 lowercase hex digits, new per app launch.
    public var session: String
    /// Strictly increasing within a session, starting at 1.
    public var seq: UInt64
    /// `ts` on the wire: sender wall clock, milliseconds since the Unix epoch.
    public var timestamp: Int64
    public var state: PeerFlags
    public var reason: PeerReason
    /// Increments every time `away` goes from false to true.
    public var episode: UInt32
    public var intervalMs: Int
    /// The Mac's computer name; only in PAIR_CONFIRM.
    public var peerName: String?

    public init(
        session: String,
        seq: UInt64,
        timestamp: Int64,
        state: PeerFlags,
        reason: PeerReason,
        episode: UInt32,
        intervalMs: Int,
        peerName: String? = nil
    ) {
        self.version = Self.schemaVersion
        self.session = session
        self.seq = seq
        self.timestamp = timestamp
        self.state = state
        self.reason = reason
        self.episode = episode
        self.intervalMs = intervalMs
        self.peerName = peerName
    }

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case timestamp = "ts"
        case session, seq, state, reason, episode
        case intervalMs = "interval_ms"
        case peerName = "peer_name"
    }

    /// Checks beyond what `Codable` enforces. `type` is the frame's message type: PAIR_CONFIRM
    /// frames must carry `reason: pair_confirm` and STATE frames must not.
    public func isValid(for type: PeerMessageType) -> Bool {
        guard version == Self.schemaVersion,
            PeerSession.isValid(session),
            seq >= 1,
            timestamp >= 0,
            PeerTiming.heartbeatIntervalRangeMs.contains(intervalMs)
        else { return false }
        switch type {
        case .state:
            return reason != .pairConfirm && peerName == nil
        case .pairConfirm:
            guard reason == .pairConfirm, let peerName else { return false }
            return !peerName.isEmpty && peerName.utf8.count <= 64
        case .ack:
            return false
        }
    }
}

/// The agent's view of its own PC, reported in every ACK.
public struct PCStatus: Codable, Equatable, Sendable {
    public var locked: Bool
    public var lastLockReason: String?
    /// While the PC's user has paused locking from the agent's tray menu: the end of the pause,
    /// in milliseconds since the Unix epoch. Left out when not paused (spec §10.1).
    public var pausedUntil: Int64?
    public var agentVersion: String

    public init(locked: Bool, lastLockReason: String? = nil, pausedUntil: Int64? = nil, agentVersion: String) {
        self.locked = locked
        self.lastLockReason = lastLockReason
        self.pausedUntil = pausedUntil
        self.agentVersion = agentVersion
    }

    enum CodingKeys: String, CodingKey {
        case locked
        case lastLockReason = "last_lock_reason"
        case pausedUntil = "paused_until"
        case agentVersion = "agent_version"
    }

    /// Whether the PC's pause is still running at `nowMs`. A value in the past means not paused.
    public func isPaused(nowMs: Int64) -> Bool {
        guard let pausedUntil else { return false }
        return pausedUntil > nowMs
    }
}

/// Payload of ACK messages, agent → Mac.
public struct AckPayload: Codable, Equatable, Sendable {
    /// `v` on the wire.
    public var version: Int
    public var ackSession: String
    public var ackSeq: UInt64
    /// `ts` on the wire.
    public var timestamp: Int64
    /// `pc` on the wire.
    public var pcStatus: PCStatus

    public init(ackSession: String, ackSeq: UInt64, timestamp: Int64, pcStatus: PCStatus) {
        self.version = StatePayload.schemaVersion
        self.ackSession = ackSession
        self.ackSeq = ackSeq
        self.timestamp = timestamp
        self.pcStatus = pcStatus
    }

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case ackSession = "ack_session"
        case ackSeq = "ack_seq"
        case timestamp = "ts"
        case pcStatus = "pc"
    }

    public var isValid: Bool {
        version == StatePayload.schemaVersion && PeerSession.isValid(ackSession) && ackSeq >= 1 && timestamp >= 0
            && (pcStatus.pausedUntil ?? 1) > 0
    }
}

/// Session id helpers.
public enum PeerSession {
    /// A new random session id: 64 bits from the system CSPRNG as 16 lowercase hex digits.
    public static func make() -> String {
        PeerFrame.randomBytes(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func isValid(_ session: String) -> Bool {
        session.utf8.count == 16 && session.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// JSON coding shared by both directions. Sorted keys make the output deterministic.
public enum PeerJSON {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }
}
