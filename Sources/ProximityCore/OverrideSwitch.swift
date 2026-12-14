import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// An emergency off switch: while a file *or folder* with a special name exists in a given
/// directory (iCloud Drive by default), the app must not lock the screen automatically.
///
/// Meant as an escape hatch should a bug lock the Mac over and over: create a folder named
/// `MacBookLock-disable` in iCloud Drive from an iPhone (Files app) or another computer, and it
/// syncs to the Mac within moments.
public struct OverrideSwitch: Sendable {
    public enum State: Equatable, Sendable {
        /// No override: locking is allowed.
        case inactive
        /// The override exists at this path: do not lock.
        case active(path: String)
        /// The directory could not be checked (iCloud Drive off, or no permission).
        case unreadable(reason: String)
    }

    public static let name = "MacBookLock-disable"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Mobile Documents/com~apple~CloudDocs`, the root of iCloud Drive.
    public static var iCloudDriveDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    /// The names that count. A file that iCloud has not downloaded yet can show up as
    /// `.name.icloud` on older macOS versions.
    public static var candidateNames: [String] { [name, ".\(name).icloud"] }

    /// Checks the file system right now. Cheap: a few `stat` calls.
    public func check() -> State {
        switch Self.exists(directory.path) {
        case .failure(let reason):
            return .unreadable(reason: "\(directory.path): \(reason)")
        case .success(false):
            return .unreadable(reason: "\(directory.path) does not exist")
        case .success(true):
            break
        }
        for candidate in Self.candidateNames {
            let path = directory.appendingPathComponent(candidate).path
            switch Self.exists(path) {
            case .success(true): return .active(path: path)
            case .success(false): continue
            case .failure(let reason): return .unreadable(reason: "\(path): \(reason)")
            }
        }
        return .inactive
    }

    private struct StatError: Error { let reason: String }

    /// true / false when known, an error when the answer is unknown (for example EPERM).
    private static func exists(_ path: String) -> Result<Bool, StatError> {
        var info = stat()
        if stat(path, &info) == 0 { return .success(true) }
        let code = errno
        if code == ENOENT || code == ENOTDIR { return .success(false) }
        return .failure(StatError(reason: String(cString: strerror(code))))
    }
}

extension OverrideSwitch.State {
    /// Only an override that is known to exist blocks locking. When the directory cannot be
    /// read the app keeps protecting the Mac, and shows a warning instead.
    public var blocksLocking: Bool {
        if case .active = self { return true }
        return false
    }
}
