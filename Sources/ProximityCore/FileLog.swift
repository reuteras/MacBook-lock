import Foundation

/// Appends timestamped lines to a text file and keeps it from growing forever: when the file
/// passes `maxBytes` it is renamed to `<name>.1` (replacing an older one) and a new file starts.
public final class FileLog: @unchecked Sendable {
    public let url: URL
    public let maxBytes: Int

    private let queue = DispatchQueue(label: "MacBookLock.FileLog")
    private let formatter: DateFormatter

    /// `~/Library/Logs/MacBookLock/MacBookLock.log`, which Console.app lists under "Log Reports".
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/MacBookLock/MacBookLock.log")
    }

    public init(url: URL = FileLog.defaultURL, maxBytes: Int = 1_000_000) {
        self.url = url
        self.maxBytes = max(1, maxBytes)
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS ZZZZZ"
    }

    public var rotatedURL: URL { url.appendingPathExtension("1") }

    /// Write one line. Thread-safe; returns once the line is on disk.
    public func write(_ message: String, date: Date = Date()) {
        queue.sync {
            // DateFormatter is not documented as thread-safe: only use it on the queue.
            let line = "\(formatter.string(from: date)) \(message)\n"
            do {
                try append(Data(line.utf8))
            } catch {
                // Logging must never take the app down. Nothing else sensible to do here.
            }
        }
    }

    private func append(_ data: Data) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        if size > 0, size + data.count > maxBytes {
            try? manager.removeItem(at: rotatedURL)
            try manager.moveItem(at: url, to: rotatedURL)
        }

        if !manager.fileExists(atPath: url.path) {
            try data.write(to: url)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }
}
