import Foundation

/// Where the paired PC is: the name or address the user typed, with an optional port (spec §5).
public struct PeerHost: Equatable, Sendable {
    public static let defaultPort: UInt16 = 47_820

    public let host: String
    public let port: UInt16

    /// Accepts `pc`, `pc.local`, `192.168.1.20`, `pc:47821`, `fe80::1` and `[fe80::1]:47821`.
    /// A bare computer name gets `.local`, which Windows answers through its mDNS host name
    /// responder. Returns nil for anything else.
    public init?(_ text: String) {
        guard let (parsed, port) = Self.splitPort(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            Self.isValid(parsed)
        else { return nil }
        // A bare computer name: ask mDNS.
        let isName = !parsed.contains(":") && !parsed.contains(".")
        self.host = isName ? parsed + ".local" : parsed
        self.port = port
    }

    /// `host` and `port` from `host`, `host:port`, an IPv6 address, or `[ipv6]:port`.
    private static func splitPort(_ text: String) -> (String, UInt16)? {
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            guard host.contains(":") else { return nil }
            if rest.isEmpty { return (host, defaultPort) }
            guard rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()), port > 0 else { return nil }
            return (host, port)
        }
        guard text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") else {
            return (text, defaultPort)
        }
        guard let port = UInt16(text[text.index(after: colon)...]), port > 0 else { return nil }
        return (String(text[..<colon]), port)
    }

    private static func isValid(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253,
            host.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }),
            !host.hasPrefix("-"), !host.hasPrefix("."), !host.hasSuffix("-"), !host.contains("..")
        else { return false }
        if host.contains(":") {
            // IPv6: hex digits and colons, then an optional zone after `%`.
            let address = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)[0]
            return address.allSatisfy { $0.isHexDigit || $0 == ":" }
        }
        return !host.contains("%")
    }

    /// `host:port`, with brackets around an IPv6 address.
    public var text: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private static let allowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.:%"
    )
}
