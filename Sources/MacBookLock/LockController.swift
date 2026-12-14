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
    /// The iCloud Drive emergency off switch, re-checked every few seconds and before every lock.
    @Published private(set) var overrideState: OverrideSwitch.State = .inactive
    /// True while the signal is being measured: you are walking away on purpose.
    @Published var isMeasuringSignal = false {
        didSet {
            guard isMeasuringSignal != oldValue else { return }
            AppLog.info(isMeasuringSignal ? "Signal measurement started: automatic locking paused"
                : "Signal measurement ended")
        }
    }

    let settings: AppSettings
    let bluetooth: BluetoothMonitor

    private var policy: ProximityPolicy
    private var monitoredID: UUID?
    private var screenLocked = ScreenLocker.isLocked
    private var tickTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let overrideSwitch = OverrideSwitch(directory: OverrideSwitch.iCloudDriveDirectory)
    private var ticks = 0
    private var notifiedOverrideBlock = false

    init(settings: AppSettings, bluetooth: BluetoothMonitor) {
        self.settings = settings
        self.bluetooth = bluetooth
        self.policy = ProximityPolicy(configuration: settings.proximityConfiguration)

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        AppLog.info("MacBook Lock \(version) (\(build)) started; log file \(AppLog.file.url.path)")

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
        refreshOverride()
        if settings.notifyOnLock { Notifier.requestAuthorization() }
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
    var isActive: Bool {
        settings.isEnabled && !isPaused && settings.deviceID != nil && !overrideState.blocksLocking
    }

    /// Manual lock from the menu. Not subject to the override: you asked for it.
    func lockNow() {
        AppLog.event("Lock requested from the menu")
        ScreenLocker.lock()
    }

    func pause(for interval: TimeInterval) {
        let until = Date().addingTimeInterval(interval)
        pausedUntil = until
        AppLog.info("Paused until \(until)")
    }

    func resume() {
        pausedUntil = nil
        AppLog.info("Resumed")
    }

    // MARK: - Private

    private func settingsChanged() {
        let configuration = settings.proximityConfiguration
        if configuration != policy.configuration {
            let lostTimeout = configuration.signalLostTimeout
            let lostText = lostTimeout > 0 ? "after \(Int(lostTimeout)) s" : "off"
            AppLog.info("Settings: lock at \(configuration.lockRSSI) dBm after \(Int(configuration.lockDelay)) s; "
                + "out-of-range lock \(lostText)")
            policy.configuration = configuration
        }
        if settings.deviceID != monitoredID {
            monitoredID = settings.deviceID
            policy.reset()
            bluetooth.monitor(monitoredID)
            if let id = monitoredID {
                let name = settings.deviceName.isEmpty ? "(unnamed)" : settings.deviceName
                AppLog.info("Following device \(name) [\(id.uuidString)]")
            } else {
                AppLog.info("No device chosen")
            }
        }
        if settings.isEnabled != wasEnabled {
            wasEnabled = settings.isEnabled
            AppLog.info(settings.isEnabled ? "Enabled" : "Disabled")
        }
        publish()
    }

    private var wasEnabled: Bool?

    private func tick() {
        if let pausedUntil, pausedUntil <= Date() {
            self.pausedUntil = nil
            AppLog.info("Pause ended")
        }
        ticks += 1
        if ticks % 5 == 0 { refreshOverride() }
        apply(policy.tick(at: Date()))
    }

    private func refreshOverride() {
        let state = overrideSwitch.check()
        guard state != overrideState else { return }
        switch state {
        case .active(let path):
            AppLog.event("Override found at \(path): automatic locking is off until it is removed")
        case .inactive:
            if overrideState.blocksLocking { AppLog.event("Override removed: automatic locking is back on") }
            notifiedOverrideBlock = false
        case .unreadable(let reason):
            AppLog.warning("Cannot check for the iCloud Drive override: \(reason)")
        }
        overrideState = state
    }

    private func apply(_ decision: ProximityDecision) {
        let previous = status
        publish()
        if previous.kind != status.kind {
            AppLog.info("Device \(status.text.lowercased())")
        }
        guard case .lock(let reason) = decision else { return }

        // Always look at the override right before locking, not only at the last poll.
        refreshOverride()
        if case .active(let path) = overrideState {
            AppLog.event("Lock skipped (\(reason.text)): override present at \(path)")
            if !notifiedOverrideBlock {
                notifiedOverrideBlock = true
                Notifier.post(
                    title: "MacBook Lock is overridden",
                    body: "Did not lock the screen (\(reason.text)) because "
                        + "\(OverrideSwitch.name) exists in iCloud Drive."
                )
            }
            return
        }
        guard settings.isEnabled else { return AppLog.info("Lock skipped (\(reason.text)): disabled") }
        guard !isMeasuringSignal else { return AppLog.info("Lock skipped (\(reason.text)): measuring signal") }
        guard !isPaused else { return AppLog.info("Lock skipped (\(reason.text)): paused") }
        guard settings.deviceID != nil else { return }
        guard !screenLocked else { return AppLog.info("Lock skipped (\(reason.text)): screen already locked") }

        screenLocked = true
        let event = LockEvent(date: Date(), reason: reason)
        lastLock = event
        AppLog.event("Locking screen: \(reason.text)")
        ScreenLocker.lock()
        if settings.notifyOnLock {
            Notifier.post(
                title: "MacBook locked",
                body: "Locked at \(event.date.formatted(date: .omitted, time: .shortened)): \(reason.text)."
            )
        }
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
            AppLog.info("Screen locked")
        }))
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.screenLocked = false
            AppLog.info("Screen unlocked")
        }))

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // No readings arrive during sleep: give the device time to reconnect.
            AppLog.info("Mac woke from sleep")
            self?.policy.restartTiming(at: Date())
            self?.screenLocked = ScreenLocker.isLocked
        }))
    }
}

extension ProximityStatus {
    /// The status without its RSSI value, to log changes only.
    var kind: String {
        switch self {
        case .searching: return "searching"
        case .near: return "near"
        case .far: return "far"
        case .lost: return "lost"
        }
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
