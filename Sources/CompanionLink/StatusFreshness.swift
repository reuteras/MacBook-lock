import Foundation

/// Decides whether a `MacStatus` is still current (companion spec §7.3).
///
/// A status is fresh while its age is below 2 × the heartbeat interval + 2 minutes: one
/// heartbeat may be lost without the Mac being reported as gone. The age comes from the
/// CloudKit server's modification date of the record, never from the Mac's own `updated_at`,
/// so a Mac with a wrong clock cannot make old data look current.
public enum StatusFreshness {
    /// Slack on top of two heartbeats.
    public static let grace: TimeInterval = 2 * 60
    /// The heartbeat interval a status may claim is clamped to this range, so a corrupt or
    /// hostile value cannot keep a dead Mac "fresh" for days.
    public static let heartbeatRange: ClosedRange<TimeInterval> = 60...3_600

    /// The age up to which a status with this heartbeat interval counts as fresh.
    public static func limit(heartbeatSeconds: Int) -> TimeInterval {
        let heartbeat = min(max(TimeInterval(heartbeatSeconds), heartbeatRange.lowerBound), heartbeatRange.upperBound)
        return 2 * heartbeat + grace
    }

    /// Whether a status last modified at `modifiedAt` (server time) is fresh at `now`.
    ///
    /// A modification date in the future (device clock behind the server) counts as age zero.
    public static func isFresh(modifiedAt: Date, heartbeatSeconds: Int, now: Date) -> Bool {
        let age = max(0, now.timeIntervalSince(modifiedAt))
        return age < limit(heartbeatSeconds: heartbeatSeconds)
    }
}
