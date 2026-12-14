import Foundation
import ProximityCore

/// User preferences, persisted in UserDefaults.
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: Keys.enabled) } }
    @Published var deviceID: UUID? { didSet { defaults.set(deviceID?.uuidString, forKey: Keys.deviceID) } }
    @Published var deviceName: String { didSet { defaults.set(deviceName, forKey: Keys.deviceName) } }
    @Published var lockRSSI: Int { didSet { defaults.set(lockRSSI, forKey: Keys.lockRSSI) } }
    @Published var lockDelay: Double { didSet { defaults.set(lockDelay, forKey: Keys.lockDelay) } }
    @Published var lockWhenSignalLost: Bool { didSet { defaults.set(lockWhenSignalLost, forKey: Keys.lockWhenLost) } }
    @Published var signalLostTimeout: Double { didSet { defaults.set(signalLostTimeout, forKey: Keys.lostTimeout) } }
    @Published var notifyOnLock: Bool { didSet { defaults.set(notifyOnLock, forKey: Keys.notifyOnLock) } }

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
        ])
        isEnabled = defaults.bool(forKey: Keys.enabled)
        deviceID = defaults.string(forKey: Keys.deviceID).flatMap(UUID.init(uuidString:))
        deviceName = defaults.string(forKey: Keys.deviceName) ?? ""
        lockRSSI = defaults.integer(forKey: Keys.lockRSSI)
        lockDelay = defaults.double(forKey: Keys.lockDelay)
        lockWhenSignalLost = defaults.bool(forKey: Keys.lockWhenLost)
        signalLostTimeout = defaults.double(forKey: Keys.lostTimeout)
        notifyOnLock = defaults.bool(forKey: Keys.notifyOnLock)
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
    }
}
