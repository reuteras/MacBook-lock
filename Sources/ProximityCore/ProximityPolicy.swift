import Foundation

/// Tunable values that decide when the Mac counts as "left alone".
public struct ProximityConfiguration: Equatable, Sendable {
    /// Smoothed RSSI (dBm) at or below which the device counts as far away. Typical: -75 ... -90.
    public var lockRSSI: Int
    /// The smoothed RSSI must rise this many dB above `lockRSSI` before the device counts as
    /// near again. Prevents flapping when the signal hovers around the threshold.
    public var hysteresis: Int
    /// How long (seconds) the device must stay far away before the screen is locked.
    public var lockDelay: TimeInterval
    /// How long (seconds) without any signal before the screen is locked. 0 disables this.
    public var signalLostTimeout: TimeInterval
    /// Number of RSSI samples averaged together. Bluetooth RSSI is noisy.
    public var smoothingWindow: Int

    public init(
        lockRSSI: Int = -80,
        hysteresis: Int = 6,
        lockDelay: TimeInterval = 10,
        signalLostTimeout: TimeInterval = 30,
        smoothingWindow: Int = 5
    ) {
        self.lockRSSI = lockRSSI
        self.hysteresis = max(0, hysteresis)
        self.lockDelay = max(0, lockDelay)
        self.signalLostTimeout = max(0, signalLostTimeout)
        self.smoothingWindow = max(1, smoothingWindow)
    }

    /// Smoothed RSSI at or above which the device counts as near again.
    public var presentRSSI: Int { lockRSSI + hysteresis }
}

/// What the policy currently believes about the monitored device.
public enum ProximityStatus: Equatable, Sendable {
    /// No signal has been received yet.
    case searching
    /// Device is close (or in the hysteresis band and was close before).
    case near(rssi: Int)
    /// Device is beyond the lock threshold.
    case far(rssi: Int)
    /// Device has not been heard from for a while.
    case lost
}

public enum LockReason: Equatable, Sendable {
    case deviceFar(rssi: Int)
    case signalLost(seconds: TimeInterval)
}

public enum ProximityDecision: Equatable, Sendable {
    case none
    case lock(LockReason)
}

/// A small state machine that turns a stream of RSSI readings into "lock now" decisions.
///
/// Rules:
/// * The policy is *armed* only once the device has been seen near the Mac. It never locks a Mac
///   whose owner's device was never around in the first place.
/// * After it asks for a lock it disarms, and re-arms only when the device comes back near.
///   So if you unlock the Mac while your phone is still in another room, it will not keep
///   locking you out.
public struct ProximityPolicy: Sendable {
    public var configuration: ProximityConfiguration {
        didSet {
            if configuration.smoothingWindow < samples.count {
                samples.removeFirst(samples.count - configuration.smoothingWindow)
            }
        }
    }

    public private(set) var isArmed = false
    public private(set) var status: ProximityStatus = .searching

    private var samples: [Int] = []
    private var lastSeen: Date?
    private var farSince: Date?

    public init(configuration: ProximityConfiguration = ProximityConfiguration()) {
        self.configuration = configuration
    }

    /// Average of the most recent readings, or nil when there are none.
    public var smoothedRSSI: Int? {
        guard !samples.isEmpty else { return nil }
        let sum = samples.reduce(0, +)
        return Int((Double(sum) / Double(samples.count)).rounded())
    }

    /// Feed one RSSI reading (dBm). Readings of 0 or above are invalid (CoreBluetooth reports
    /// 127 when it has no value) and are ignored.
    public mutating func record(rssi: Int, at now: Date) -> ProximityDecision {
        guard rssi < 0 else { return evaluate(at: now) }
        samples.append(rssi)
        if samples.count > configuration.smoothingWindow {
            samples.removeFirst(samples.count - configuration.smoothingWindow)
        }
        lastSeen = now
        return evaluate(at: now)
    }

    /// Call regularly (for example once a second) so a silent device is noticed.
    public mutating func tick(at now: Date) -> ProximityDecision {
        evaluate(at: now)
    }

    /// Start timing afresh, keeping armed state. Use after the Mac wakes from sleep, when no
    /// readings could arrive and the device needs a moment to reconnect.
    public mutating func restartTiming(at now: Date) {
        samples.removeAll()
        farSince = nil
        if lastSeen != nil { lastSeen = now }
    }

    /// Forget everything, for example when a different device is chosen.
    public mutating func reset() {
        samples.removeAll()
        lastSeen = nil
        farSince = nil
        isArmed = false
        status = .searching
    }

    private mutating func evaluate(at now: Date) -> ProximityDecision {
        // 1. Lost signal.
        if let lastSeen {
            let silence = now.timeIntervalSince(lastSeen)
            let timeout = configuration.signalLostTimeout
            // With the lost-signal lock disabled, still show "lost" after a while.
            let lostAfter = timeout > 0 ? timeout : 30
            if silence >= lostAfter {
                samples.removeAll()
                farSince = nil
                status = .lost
                if timeout > 0 && isArmed {
                    isArmed = false
                    return .lock(.signalLost(seconds: silence))
                }
                return .none
            }
        } else {
            status = .searching
            return .none
        }

        guard let rssi = smoothedRSSI else { return .none }

        // 2. Near: (re-)arm.
        if rssi >= configuration.presentRSSI {
            isArmed = true
            farSince = nil
            status = .near(rssi: rssi)
            return .none
        }

        // 3. Far: start or continue the countdown.
        if rssi <= configuration.lockRSSI {
            status = .far(rssi: rssi)
            let since = farSince ?? now
            farSince = since
            if isArmed && now.timeIntervalSince(since) >= configuration.lockDelay {
                isArmed = false
                return .lock(.deviceFar(rssi: rssi))
            }
            return .none
        }

        // 4. Hysteresis band: keep the previous classification, stop the countdown.
        farSince = nil
        switch status {
        case .far: status = .far(rssi: rssi)
        default: status = .near(rssi: rssi)
        }
        return .none
    }
}
