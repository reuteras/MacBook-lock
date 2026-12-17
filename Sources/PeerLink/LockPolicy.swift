import Foundation

/// Why the agent locked its PC. The raw value is sent as `pc.last_lock_reason` in ACKs.
public enum LockReason: String, Codable, Sendable {
    /// MacBook Lock locked the Mac automatically (a new `away` episode).
    case away
    /// Lock Now in MacBook Lock's menu.
    case lockNow = "lock_now"
}

/// Agent side: decides when to lock, for the one paired Mac (spec §10). Pure logic: feed it
/// payloads that passed ``PeerReceiver``. The caller locks only if the PC is not already
/// locked; the policy consumes the trigger either way.
///
/// The PC locks only when MacBook Lock locked the Mac: on a new `away` episode or `lock_now`.
/// `sleeping`, `disabled`, `goodbye` and silence never lock (spec §6, G2). There are no options:
/// locking is always on once paired (G3).
///
/// Baseline: the first accepted message after the agent starts only records state. An `away`
/// episode already in progress then does not lock, so restarting the agent (or logging on)
/// never causes a spurious lock (spec §15, scenario 9).
public struct LockPolicy: Sendable {
    private var hasBaseline = false
    private var consumedEpisode: (session: String, episode: UInt32)?

    public init() {}

    /// Handles an accepted STATE message. Returns a reason when the PC should lock now.
    public mutating func receive(_ payload: StatePayload) -> LockReason? {
        switch payload.reason {
        case .lockNow:
            hasBaseline = true
            consumeEpisodeIfAway(payload)
            return .lockNow
        case .test, .pairConfirm:
            return nil
        case .heartbeat, .stateChange, .sleeping, .goodbye:
            break
        }

        guard hasBaseline else {
            hasBaseline = true
            consumeEpisodeIfAway(payload)
            return nil
        }
        // `disabled` with `away` cannot come from a correct Mac (it never sets `away` while
        // automatic locking is off); refuse it anyway, so the episode still counts once it clears.
        guard payload.state.away, !payload.state.disabled, !isConsumed(payload) else { return nil }
        consumedEpisode = (payload.session, payload.episode)
        return .away
    }

    private func isConsumed(_ payload: StatePayload) -> Bool {
        guard let consumedEpisode else { return false }
        return consumedEpisode.session == payload.session && consumedEpisode.episode == payload.episode
    }

    private mutating func consumeEpisodeIfAway(_ payload: StatePayload) {
        if payload.state.away {
            consumedEpisode = (payload.session, payload.episode)
        }
    }
}
