import CryptoKit
import Foundation
import PeerLink

/// What the pairing sheet shows (spec §9.2).
enum PairingProgress: Equatable {
    case contacting(host: String)
    /// Both sides derived the key; the user compares this code with the PC's.
    case compare(code: String)
    /// The user confirmed here; waiting for the PC's user to confirm too.
    case waitingForPC
    case paired
    case failed(String)

    var isInProgress: Bool {
        switch self {
        case .contacting, .compare, .waitingForPC: true
        case .paired, .failed: false
        }
    }
}

/// One pairing attempt. Uses its own socket: the link to an already paired PC keeps working
/// until the new pairing completes.
struct PairingSession {
    var initiator: PairingInitiator
    var channel: PeerChannel
    let address: PeerHost
    let hostText: String
    /// The end of the pairing window, on a clock that system clock changes do not move.
    let deadline = ContinuousClock.now + .milliseconds(PeerTiming.pairingWindowMs)
    var timer: Timer?
    var result: PairingResult?
    var userConfirmed = false
    /// `seq` of every PAIR_CONFIRM sent; the agent's ACK must name one of them.
    var confirmSeqs: Set<UInt64> = []
}

extension PeerLinkService {
    /// Starts pairing with the PC at `hostText`. Returns a message for the user when the
    /// input cannot be used.
    func startPairing(hostText: String) -> String? {
        guard settings.peerLockEnabled else { return "Turn on Peer Lock first." }
        let trimmed = hostText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = PeerHost(trimmed) else {
            return "Enter the PC's name or IP address as the PC shows it, for example DESKTOP-1234 or 192.168.1.20."
        }
        cancelPairing()
        let channel = PeerChannel(address: address)
        channel.onDatagram = { [weak self] datagram in self?.receivePairing(datagram) }
        var session = PairingSession(
            initiator: PairingInitiator(senderID: settings.peerMacID), channel: channel, address: address,
            hostText: trimmed
        )
        session.timer = Timer.scheduledTimer(
            withTimeInterval: Double(PeerTiming.pairingRetransmitMs) / 1_000, repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pairingTick() }
        }
        channel.send(session.initiator.hello)
        pairingSession = session
        pairing = .contacting(host: address.text)
        AppLog.info("Peer Lock: pairing with \(address.text)")
        pairingChanged()
        return nil
    }

    /// The user's answer to "do the codes match?".
    func confirmCode(_ matches: Bool) {
        guard var session = pairingSession, !pairingExpired(session), session.result != nil, !session.userConfirmed
        else { return }
        guard matches else {
            return failPairing(
                "The codes were different, so nothing was paired. Someone on the network may have "
                    + "tried to intercept the pairing. Try again, and check the codes carefully.",
                log: "the user reported that the codes differ"
            )
        }
        session.userConfirmed = true
        pairingSession = session
        pairing = .waitingForPC
        sendConfirm()
    }

    /// Stops a pairing in progress; an earlier pairing stays as it was.
    func cancelPairing() {
        guard pairingSession != nil else { return }
        closePairing()
        pairing = nil
        AppLog.info("Peer Lock: pairing cancelled")
    }

    // MARK: - Private

    private func closePairing() {
        pairingSession?.timer?.invalidate()
        pairingSession?.channel.cancel()
        pairingSession = nil
        pairingChanged()
    }

    private func failPairing(_ message: String, log: String) {
        AppLog.warning("Peer Lock: pairing failed: \(log)")
        closePairing()
        pairing = .failed(message)
    }

    /// Resends the current message every second (spec §9.3) and enforces the time limit.
    private func pairingTick() {
        guard var session = pairingSession, !pairingExpired(session) else { return }
        if session.channel.hasFailed {
            // The PC was not listening yet (its pairing window was not open): new socket.
            session.channel.cancel()
            session.channel = PeerChannel(address: session.address)
            session.channel.onDatagram = { [weak self] datagram in self?.receivePairing(datagram) }
            pairingSession = session
        }
        if let reveal = session.initiator.reveal {
            session.channel.send(reveal)
            if session.userConfirmed { sendConfirm() }
        } else {
            session.channel.send(session.initiator.hello)
        }
    }

    /// Fails the pairing once its window has passed. Checked before every step, not only on the
    /// one-second timer, so nothing that arrives late is accepted.
    private func pairingExpired(_ session: PairingSession) -> Bool {
        guard ContinuousClock.now > session.deadline else { return false }
        failPairing(
            "Pairing timed out. Choose Pair with Mac… on the PC and finish within 2 minutes.",
            log: "timed out"
        )
        return true
    }

    private func receivePairing(_ datagram: Data) {
        guard var session = pairingSession, !pairingExpired(session), datagram.count > 5 else { return }
        switch datagram[datagram.startIndex + 5] {
        case PairingMessageType.key.rawValue:
            let first = session.result == nil
            do {
                session.result = try session.initiator.receiveKey(datagram)
            } catch {
                if error.abortsAttempt {
                    failPairing(
                        "Another device answered at the same time, so the pairing was stopped. Try again.",
                        log: "PAIR_KEY refused (\(error.rawValue))"
                    )
                }
                return
            }
            pairingSession = session
            if first, let result = session.result, let reveal = session.initiator.reveal {
                session.channel.send(reveal)
                pairing = .compare(code: result.displayCode)
                AppLog.info("Peer Lock: key exchange done; waiting for the codes to be compared")
            }
        case PeerMessageType.ack.rawValue:
            guard session.userConfirmed, let result = session.result,
                let ack = Self.openAck(datagram, from: result.peerID, key: result.key, session: machine.session),
                session.confirmSeqs.contains(ack.ackSeq)
            else { return }
            completePairing(result, hostText: session.hostText, address: session.channel.remoteIP)
        default:
            return
        }
    }

    /// PAIR_CONFIRM under the new key, from the same session as the STATE messages that follow,
    /// so the agent's replay guard carries over (spec §8.7).
    private func sendConfirm() {
        guard let session = pairingSession, let result = session.result else { return }
        let payload = machine.nextPayload(reason: .pairConfirm, nowMs: Self.nowMs(), peerName: macName)
        do {
            let frame = try PeerFrame.seal(
                type: .pairConfirm, senderID: settings.peerMacID, payload: try payload.encodedPadded(), key: result.key
            )
            pairingSession?.confirmSeqs.insert(payload.seq)
            session.channel.send(frame)
        } catch {
            AppLog.warning("Peer Lock: could not encode PAIR_CONFIRM: \(error)")
        }
    }

    /// Both users confirmed and the PC proved it holds the key: store it (spec §9.2 step 4).
    private func completePairing(_ result: PairingResult, hostText: String, address: String?) {
        let keyData = result.key.withUnsafeBytes { Data($0) }
        guard Keychain.writePeerKey(keyData, account: result.peerID.uuidString) else {
            return failPairing("Could not save the key in the keychain. See the log.", log: "keychain write failed")
        }
        if let old = settings.peerAgentID, old != result.peerID {
            Keychain.delete(old.uuidString, service: Keychain.peerService)
        }
        closePairing()
        settings.peerHost = hostText
        settings.peerLastAddress = address ?? ""
        settings.peerAgentID = result.peerID
        pairing = .paired
        AppLog.event("Peer Lock: paired with \(hostText)")
        restart()
    }
}
