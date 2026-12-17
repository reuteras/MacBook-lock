import Foundation
import ProximityCore

/// User preferences, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults
    /// Called after any setting has changed and been saved.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    var isEnabled: Bool { didSet { save(isEnabled, Keys.enabled) } }
    var deviceID: UUID? { didSet { save(deviceID?.uuidString, Keys.deviceID) } }
    var deviceName: String { didSet { save(deviceName, Keys.deviceName) } }
    var lockRSSI: Int { didSet { save(lockRSSI, Keys.lockRSSI) } }
    var lockDelay: Double { didSet { save(lockDelay, Keys.lockDelay) } }
    var lockWhenSignalLost: Bool { didSet { save(lockWhenSignalLost, Keys.lockWhenLost) } }
    var signalLostTimeout: Double { didSet { save(signalLostTimeout, Keys.lostTimeout) } }
    var notifyOnLock: Bool { didSet { save(notifyOnLock, Keys.notifyOnLock) } }
    /// Send a Pushover notification (iPhone, Apple Watch) after each lock.
    var pushoverEnabled: Bool { didSet { save(pushoverEnabled, Keys.pushoverEnabled) } }
    var pushoverPriority: Pushover.Priority { didSet { save(pushoverPriority.rawValue, Keys.pushoverPriority) } }
    /// Look for a new release on GitHub once a day. Off unless the user turns it on.
    var checkForUpdates: Bool { didSet { save(checkForUpdates, Keys.checkForUpdates) } }
    /// A version the user chose to skip: not offered again by the automatic check.
    var skippedVersion: String { didSet { save(skippedVersion, Keys.skippedVersion) } }
    var lastUpdateCheck: Date? { didSet { save(lastUpdateCheck, Keys.lastUpdateCheck) } }
    /// Peer Lock: tell the paired Windows PC to lock when this app locks the Mac. Off by default:
    /// until it is turned on the app opens no network sockets for it (spec G8).
    var peerLockEnabled: Bool { didSet { save(peerLockEnabled, Keys.peerLockEnabled) } }
    /// The PC's name or address as the user typed it when pairing.
    var peerHost: String { didSet { save(peerHost, Keys.peerHost) } }
    /// The paired agent's `sender_id`, or nil when no PC is paired. The key is in the keychain.
    var peerAgentID: UUID? { didSet { save(peerAgentID?.uuidString, Keys.peerAgentID) } }
    /// The last IP address that sent a valid ACK, used when the name does not resolve.
    var peerLastAddress: String { didSet { save(peerLastAddress, Keys.peerLastAddress) } }
    /// This Mac's `sender_id`: random, created once, kept across re-pairing.
    let peerMacID: UUID

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.enabled: true,
            Keys.lockRSSI: -80,
            Keys.lockDelay: 10.0,
            Keys.lockWhenLost: true,
            Keys.lostTimeout: 60.0,
            Keys.deviceName: "",
            Keys.notifyOnLock: true,
            Keys.pushoverEnabled: false,
            Keys.pushoverPriority: Pushover.Priority.normal.rawValue,
            Keys.checkForUpdates: false,
            Keys.skippedVersion: "",
            Keys.peerLockEnabled: false,
            Keys.peerHost: "",
            Keys.peerLastAddress: ""
        ])
        isEnabled = defaults.bool(forKey: Keys.enabled)
        deviceID = defaults.string(forKey: Keys.deviceID).flatMap(UUID.init(uuidString:))
        deviceName = defaults.string(forKey: Keys.deviceName) ?? ""
        lockRSSI = defaults.integer(forKey: Keys.lockRSSI)
        lockDelay = defaults.double(forKey: Keys.lockDelay)
        lockWhenSignalLost = defaults.bool(forKey: Keys.lockWhenLost)
        signalLostTimeout = defaults.double(forKey: Keys.lostTimeout)
        notifyOnLock = defaults.bool(forKey: Keys.notifyOnLock)
        pushoverEnabled = defaults.bool(forKey: Keys.pushoverEnabled)
        pushoverPriority = Pushover.Priority(rawValue: defaults.integer(forKey: Keys.pushoverPriority)) ?? .normal
        checkForUpdates = defaults.bool(forKey: Keys.checkForUpdates)
        skippedVersion = defaults.string(forKey: Keys.skippedVersion) ?? ""
        lastUpdateCheck = defaults.object(forKey: Keys.lastUpdateCheck) as? Date
        peerLockEnabled = defaults.bool(forKey: Keys.peerLockEnabled)
        peerHost = defaults.string(forKey: Keys.peerHost) ?? ""
        peerAgentID = defaults.string(forKey: Keys.peerAgentID).flatMap(UUID.init(uuidString:))
        peerLastAddress = defaults.string(forKey: Keys.peerLastAddress) ?? ""
        if let id = defaults.string(forKey: Keys.peerMacID).flatMap(UUID.init(uuidString:)) {
            peerMacID = id
        } else {
            peerMacID = UUID()
            defaults.set(peerMacID.uuidString, forKey: Keys.peerMacID)
        }
    }

    private func save(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        onChange?()
    }

    var proximityConfiguration: ProximityConfiguration {
        ProximityConfiguration(
            lockRSSI: lockRSSI,
            hysteresis: 6,
            lockDelay: lockDelay,
            signalLostTimeout: lockWhenSignalLost ? signalLostTimeout : 0,
            smoothingWindow: 5
        )
    }

    private enum Keys {
        static let enabled = "enabled"
        static let deviceID = "deviceID"
        static let deviceName = "deviceName"
        static let lockRSSI = "lockRSSI"
        static let lockDelay = "lockDelay"
        static let lockWhenLost = "lockWhenSignalLost"
        static let lostTimeout = "signalLostTimeout"
        static let notifyOnLock = "notifyOnLock"
        static let pushoverEnabled = "pushoverEnabled"
        static let pushoverPriority = "pushoverPriority"
        static let checkForUpdates = "checkForUpdates"
        static let skippedVersion = "skippedVersion"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let peerLockEnabled = "peerLockEnabled"
        static let peerHost = "peerHost"
        static let peerAgentID = "peerAgentID"
        static let peerLastAddress = "peerLastAddress"
        static let peerMacID = "peerMacID"
    }
}
