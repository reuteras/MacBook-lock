import AppKit
import Foundation
import ProximityCore

/// Glue: feeds Bluetooth readings to the policy and locks the screen when it says so.
@MainActor
@Observable
final class LockController {
    struct LockEvent: Equatable {
        let date: Date
        let reason: LockReason
    }

    private(set) var status: ProximityStatus = .searching
    private(set) var smoothedRSSI: Int?
    private(set) var isArmed = false
    private(set) var lastLock: LockEvent?
    private(set) var pausedUntil: Date?
    /// The iCloud Drive emergency off switch, re-checked every few seconds and before every lock.
    private(set) var overrideState: OverrideSwitch.State = .inactive
    /// True while the signal is being measured: you are walking away on purpose.
    var isMeasuringSignal = false {
        didSet {
            guard isMeasuringSignal != oldValue else { return }
            AppLog.info(isMeasuringSignal ? "Signal measurement started: automatic locking paused"
                : "Signal measurement ended")
        }
    }

    /// Every raw RSSI reading of the monitored device, for the signal measurement.
    @ObservationIgnored var onRawReading: (@MainActor (Int) -> Void)?

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let bluetooth: BluetoothMonitor
    @ObservationIgnored let pushover: PushoverService
    @ObservationIgnored let peer: PeerLinkService
    /// "Peter's MacBook Pro", to tell Macs apart in Pushover.
    @ObservationIgnored private let macName = Host.current().localizedName ?? "MacBook"

    @ObservationIgnored private var policy: ProximityPolicy
    @ObservationIgnored private var monitoredID: UUID?
    /// When the last automatic lock was started, to check that it worked.
    @ObservationIgnored private var lockStartedAt: Date?
    /// The last time macOS reported an unlock. Only used to avoid a false alarm when you unlock
    /// right after a lock; whether to lock is always decided from the window server.
    @ObservationIgnored private var lastUnlockReport: Date?
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private let overrideSwitch = OverrideSwitch(directory: OverrideSwitch.iCloudDriveDirectory)
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var notifiedOverrideBlock = false
    @ObservationIgnored private var wasEnabled: Bool?

    /// Seconds after a lock before checking that the screen really is locked.
    private static let lockCheckDelay: Duration = .seconds(3)

    init(settings: AppSettings, bluetooth: BluetoothMonitor, pushover: PushoverService, peer: PeerLinkService) {
        self.settings = settings
        self.bluetooth = bluetooth
        self.pushover = pushover
        self.peer = peer
        self.policy = ProximityPolicy(configuration: settings.proximityConfiguration)

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        AppLog.info("MacBook Lock \(version) (\(build)) started; log file \(AppLog.file.url.path)")
        if !ScreenLocker.canLockImmediately {
            AppLog.warning("""
                The immediate screen lock is not available on this macOS; falling back to display \
                sleep, which locks only with "Require password … Immediately"
                """)
        }

        bluetooth.onReading = { [weak self] rssi in
            guard let self else { return }
            self.onRawReading?(rssi)
            self.apply(self.policy.record(rssi: rssi, at: Date()))
        }

        settings.onChange = { [weak self] in self?.settingsChanged() }

        // Remember the name the device reports once connected (iPhones rarely advertise one).
        bluetooth.onNameChange = { [weak settings] name in
            if settings?.deviceName != name { settings?.deviceName = name }
        }

        // The timer runs on the main run loop, so its callback is on the main actor.
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }

