import AppKit
import CryptoKit
import Foundation
import Network
import PeerLink

/// Peer Lock, Mac side (spec §11.2): tells the paired Windows PC to lock when MacBook Lock locks
/// the Mac. Owns the UDP socket, heartbeats, ACKs, the App Nap token, and the pairing exchange
/// (in PeerPairing.swift).
///
/// Nothing here opens a socket unless Peer Lock is turned on (and, outside pairing, a PC is
/// paired). The state machine always tracks the flags, so they are right when the link starts.
@MainActor
@Observable
final class PeerLinkService {
    enum LinkStatus: Equatable {
        /// Peer Lock turned off, or no PC paired.
        case off
        /// Sending, no ACK yet.
        case connecting
        case responding
        case notResponding
        /// The PC reported that it did not lock after it was told to.
        case lockFailed
        /// The PC never reported whether it locked after it was told to.
        case lockUnconfirmed
        /// The PC's user paused locking from the agent's tray menu.
        case paused(until: Date)
    }

    private(set) var status: LinkStatus = .off
    private(set) var lastAck: Date?
    /// The PC's lock state from its last ACK.
    private(set) var pcLocked: Bool?
    /// The pairing in progress, if any (PeerPairing.swift).
    var pairing: PairingProgress?

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored var machine = PeerStateMachine()
    @ObservationIgnored private var channel: PeerChannel?
    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var heartbeat: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastAckSeq: UInt64 = 0
    /// The outcome of the latest lock request (spec §11.3).
    @ObservationIgnored private var lockTracker = LockRequestTracker()
    /// When the latest lock request failed or went unconfirmed; shown for `lockProblemShownFor`.
    @ObservationIgnored private var lockProblemAt: Date?
    /// The end of the PC's pause, from its last ACK.
    @ObservationIgnored private var pcPausedUntil: Date?
    @ObservationIgnored private var useLastAddress = false
    @ObservationIgnored var pairingSession: PairingSession?
    /// "Peter's MacBook Pro", sent in PAIR_CONFIRM and shown on the PC.
    @ObservationIgnored let macName = PeerLinkService.truncated(Host.current().localizedName ?? "Mac", bytes: 64)

    /// Accept an ACK only if its timestamp is this close to our clock (spec §8.7).
    static let skewWindow: TimeInterval = Double(PeerTiming.defaultSkewWindowMs) / 1_000
    /// How long a failed or unconfirmed lock stays in the status, unless the PC reports that it
    /// is locked before then.
    static let lockProblemShownFor: TimeInterval = 300

    init(settings: AppSettings) {
        self.settings = settings
        observe(NSWorkspace.willSleepNotification) { $0.apply(.willSleep) }
        observe(NSWorkspace.didWakeNotification) { $0.apply(.didWake) }
        observe(NSWorkspace.willPowerOffNotification) { $0.sayGoodbye() }
        refresh()
    }

