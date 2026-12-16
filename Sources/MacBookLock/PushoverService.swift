import Foundation
import ProximityCore

/// Sends notifications to the Pushover app on the iPhone and Apple Watch.
///
/// The keys are read from the keychain once, at launch, and kept in memory: a keychain
/// prompt must never appear (and wait) at the moment the Mac is being locked. Sending is
/// always started after the lock, so a slow network can never delay one.
@MainActor
@Observable
final class PushoverService {
    private enum Account {
        static let appToken = "pushover-app-token"
        static let userKey = "pushover-user-key"
    }

    private(set) var appToken: String
    private(set) var userKey: String

    /// Waits before the second and third attempts when the network or Pushover fails.
    private static let retryDelays: [Duration] = [.seconds(5), .seconds(30)]

    init() {
        appToken = Keychain.read(Account.appToken) ?? ""
        userKey = Keychain.read(Account.userKey) ?? ""
    }

    var hasKeys: Bool { Pushover.isValidKey(appToken) && Pushover.isValidKey(userKey) }

    /// Saves both keys in the keychain. Returns false if the keychain refused.
    func saveKeys(appToken: String, userKey: String) -> Bool {
        let token = appToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = userKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = Keychain.write(token, account: Account.appToken) && Keychain.write(user, account: Account.userKey)
        self.appToken = token
        self.userKey = user
        AppLog.info(saved ? "Pushover keys saved in the keychain" : "Pushover keys could not be saved in the keychain")
        return saved
    }

    /// Sends the message, retrying network and server errors twice unless `retry` is false
    /// (when quitting there is no time to wait). Logs every attempt.
    @discardableResult
    func send(_ message: Pushover.Message, retry: Bool = true) async -> Pushover.Outcome {
        guard hasKeys else {
            AppLog.warning("Pushover not sent (\(message.title)): application token or user key missing")
            return .rejected("Application token or user key is missing or not 30 characters")
        }
        let body = Pushover.formBody(token: appToken, user: userKey, message: message)
        var outcome = await Self.post(body)
        for delay in Self.retryDelays where retry && outcome.shouldRetry {
            AppLog.warning("Pushover attempt failed (\(Self.describe(outcome))); trying again in \(delay)")
            try? await Task.sleep(for: delay)
            outcome = await Self.post(body)
        }
        switch outcome {
        case .sent: AppLog.info("Pushover sent: \(message.title)")
        case .rejected, .failed: AppLog.warning("Pushover not sent (\(message.title)): \(Self.describe(outcome))")
        }
        return outcome
    }

    static func describe(_ outcome: Pushover.Outcome) -> String {
        switch outcome {
        case .sent: return "sent"
        case .rejected(let reason): return "refused by Pushover: \(reason)"
        case .failed(let reason): return reason
        }
    }

    private nonisolated static func post(_ body: Data) async -> Pushover.Outcome {
        guard let url = URL(string: Pushover.endpoint) else { return .rejected("Invalid endpoint") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            return Pushover.outcome(statusCode: statusCode, body: data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
