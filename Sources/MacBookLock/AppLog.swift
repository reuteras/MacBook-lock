import Foundation
import os
import ProximityCore

/// Logs to both the unified system log (Console.app, `log stream`) and a plain text file at
/// `~/Library/Logs/MacBookLock/MacBookLock.log`.
enum AppLog {
    static let file = FileLog()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "MacBookLock",
        category: "app"
    )

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        file.write("INFO  \(message)")
    }

    static func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
        file.write("WARN  \(message)")
    }

    /// The events that matter most (a lock, a skipped lock) are logged at notice level so
    /// they stay in the system log, not only in memory.
    static func event(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        file.write("EVENT \(message)")
    }
}