        observeSystem()
        refreshOverride()
        if settings.notifyOnLock { Notifier.requestAuthorization() }
        if settings.pushoverEnabled { pushover.checkIfNewBuild() }
        bluetooth.start()
        settingsChanged()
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
        // MacBook Lock is locking the Mac, so the paired PC locks too (spec §6).
        peer.lockNow()
        ScreenLocker.lock()
    }

    func pause(for interval: TimeInterval) {
        let until = Date().addingTimeInterval(interval)
        pausedUntil = until
        AppLog.info("Paused until \(until)")
        protectionOff("paused until \(until.formatted(date: .omitted, time: .shortened))")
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
                protectionOff("no device is chosen any more")
            }
        }
        if settings.isEnabled != wasEnabled {
            // Not at launch (wasEnabled is nil then): only an actual switch is reported.
            if wasEnabled == true { protectionOff("turned off in MacBook Lock") }
            wasEnabled = settings.isEnabled
            AppLog.info(settings.isEnabled ? "Enabled" : "Disabled")
        }
        publish()
        peer.refresh()
        updatePeerGuarding()
    }

    /// Tells the paired PC whether automatic locking is on (informational there).
    private func updatePeerGuarding() {
        peer.setGuarding(isActive && !isMeasuringSignal)
    }

    private func tick() {
        if let pausedUntil, pausedUntil <= Date() {
            self.pausedUntil = nil
            AppLog.info("Pause ended")
        }
        ticks += 1
        if ticks % 5 == 0 { refreshOverride() }
        apply(policy.tick(at: Date()))
        updatePeerGuarding()
    }

    private func refreshOverride() {
        let state = overrideSwitch.check()
        guard state != overrideState else { return }
        switch state {
        case .active(let path):
            AppLog.event("Override found at \(path): automatic locking is off until it is removed")
            protectionOff("\(OverrideSwitch.name) exists in iCloud Drive")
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
        if previous.kind != status.kind { statusKindChanged() }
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
                sendPushover(
                    title: "\(macName) did not lock",
                    text: "Not locked (\(reason.text)) because \(OverrideSwitch.name) exists in iCloud Drive. "
                        + "Remove it to turn automatic locking back on."
                )
            }
            return
        }
        guard settings.isEnabled else { return AppLog.info("Lock skipped (\(reason.text)): disabled") }
        guard !isMeasuringSignal else { return AppLog.info("Lock skipped (\(reason.text)): measuring signal") }
        guard !isPaused else { return AppLog.info("Lock skipped (\(reason.text)): paused") }
        guard settings.deviceID != nil else { return }
        // Every guard passed: MacBook Lock is locking the Mac, so tell the PC first, also when the
        // screen happens to be locked already: the user walked away (spec §6).
        peer.macWillLock()
        // Ask the window server, not our own bookkeeping: a lock that silently failed must not
        // block the next one, and other apps can post fake screenIsLocked notifications.
        guard !ScreenLocker.isLocked else {
            return AppLog.info("Lock skipped (\(reason.text)): screen already locked")
        }

        let event = LockEvent(date: Date(), reason: reason)
        lastLock = event
        AppLog.event("Locking screen: \(reason.text)")
        ScreenLocker.lock()
        lockStartedAt = event.date
        Task { [weak self] in
            try? await Task.sleep(for: Self.lockCheckDelay)
            self?.checkLocked(after: event)
        }
        // Only after locking: the network must never delay a lock.
        sendPushover(title: "\(macName) locked", text: "Locked: \(reason.text).", date: event.date)
        if settings.notifyOnLock {
            Notifier.post(
                title: "MacBook locked",
                body: "Locked at \(event.date.formatted(date: .omitted, time: .shortened)): \(reason.text)."
            )
        }
    }

    private func statusKindChanged() {
        AppLog.info("Device \(status.text.lowercased())")
        // The user is back: the PC's lock episode is over.
        if case .near = status { peer.deviceNear() }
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
        ) { _ in
            // Logged only: any app can post this notification, so it decides nothing.
            AppLog.info("Screen locked")
        }))
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastUnlockReport = Date() }
            AppLog.info("Screen unlocked")
        }))

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // No readings arrive during sleep: give the device time to reconnect.
            AppLog.info("Mac woke from sleep")
            MainActor.assumeIsolated { self?.policy.restartTiming(at: Date()) }
        }))
    }
}

// MARK: - Alerts and lock check

extension LockController {
    /// Quit from the menu. Sends the Pushover alert first, waiting at most a few seconds.
    func quit() {
        AppLog.event("Quit from the menu")
        peer.sayGoodbye()
        guard settings.pushoverEnabled else {
            // Let the goodbye datagram leave first.
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                NSApp.terminate(nil)
            }
            return
        }
        let message = protectionOffMessage("MacBook Lock was quit")
        let pushover = pushover
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { _ = await pushover.send(message, retry: false) }
                group.addTask { try? await Task.sleep(for: .seconds(3)) }
                await group.next()
                group.cancelAll()
            }
            NSApp.terminate(nil)
        }
    }

    func resume() {
        pausedUntil = nil
        AppLog.info("Resumed")
    }

    /// Raises the alarm if an automatic lock did not take effect.
    private func checkLocked(after event: LockEvent) {
        guard lockStartedAt == event.date else { return }
        lockStartedAt = nil
        if ScreenLocker.isLocked { return AppLog.info("Screen lock confirmed") }
        if let unlocked = lastUnlockReport, unlocked >= event.date {
            return AppLog.info("Screen was unlocked again within \(Self.lockCheckDelay)")
        }
        AppLog.event("Screen is NOT locked \(Self.lockCheckDelay) after locking (\(event.reason.text)); "
            + "putting the display to sleep")
        ScreenLocker.sleepDisplay()
        Notifier.post(
            title: "MacBook Lock could not lock the screen",
            body: "Tried to lock (\(event.reason.text)) but the screen stayed unlocked. See the log."
        )
        sendPushover(
            title: "\(macName) did NOT lock",
            text: "Tried to lock (\(event.reason.text)) but the screen stayed unlocked.",
            date: event.date
        )
    }

    /// Logs that automatic locking was switched off and, if Pushover is on, tells your phone,
    /// so someone at your unlocked Mac cannot turn it off without you knowing.
    private func protectionOff(_ why: String) {
        AppLog.event("Automatic locking off: \(why)")
        guard settings.pushoverEnabled else { return }
        let message = protectionOffMessage(why)
        let pushover = pushover
        Task { await pushover.send(message) }
    }

    private func protectionOffMessage(_ why: String) -> Pushover.Message {
        Pushover.Message(
            title: "\(macName): automatic locking off",
            text: "Automatic locking is off: \(why).",
            priority: settings.pushoverPriority,
            date: Date()
        )
    }

    /// Sends in the background if Pushover is turned on. Failures are only logged.
    private func sendPushover(title: String, text: String, date: Date = Date()) {
        guard settings.pushoverEnabled else { return }
        let message = Pushover.Message(title: title, text: text, priority: settings.pushoverPriority, date: date)
        let pushover = pushover
        Task { await pushover.send(message) }
    }

    /// A test message from Settings, with the chosen priority.
    func sendPushoverTest() async -> Pushover.Outcome {
        await pushover.send(Pushover.Message(
            title: "MacBook Lock test",
            text: "Pushover works. \(macName) will notify you here when it locks.",
            priority: settings.pushoverPriority
        ))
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
