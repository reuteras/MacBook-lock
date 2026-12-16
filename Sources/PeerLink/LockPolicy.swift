import Foundation

/// Why the agent locked its PC. The raw value is sent as `pc.last_lock_reason` in ACKs.
public enum LockReason: String, Codable, Sendable {
    case away
    case macLocked = "mac_locked"
    case sleeping
    case timeout
    case lockNow = "lock_now"
}

/// Agent settings (spec §10.1). Only `away` is on by default.
public struct LockPolicyOptions: Equatable, Sendable {
    public var lockOnAway = true
    public var lockOnMacLocked = false
    public var lockOnSleeping = false
    /// Fail-closed heartbeat timeout in milliseconds, or nil when off. The effective value is
    /// raised to max(3 × the sender's interval, 10 s).
    public var timeoutMs: Int64?
    public var respectDisabled = true

    public init(
        lockOnAway: Bool = true,
        lockOnMacLocked: Bool = false,
        lockOnSleeping: Bool = false,
        timeoutMs: Int64? = nil,
        respectDisabled: Bool = true
    ) {
        self.lockOnAway = lockOnAway
        self.lockOnMacLocked = lockOnMacLocked
        self.lockOnSleeping = lockOnSleeping
        self.timeoutMs = timeoutMs
        self.respectDisabled = respectDisabled
    }
}

/// Agent side: decides when to lock, for one paired Mac (spec §10.2, §10.3). Pure logic: feed it
/// messages that passed ``PeerReceiver`` and a 1 s tick. The caller locks only if the PC is not
/// already locked; the policy consumes the trigger either way.
///
/// Baseline: the first accepted message after the agent starts only records state. An `away`
/// episode, `mac_locked` or `sleeping` that is already in progress then does not lock, so
/// restarting the agent (or logging on) never causes a spurious lock (spec §15, scenario 13).
///
/// Timeout: armed by the first accepted message, so the agent does not lock at logon while the
/// Mac is off. A `goodbye` disarms it: a clean shutdown is not a silence.
public struct LockPolicy: Sendable {
    public var options: LockPolicyOptions
    public private(set) var lastValidMs: Int64?
    private var previous: PeerFlags?
    private var consumedEpisode: (session: String, episode: UInt32)?
    private var timeoutArmed = false
    private var senderIntervalMs = PeerTiming.defaultHeartbeatIntervalMs

    public init(options: LockPolicyOptions = LockPolicyOptions()) {
        self.options = options
    }

    /// Handles an accepted STATE message. Returns a reason when the PC should lock now.
    public mutating func receive(_ payload: StatePayload, nowMs: Int64) -> LockReason? {
        lastValidMs = nowMs
        senderIntervalMs = payload.intervalMs
        timeoutArmed = payload.reason != .goodbye

        switch payload.reason {
        case .lockNow:
            consumeEpisodeIfAway(payload)
            previous = payload.state
            return .lockNow
        case .test, .pairConfirm:
            // Never lock, and leave edge tracking alone so a real change is not missed.
            return nil
        case .heartbeat, .stateChange, .sleeping, .goodbye:
            break
        }

        let state = payload.state
        guard let before = previous else {
            // Baseline (see the type's documentation).
            previous = state
            consumeEpisodeIfAway(payload)
            return nil
        }
        previous = state

        var reason: LockReason?
        let awayCounts = state.away && !(options.respectDisabled && state.disabled)
        if options.lockOnAway, awayCounts, !isConsumed(payload) {
            consumedEpisode = (payload.session, payload.episode)
            reason = .away
        }
        if reason == nil, options.lockOnMacLocked, state.macLocked, !before.macLocked {
            reason = .macLocked
        }
        if reason == nil, options.lockOnSleeping, state.sleeping, !before.sleeping {
            reason = .sleeping
        }
        return reason
    }

    /// The 1 s internal tick. Returns `.timeout` once per silence period.
    public mutating func tick(nowMs: Int64) -> LockReason? {
        guard let configured = options.timeoutMs, timeoutArmed, let lastValidMs else { return nil }
        let timeout = PeerTiming.effectiveTimeoutMs(configured: configured, intervalMs: senderIntervalMs)
        guard nowMs - lastValidMs > timeout else { return nil }
        timeoutArmed = false
        return .timeout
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
