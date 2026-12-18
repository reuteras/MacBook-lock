import Foundation
import PeerLink

/// The outcome of lock requests to the PC (spec §11.3): log lines, notifications and the
/// status shown for a failed or unconfirmed lock. The tracking itself is `LockRequestTracker`.
extension PeerLinkService {
    /// Logs a new lock outcome, and notifies when the PC did not lock or never said.
    func report(_ outcome: LockRequestTracker.Outcome) {
        switch outcome {
        case .pending:
            return
        case .confirmed:
            AppLog.info(lockProblemAt == nil
                ? "Peer Lock: the PC confirmed that it locked"
                : "Peer Lock: the PC reports that it locked after all")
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

    /// A failed or unconfirmed lock, while it is recent and the PC has not reported being locked.
    var lockProblem: LinkStatus? {
        guard let since = lockProblemAt, Date().timeIntervalSince(since) < Self.lockProblemShownFor, pcLocked != true
        else { return nil }
        switch lockTracker.outcome {
        case .failed: return .lockFailed
        case .unconfirmed: return .lockUnconfirmed
        default: return nil
        }
    }
}
