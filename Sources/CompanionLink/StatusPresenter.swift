import Foundation

/// How the companion shows a Mac's status (companion spec §7.2). The iPhone app, the watch app
/// and the App Intents all use this, so they say the same thing.
public struct StatusPresentation: Equatable, Sendable {
    /// Which picture to show. The apps map it to their own symbols.
    public enum Icon: String, Equatable, Sendable {
        case locked
        case unlocked
        case asleep
        case stale
        case notSetUp
        case updateNeeded
    }

    public var icon: Icon
    /// The short main line, for example "Locked" or "Last seen 13:10".
    public var headline: String
    /// The line under it, for example "Locked 14:02 · device moved away".
    public var detail: String
    /// The status is older than the staleness limit (§7.3); the apps grey it out.
    public var isStale: Bool

    public init(icon: Icon, headline: String, detail: String, isStale: Bool = false) {
        self.icon = icon
        self.headline = headline
        self.detail = detail
        self.isStale = isStale
    }
}

/// Turns a `MacStatus` into what the companion shows (§7.2). Pure logic; English text. Times
/// are formatted by the caller's `formatTime`, so the apps use the user's locale and time zone.
public struct StatusPresenter: Sendable {
    private let formatTime: @Sendable (Date) -> String

    public init(formatTime: @escaping @Sendable (Date) -> String) {
        self.formatTime = formatTime
    }

    /// - Parameters:
    ///   - status: The Mac's status record, or nil if there is none.
    ///   - schema: The record's schema version, if the record exists but could not be decoded
    ///     because it is newer than this code.
    ///   - modifiedAt: The server's modification date of the record (§7.3).
    ///   - now: The current time.
    public func present(
        _ status: CompanionStatus?,
        unsupportedSchema schema: Int? = nil,
        modifiedAt: Date?,
        now: Date
    ) -> StatusPresentation {
        if schema != nil {
            return StatusPresentation(
                icon: .updateNeeded,
                headline: "Update the app",
                detail: "This Mac runs a newer MacBook Lock"
            )
        }
        guard let status, let modifiedAt else {
            return StatusPresentation(
                icon: .notSetUp,
                headline: "Not set up",
                detail: "Turn on iPhone and Apple Watch in MacBook Lock"
            )
        }
        guard CompanionSchema.isSupported(status.schema) else {
            return present(nil, unsupportedSchema: status.schema, modifiedAt: modifiedAt, now: now)
        }

        let current = presentCurrent(status, modifiedAt: modifiedAt)
        if StatusFreshness.isFresh(modifiedAt: modifiedAt, heartbeatSeconds: status.heartbeatSeconds, now: now) {
            return current
        }
        return StatusPresentation(
            icon: .stale,
            headline: "Last seen \(formatTime(modifiedAt))",
            detail: "\(current.headline) · may be offline",
            isStale: true
        )
    }

    /// The answer to one lock request, once the Mac has reported on it (§6.1 steps 5 to 7).
    /// Returns nil while `status` does not name `commandID` yet: the caller keeps showing
    /// "Sending…" and, after 30 s, ``noAnswerText``.
    public static func outcome(of commandID: String, in status: CompanionStatus?) -> String? {
        guard let status, status.lastCommandID == commandID, let result = status.lastCommandResult else {
            return nil
        }
        switch result {
        case .locked: return "Locked"
        case .notLocked: return "Mac did not lock"
        case .expired: return "Request expired before the Mac received it"
        case .rateLimited: return "Mac just locked; try again in a few seconds"
        case .rejected: return "Update MacBook Lock on the Mac"
        case .unknown: return "The Mac answered; update the app to see how"
        }
    }

    /// Shown when the Mac has not answered a lock request within 30 s.
    public static let noAnswerText = "Lock request sent; the Mac has not answered"

    /// The presentation as if the status were fresh.
    private func presentCurrent(_ status: CompanionStatus, modifiedAt: Date) -> StatusPresentation {
        if status.power == .sleeping {
            return StatusPresentation(icon: .asleep, headline: "Asleep", detail: "Since \(formatTime(modifiedAt))")
        }
        if status.screenLocked {
            let detail = lastLockText(status) ?? "Screen is locked"
            return StatusPresentation(icon: .locked, headline: "Locked", detail: detail)
        }
        switch status.guarding {
        case .active:
            return StatusPresentation(icon: .unlocked, headline: "Unlocked", detail: guardingText(status))
        case .paused:
            let until = status.pausedUntil.map { "Paused until \(formatTime($0))" } ?? "Paused"
            return StatusPresentation(icon: .unlocked, headline: "Unlocked · paused", detail: until)
        case .override:
            return StatusPresentation(
                icon: .unlocked,
                headline: "Unlocked · off",
                detail: "Automatic locking is off (override)"
            )
        case .off:
            return StatusPresentation(icon: .unlocked, headline: "Unlocked · off", detail: "Automatic locking is off")
        case .measuring:
            return StatusPresentation(icon: .unlocked, headline: "Unlocked · off", detail: "Measuring the signal")
        case .unknown:
            return StatusPresentation(icon: .unlocked, headline: "Unlocked", detail: "")
        }
    }

    /// "Locked 14:02 · device moved away", from the last lock.
    private func lastLockText(_ status: CompanionStatus) -> String? {
        guard let lastLockAt = status.lastLockAt else { return nil }
        let time = "Locked \(formatTime(lastLockAt))"
        guard let reason = status.lastLockReason.flatMap(Self.reasonText) else { return time }
        return "\(time) · \(reason)"
    }

    /// "Guarding · Watch near (−58 dBm)".
    private func guardingText(_ status: CompanionStatus) -> String {
        let device = status.deviceName ?? "Device"
        let place: String
        switch status.proximity {
        case .searching: place = "\(device) not found yet"
        case .near: place = "\(device) near"
        case .far: place = "\(device) far"
        case .lost: place = "\(device) not in range"
        case .unknown: return "Guarding"
        }
        guard let rssi = status.rssi, status.proximity == .near || status.proximity == .far else {
            return "Guarding · \(place)"
        }
        return "Guarding · \(place) (\(Self.dBm(rssi)))"
    }

    static func reasonText(_ reason: CompanionLockReason) -> String? {
        switch reason {
        case .deviceFar: "device moved away"
        case .signalLost: "signal lost"
        case .lockNow: "Lock Now on the Mac"
        case .remote: "locked remotely"
        case .unknown: nil
        }
    }

    /// Uses a real minus sign, as the spec does: "−58 dBm".
    static func dBm(_ rssi: Int) -> String {
        rssi < 0 ? "\u{2212}\(-rssi) dBm" : "\(rssi) dBm"
    }
}
