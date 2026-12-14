import AppKit
import Combine
import Foundation
import ProximityCore

/// Glue: feeds Bluetooth readings to the policy and locks the screen when it says so.
final class LockController: ObservableObject {
    struct LockEvent: Equatable {
        let date: Date
        let reason: LockReason
    }

    @Published private(set) var status: ProximityStatus = .searching
    @Published private(set) var smoothedRSSI: Int?
    @Published private(set) var isArmed = false
    @Published private(set) var lastLock: LockEvent?
    @Published private(set) var pausedUntil: Date?

    let settings: AppSettings
    let bluetooth: BluetoothMonitor

    private var policy: ProximityPolicy
    private var monitoredID: UUID?
    private var screenLocked = ScreenLocker.isLocked
    private var tickTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(settings: AppSettings, bluetooth: BluetoothMonitor) {
        self.settings = settings
        self.bluetooth = bluetooth
        self.policy = ProximityPolicy(configuration: settings.proximityConfiguration)

        bluetooth.onReading = { [weak self] rssi in
            guard let self else { return }
            self.apply(self.policy.record(rssi: rssi, at: Date()))
        }

        // objectWillChange fires before the new value is stored; read it on the next turn.
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.settingsChanged() }
            .store(in: &cancellables)

        // Remember the name the device reports once connected (iPhones rarely advertise one).
        bluetooth.$connectedName
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .sink { [weak settings] name in
                if settings?.deviceName != name { settings?.deviceName = name }
            }
            .store(in: &cancellables)

        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }

        observeSystem()
        bluetooth.start()
        settingsChanged()
    }

    deinit {
        tickTimer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }

    var isPaused: Bool {
        guard let pausedUntil else { return false }
        return pausedUntil > Date()
    }

    /// Whether the app is actively guarding the Mac right now.
    var isActive: Bool { settings.isEnabled && !isPaused && settings.deviceID != nil }

    func lockNow() {
        ScreenLocker.lock()
    }

    func pause(for interval: TimeInterval) {
        pausedUntil = Date().addingTimeInterval(interval)
    }

    func resume() {
        pausedUntil = nil
    }

    // MARK: - Private

    private func settingsChanged() {
        policy.configuration = settings.proximityConfiguration
        if settings.deviceID != monitoredID {
            monitoredID = settings.deviceID
            policy.reset()
            bluetooth.monitor(monitoredID)
        }
        publish()
    }

    private func tick() {
        if let pausedUntil, pausedUntil <= Date() {
            self.pausedUntil = nil
        }
        apply(policy.tick(at: Date()))
    }

    private func apply(_ decision: ProximityDecision) {
        publish()
        guard case .lock(let reason) = decision else { return }
        guard isActive, !screenLocked else { return }
        screenLocked = true
        lastLock = LockEvent(date: Date(), reason: reason)
        ScreenLocker.lock()
    }

    private func publish() {
        if status != policy.status { status = policy.status }
        if smoothedRSSI != policy.smoothedRSSI { smoothedRSSI = policy.smoothedRSSI }
        if isArmed != policy.isArmed { isArmed = policy.isArmed }
    }

    private func observeSystem() {
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.screenLocked = true
        }))
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.screenLocked = false
        }))

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // No readings arrive during sleep: give the device time to reconnect.
            self?.policy.restartTiming(at: Date())
            self?.screenLocked = ScreenLocker.isLocked
        }))
    }
}

extension LockReason {
    var text: String {
        switch self {
        case .deviceFar(let rssi): return "device moved away (\(rssi) dBm)"
        case .signalLost(let seconds): return "no signal for \(Int(seconds)) s"
        }
    }
}