    var isPaired: Bool { settings.peerAgentID != nil }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (PeerLinkService) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        })
    }

    /// The address to use: what the user typed, or the last IP that answered.
    private var targetAddress: PeerHost? {
        if useLastAddress, let last = PeerHost(settings.peerLastAddress) { return last }
        return PeerHost(settings.peerHost)
    }

    // MARK: - Events from LockController

    /// MacBook Lock's automatic lock fired: sent before the Mac locks (spec §6).
    func macWillLock() {
        // Every automatic lock is a new episode for the PC, even if the device was never seen
        // near in between: this app is locking the Mac, so the PC must lock (spec §6).
        if machine.flags.away { _ = machine.handle(.away(false)) }
        let firstSeq = machine.seq + 1
        apply(.away(true))
        markLockSent(firstSeq: firstSeq, lockNow: false)
    }

    /// The device is near again: the episode is over.
    func deviceNear() {
        apply(.away(false))
    }

    /// Whether automatic locking is on (enabled, device chosen, not paused, no override,
    /// not measuring). Informational for the PC.
    func setGuarding(_ guarding: Bool) {
        apply(.disabled(!guarding))
    }

    /// Lock Now from the menu.
    func lockNow() {
        guard channel != nil else { return }
        AppLog.event("Peer Lock: telling the PC to lock (Lock Now)")
        let firstSeq = machine.seq + 1
        burst(.lockNow)
        markLockSent(firstSeq: firstSeq, lockNow: true)
    }

    /// Send test from Settings: the PC shows a message and does not lock.
    func sendTest() {
        send(.test)
    }

    /// App quit or power off: tell the PC we are going away cleanly.
    func sayGoodbye() {
        send(.goodbye)
    }

    // MARK: - Start and stop

    /// Call after any settings change: starts or stops the link to match the settings.
    func refresh() {
        if !settings.peerLockEnabled, pairingSession != nil {
            cancelPairing()
        }
        let shouldRun = settings.peerLockEnabled && isPaired
        if shouldRun, channel == nil {
            start()
        } else if !shouldRun, channel != nil {
            stop(goodbye: true)
        }
        updateActivity()
    }

    /// Restarts the link, for example with a new key after pairing.
    func restart() {
        stop(goodbye: false)
        refresh()
    }

    /// Forgets the paired PC on this Mac.
    func unpair() {
        stop(goodbye: true)
        if let id = settings.peerAgentID {
            Keychain.delete(id.uuidString, service: Keychain.peerService)
            AppLog.event("Peer Lock: removed the paired PC")
        }
        settings.peerAgentID = nil
        settings.peerHost = ""
        settings.peerLastAddress = ""
        refresh()
    }

    private func start() {
        guard let agentID = settings.peerAgentID else { return }
        guard let keyData = Keychain.readPeerKey(account: agentID.uuidString),
            keyData.count == PeerFrame.keySize
        else {
            AppLog.warning("Peer Lock: the pairing key is missing from the keychain; pair the PC again")
            status = .notResponding
            return
        }
        key = SymmetricKey(data: keyData)
        lastAckSeq = 0
        useLastAddress = false
        openChannel()
        status = .connecting
        heartbeat = Timer.scheduledTimer(
            withTimeInterval: Double(machine.intervalMs) / 1_000, repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.send(.heartbeat) }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        AppLog.info("Peer Lock: on, sending to \(settings.peerHost)")
        send(.heartbeat)
    }

    private func stop(goodbye: Bool) {
        if goodbye { send(.goodbye) }
        heartbeat?.invalidate()
        heartbeat = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        // Give the goodbye datagram a moment to leave before closing the socket.
        let old = channel
        channel = nil
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            old?.cancel()
        }
        key = nil
        status = .off
        if goodbye { AppLog.info("Peer Lock: off") }
    }

    private func openChannel() {
        channel?.cancel()
        guard let address = targetAddress else {
            channel = nil
            return
        }
        let channel = PeerChannel(address: address)
        channel.onDatagram = { [weak self] datagram in self?.receiveAck(datagram) }
        self.channel = channel
    }

    /// Holds off App Nap while the link runs, so heartbeats and locks are not delayed (spec §7).
    private func updateActivity() {
        let wanted = settings.peerLockEnabled && (isPaired || pairingSession != nil)
        if wanted, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Peer Lock tells the paired PC when the Mac locks"
            )
        } else if !wanted, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    // MARK: - Sending

    func apply(_ event: PeerStateMachine.Event) {
        if let reason = machine.handle(event) {
            burst(reason)
        }
    }

    /// A lock request whose first copy has `seq` `firstSeq` (spec §11.3).
    private func markLockSent(firstSeq: UInt64, lockNow: Bool) {
        guard channel != nil else { return }
        lockTracker.sent(session: machine.session, firstSeq: firstSeq, nowMs: Self.nowMs(), isLockNow: lockNow)
        lockProblemAt = nil
    }

    /// Logs a new lock outcome, and notifies when the PC did not lock or never said.
    private func report(_ outcome: LockRequestTracker.Outcome) {
        switch outcome {
        case .pending:
            return
        case .confirmed:
            AppLog.info("Peer Lock: the PC confirmed that it locked")
            lockProblemAt = nil
        case .paused:
            AppLog.info("Peer Lock: the PC did not lock because it is paused")
            lockProblemAt = nil
        case .failed:
            lockProblemAt = Date()
            AppLog.event("Peer Lock: the PC reports that it did NOT lock")
            Notifier.post(
                title: "The Windows PC did not lock",
                body: "MacBook Lock told \(settings.peerHost) to lock, but it reports that it is still unlocked."
            )
        case .unconfirmed:
            lockProblemAt = Date()
            AppLog.event("Peer Lock: the PC did not confirm that it locked")
            Notifier.post(
                title: "Windows PC lock not confirmed",
                body: "MacBook Lock told \(settings.peerHost) to lock, but got no answer saying that it locked."
            )
        }
    }

    /// Three copies, each with its own `seq` (spec §8.5).
    private func burst(_ reason: PeerReason) {
        guard channel != nil else { return }
        for offset in PeerTiming.burstOffsetsMs {
            if offset == 0 {
                send(reason)
            } else {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(offset))
                    self?.send(reason)
                }
            }
        }
    }

    private func send(_ reason: PeerReason) {
        guard let channel, let key else { return }
        let payload = machine.nextPayload(reason: reason, nowMs: Self.nowMs())
        do {
            channel.send(try PeerFrame.seal(
                type: .state, senderID: settings.peerMacID, payload: try payload.encodedPadded(), key: key
            ))
        } catch {
            AppLog.warning("Peer Lock: could not encode a message: \(error)")
        }
    }

    /// At most `bytes` of UTF-8, cut at a character boundary.
    static func truncated(_ text: String, bytes: Int) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + character.utf8.count <= bytes else { break }
            result.append(character)
        }
        return result.isEmpty ? "Mac" : result
    }

    static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}

