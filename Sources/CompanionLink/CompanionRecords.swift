import Foundation

/// The record schema version this code writes and understands (companion spec §8).
public enum CompanionSchema {
    public static let current = 1

    /// Whether a record written with `version` can be read. Readers ignore records from a
    /// newer schema and the app shows "Update the app" instead.
    public static func isSupported(_ version: Int) -> Bool {
        version >= 1 && version <= current
    }
}

/// A string-backed enum that decodes unknown values as `unknown` instead of failing, so a
/// value added by a newer Mac app does not make the whole record unreadable.
public protocol LenientStringEnum: RawRepresentable, Codable, Sendable where RawValue == String {
    static var unknown: Self { get }
}

extension LenientStringEnum {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Whether the Mac is awake (§8.1 `power`).
public enum MacPower: String, LenientStringEnum {
    case awake
    case sleeping
    case unknown
}

/// Whether automatic locking is active on the Mac (§8.1 `guarding`).
public enum Guarding: String, LenientStringEnum {
    /// Automatic locking is on.
    case active = "on"
    case paused
    /// The emergency override (`MacBookLock-disable`) exists.
    case override
    /// Not enabled, or no device chosen.
    case off
    /// The user is measuring the signal in Settings; automatic locking is suspended.
    case measuring
    case unknown
}

/// Where the monitored device is (§8.1 `proximity`), mirroring `ProximityStatus`.
public enum Proximity: String, LenientStringEnum {
    case searching
    case near
    case far
    case lost
    case unknown
}

/// Why MacBook Lock last locked the Mac (§8.1 `last_lock_reason`).
public enum CompanionLockReason: String, LenientStringEnum {
    case deviceFar = "device_far"
    case signalLost = "signal_lost"
    /// Lock Now in the Mac's menu.
    case lockNow = "lock_now"
    /// A `LockCommand` from the companion.
    case remote
    case unknown
}

/// What the Mac did with the last `LockCommand` (§8.1 `last_command_result`, §8.3).
public enum CommandResult: String, LenientStringEnum {
    case locked
    /// The Mac tried to lock but its lock check found the screen unlocked.
    case notLocked = "not_locked"
    case expired
    case rateLimited = "rate_limited"
    case rejected
    case unknown
}

/// Peer Lock state as the Mac sees it (§8.1 `peer`).
public enum PeerState: String, LenientStringEnum {
    case off
    case paired
    case pcLocked = "pc_locked"
    case pcDidNotLock = "pc_did_not_lock"
    case notResponding = "not_responding"
    case unknown
}

/// Where a lock request came from (§8.2 `source`).
public enum CommandSource: String, LenientStringEnum {
    case iphone
    case watch
    /// An App Intent: Siri, Shortcuts or the Action button.
    case intent
    case unknown
}

/// The `MacStatus` record (§8.1). One per Mac, written only by that Mac; the record name is
/// the Mac's `mac_id`. Independent of CloudKit: the app targets map it to and from `CKRecord`.
public struct CompanionStatus: Codable, Equatable, Sendable {
    /// Default heartbeat interval (§7.1).
    public static let defaultHeartbeat: TimeInterval = 15 * 60

    public var schema: Int
    public var macName: String
    public var appVersion: String
    /// Mac clock at the time of writing. Informational only: freshness uses the server's
    /// modification date (§7.3).
    public var updatedAt: Date
    public var heartbeatSeconds: Int
    public var power: MacPower
    public var screenLocked: Bool
    public var guarding: Guarding
    public var pausedUntil: Date?
    public var proximity: Proximity
    /// Smoothed RSSI rounded to 5 dBm (see ``roundedRSSI(_:)``).
    public var rssi: Int?
    public var deviceName: String?
    public var lastLockAt: Date?
    public var lastLockReason: CompanionLockReason?
    /// Result of the Mac's lock check; `false` means the screen did not lock.
    public var lastLockVerified: Bool?
    public var lastCommandID: String?
    public var lastCommandResult: CommandResult?
    public var peer: PeerState?

    public init(
        schema: Int = CompanionSchema.current,
        macName: String,
        appVersion: String,
        updatedAt: Date,
        heartbeatSeconds: Int = Int(CompanionStatus.defaultHeartbeat),
        power: MacPower = .awake,
        screenLocked: Bool,
        guarding: Guarding,
        pausedUntil: Date? = nil,
        proximity: Proximity,
        rssi: Int? = nil,
        deviceName: String? = nil,
        lastLockAt: Date? = nil,
        lastLockReason: CompanionLockReason? = nil,
        lastLockVerified: Bool? = nil,
        lastCommandID: String? = nil,
        lastCommandResult: CommandResult? = nil,
        peer: PeerState? = nil
    ) {
        self.schema = schema
        self.macName = macName
        self.appVersion = appVersion
        self.updatedAt = updatedAt
        self.heartbeatSeconds = heartbeatSeconds
        self.power = power
        self.screenLocked = screenLocked
        self.guarding = guarding
        self.pausedUntil = pausedUntil
        self.proximity = proximity
        self.rssi = rssi
        self.deviceName = deviceName
        self.lastLockAt = lastLockAt
        self.lastLockReason = lastLockReason
        self.lastLockVerified = lastLockVerified
        self.lastCommandID = lastCommandID
        self.lastCommandResult = lastCommandResult
        self.peer = peer
    }

    /// Rounds a smoothed RSSI to the nearest 5 dBm, as published (§7.1). Whole dBm never
    /// fall exactly halfway between two steps, so there is no tie to break.
    public static func roundedRSSI(_ rssi: Int) -> Int {
        Int((Double(rssi) / 5).rounded(.toNearestOrAwayFromZero)) * 5
    }

    enum CodingKeys: String, CodingKey {
        case schema
        case macName = "mac_name"
        case appVersion = "app_version"
        case updatedAt = "updated_at"
        case heartbeatSeconds = "heartbeat_s"
        case power
        case screenLocked = "screen_locked"
        case guarding
        case pausedUntil = "paused_until"
        case proximity
        case rssi
        case deviceName = "device_name"
        case lastLockAt = "last_lock_at"
        case lastLockReason = "last_lock_reason"
        case lastLockVerified = "last_lock_verified"
        case lastCommandID = "last_command_id"
        case lastCommandResult = "last_command_result"
        case peer
    }
}

/// The `LockCommand` record (§8.2). Written by the companion, read and deleted by the Mac.
/// The record type itself means "lock": there is deliberately no action field (§13.1, I1).
public struct LockCommandRecord: Codable, Equatable, Sendable {
    public var schema: Int
    /// The target Mac. Stored unencrypted so the Mac can tell its own commands from others'.
    public var macID: String
    /// Companion clock. Informational only: expiry uses the server's creation date (§8.3).
    public var issuedAt: Date
    public var source: CommandSource
    /// Device name, shown in the Mac's log and notification.
    public var fromName: String

    public init(
        schema: Int = CompanionSchema.current,
        macID: String,
        issuedAt: Date,
        source: CommandSource,
        fromName: String
    ) {
        self.schema = schema
        self.macID = macID
        self.issuedAt = issuedAt
        self.source = source
        self.fromName = fromName
    }

    enum CodingKeys: String, CodingKey {
        case schema
        case macID = "mac_id"
        case issuedAt = "issued_at"
        case source
        case fromName = "from_name"
    }
}
