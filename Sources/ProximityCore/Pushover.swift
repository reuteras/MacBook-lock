import Foundation

/// The parts of the Pushover message API (https://pushover.net/api) that do not need the
/// network: building a request body and reading the answer. Platform independent and tested.
public enum Pushover {
    public static let endpoint = "https://api.pushover.net/1/messages.json"
    /// Checks the application token and user key without sending a notification. Used to make
    /// a firewall such as Little Snitch ask about a new build while you are at the Mac.
    public static let validateEndpoint = "https://api.pushover.net/1/users/validate.json"

    /// How the notification is delivered, as Pushover's `priority` parameter.
    public enum Priority: Int, CaseIterable, Sendable {
        /// No sound or vibration.
        case quiet = -1
        case normal = 0
        /// Sounds even during the quiet hours set in the Pushover app.
        case high = 1

        public var label: String {
            switch self {
            case .quiet: return "Quiet"
            case .normal: return "Normal"
            case .high: return "High (ignores quiet hours)"
            }
        }
    }

    public struct Message: Equatable, Sendable {
        public var title: String
        public var text: String
        public var priority: Priority
        /// When the event happened. Pushover shows this time instead of the delivery time.
        public var date: Date?

        public init(title: String, text: String, priority: Priority = .normal, date: Date? = nil) {
            self.title = title
            self.text = text
            self.priority = priority
            self.date = date
        }
    }

    /// The outcome of one request.
    public enum Outcome: Equatable, Sendable {
        case sent
        /// Pushover refused the request (bad token or user key, for example). Sending it again
        /// will not help; Pushover asks clients not to retry these.
        case rejected(String)
        /// A server or network problem. Worth another try a little later.
        case failed(String)

        public var shouldRetry: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    /// Application tokens and user (or group) keys are 30 letters and digits.
    public static func isValidKey(_ key: String) -> Bool {
        key.count == 30 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The `application/x-www-form-urlencoded` body for a message.
    public static func formBody(token: String, user: String, message: Message) -> Data {
        var fields: [(String, String)] = [
            ("token", token),
            ("user", user),
            ("title", message.title),
            ("message", message.text),
            ("priority", String(message.priority.rawValue))
        ]
        if let date = message.date {
            fields.append(("timestamp", String(Int(date.timeIntervalSince1970))))
        }
        let body = fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
        return Data(body.utf8)
    }

    /// The body for `validateEndpoint`. The answer is read with `outcome(statusCode:body:)`:
    /// `.sent` means the keys are valid and Pushover could be reached.
    public static func validationBody(token: String, user: String) -> Data {
        let body = [("token", token), ("user", user)].map { "\(encode($0.0))=\(encode($0.1))" }
        return Data(body.joined(separator: "&").utf8)
    }

    /// Reads Pushover's answer. Success is HTTP 200 with `"status": 1`; a 4xx answer lists what
    /// was wrong in `errors`; a 5xx answer is a server problem.
    public static func outcome(statusCode: Int, body: Data) -> Outcome {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let status = json?["status"] as? Int
        if statusCode == 200, status == 1 { return .sent }
        if (400 ..< 500).contains(statusCode) {
            let errors = json?["errors"] as? [String] ?? []
            return .rejected(errors.isEmpty ? "HTTP \(statusCode)" : errors.joined(separator: "; "))
        }
        return .failed("HTTP \(statusCode)")
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}