// MARK: - ACKs and heartbeat

extension PeerLinkService {
    private func receiveAck(_ datagram: Data) {
        guard let key, let agentID = settings.peerAgentID,
            let ack = Self.openAck(datagram, from: agentID, key: key, session: machine.session),
            ack.ackSeq <= machine.seq, ack.ackSeq > lastAckSeq
        else { return }
        lastAckSeq = ack.ackSeq
        let now = Date()
        lastAck = now
        pcLocked = ack.pcStatus.locked
        let paused = ack.pcStatus.isPaused(nowMs: Self.nowMs())
        pcPausedUntil = paused ? ack.pcStatus.pausedUntil.map { Date(timeIntervalSince1970: Double($0) / 1_000) } : nil
        if let address = channel?.remoteIP, address != settings.peerLastAddress, !useLastAddress {
            settings.peerLastAddress = address
        }

        if let outcome = lockTracker.received(ack, nowMs: Self.nowMs()) { report(outcome) }
        updateStatus()
    }

    /// An ACK that opens under `key`, from `agentID`, for our `session`, within the skew window.
    static func openAck(_ datagram: Data, from agentID: UUID, key: SymmetricKey, session: String) -> AckPayload? {
        guard let header = try? PeerFrame.parseHeader(datagram), header.type == .ack, header.senderID == agentID,
            let plaintext = try? PeerFrame.open(datagram, key: key),
            let ack = PeerJSON.decode(AckPayload.self, from: plaintext), ack.isValid, ack.ackSession == session,
            abs(Double(ack.timestamp) / 1_000 - Date().timeIntervalSince1970) <= skewWindow
        else { return nil }
        return ack
    }

    // MARK: - Heartbeat

    private func tick() {
        if channel?.hasFailed == true { openChannel() }
        send(.heartbeat)
        if let outcome = lockTracker.tick(nowMs: Self.nowMs(), intervalMs: machine.intervalMs) { report(outcome) }
        updateStatus()
        guard status == .notResponding, let channel else { return }
        // Try the other address now and then: the name may not resolve, or the PC got a new IP.
        let silentFor = Date().timeIntervalSince(max(channel.created, lastAck ?? .distantPast))
        if silentFor > Double(PeerTiming.notRespondingMs(intervalMs: machine.intervalMs)) / 1_000,
            !settings.peerLastAddress.isEmpty, settings.peerLastAddress != settings.peerHost {
            useLastAddress.toggle()
            openChannel()
        }
    }

    /// A failed or unconfirmed lock, while it is recent and the PC has not reported being locked.
    private var lockProblem: LinkStatus? {
        guard let at = lockProblemAt, Date().timeIntervalSince(at) < Self.lockProblemShownFor, pcLocked != true
        else { return nil }
        switch lockTracker.outcome {
        case .failed: return .lockFailed
        case .unconfirmed: return .lockUnconfirmed
        default: return nil
        }
    }

    private func updateStatus() {
        guard channel != nil else {
            if status != .off { status = .off }
            return
        }
        let limit = Double(PeerTiming.notRespondingMs(intervalMs: machine.intervalMs)) / 1_000
        let next: LinkStatus
        if let problem = lockProblem {
            next = problem
        } else if let lastAck, Date().timeIntervalSince(lastAck) <= limit {
            if let until = pcPausedUntil, until > Date() {
                next = .paused(until: until)
            } else {
                next = .responding
            }
        } else if lastAck == nil, let channel, Date().timeIntervalSince(channel.created) <= limit {
            next = .connecting
        } else {
            next = .notResponding
        }
        if next != status {
            if next == .notResponding { AppLog.event("Peer Lock: the PC is not responding") }
            if case .paused(let until) = next, !(status.isPaused) {
                AppLog.info("Peer Lock: the PC is paused until \(until.formatted(date: .omitted, time: .shortened))")
            }
            if next == .responding, status == .notResponding || status == .connecting {
                AppLog.info("Peer Lock: the PC is responding")
            }
            status = next
        }
    }

}

extension PeerLinkService {
    /// Called from PeerPairing.swift when pairing starts or ends.
    func pairingChanged() {
        updateActivity()
    }
}
