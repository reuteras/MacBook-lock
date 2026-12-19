import AppKit
import Foundation

/// Locks the screen and tells whether it is locked.
@MainActor
enum ScreenLocker {
    private typealias LockFunction = @convention(c) () -> Int32

    /// `SACLockScreenImmediate` in the private login framework is what the
    /// Control-Command-Q shortcut and the Apple menu's "Lock Screen" use. It locks at once,
    /// whatever the "Require password after sleep" setting.
    private static let lockFunction: LockFunction? = {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let handle = dlopen(path, RTLD_NOW) else { return nil }
        guard let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: LockFunction.self)
    }()

    /// False if this macOS no longer has the immediate lock and only the display-sleep
    /// fallback is left, which locks only with "Require password … Immediately".
    static var canLockImmediately: Bool { lockFunction != nil }

    static func lock() {
        if let lockFunction {
            let result = lockFunction()
            if result != 0 { AppLog.warning("SACLockScreenImmediate returned \(result)") }
            return
        }
        sleepDisplay()
    }

    /// Put the display to sleep. This locks only if "Require password after screen saver
    /// begins or display is turned off" is set to "Immediately".
    static func sleepDisplay() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        do {
            try process.run()
        } catch {
            AppLog.warning("Could not run pmset displaysleepnow: \(error.localizedDescription)")
        }
    }

    /// Whether the login window is currently covering the session. Asked from the window
    /// server, so other apps cannot fake it (unlike the screenIsLocked notifications).
    static var isLocked: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (info["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Asks the window server, which other apps cannot fake, until the screen shows as locked or
    /// `limit` has passed. Returns as soon as it is locked, so an unlock by the user right
    /// afterwards (which needs Touch ID or the password) is never mistaken for a failure.
    @MainActor
    static func waitUntilLocked(within limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while clock.now < deadline {
            if isLocked { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return isLocked
    }
}
