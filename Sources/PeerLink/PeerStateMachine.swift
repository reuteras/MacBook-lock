import Foundation

/// Mac side: turns detector and OS events into the published flags, the episode counter and the
/// sequence of STATE payloads (spec §6, §7). Pure logic: the app owns the timers and sockets.
///
/// Every payload gets its own `seq`, including each copy of a state-change burst, so the agent's
/// replay guard never counts a retransmission as a replay. The agent's lock policy is idempotent,
/// so receiving more than one copy is harmless.
public struct PeerStateMachine: Sendable {
    public enum Event: Equatable, Sendable {
        /// `true` when MacBook Lock's automatic lock fires, before the Mac locks; `false` when
        /// the device is near again (spec §6).
        case away(Bool)
        /// `NSWorkspace.willSleepNotification`.
        case willSleep
        /// `NSWorkspace.didWakeNotification`.
        case didWake
        /// Automatic locking is off: not enabled, no device, paused, override, measuring.
        case disabled(Bool)
    }

    public let session: String
    public let intervalMs: Int
    public private(set) var flags = PeerFlags()
    public private(set) var episode: UInt32 = 0
    public private(set) var seq: UInt64 = 0

    public init(session: String = PeerSession.make(), intervalMs: Int = PeerTiming.defaultHeartbeatIntervalMs) {
        precondition(PeerSession.isValid(session))
        self.session = session
        self.intervalMs = min(
            max(intervalMs, PeerTiming.heartbeatIntervalRangeMs.lowerBound),
            PeerTiming.heartbeatIntervalRangeMs.upperBound
        )
    }

    /// Applies an event. Returns the reason to send a burst with (copies at
    /// ``PeerTiming/burstOffsetsMs``), or nil when nothing changed.
    public mutating func handle(_ event: Event) -> PeerReason? {
        let before = flags
        switch event {
        case .away(let away):
            if away && !flags.away {
                episode &+= 1
            }
            flags.away = away
        case .willSleep:
            flags.sleeping = true
            // Always send: heartbeats are about to stop.
            return .sleeping
        case .didWake:
            flags.sleeping = false
            // Always send: the agent has heard nothing while the Mac slept.
            return .stateChange
        case .disabled(let disabled):
            flags.disabled = disabled
        }
        return flags == before ? nil : .stateChange
    }

    /// The next payload to send. Call once per datagram: each call takes a new `seq`.
    public mutating func nextPayload(reason: PeerReason, nowMs: Int64, peerName: String? = nil) -> StatePayload {
        seq += 1
        return StatePayload(
            session: session,
            seq: seq,
            timestamp: nowMs,
            state: flags,
            reason: reason,
            episode: episode,
            intervalMs: intervalMs,
            peerName: reason == .pairConfirm ? peerName : nil
        )
    }
}
