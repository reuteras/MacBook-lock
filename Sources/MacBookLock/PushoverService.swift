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
    /// Why the last check or alert did not reach Pushover; nil once one gets through.
    private(set) var connectionProblem: String?

    /// The code hash of the last build that reached Pushover. A firewall such as Little Snitch
    /// asks again for every new build of an ad-hoc signed app, because it is a new hash.
    private static let checkedBuildKey = "pushoverCheckedCodeHash"

    /// Waits before the second and third attempts when the network or Pushover fails.
    private nonisolated static let retryDelays: [Duration] = [.seconds(5), .seconds(30)]

    init() {
        appToken = Keychain.read(Account.appToken) ?? ""
        userKey = Keychain.read(Account.userKey) ?? ""
    }

    var hasKeys: Bool { Pushover.isValidKey(appToken) && Pushover.isValidKey(userKey) }

    /// Saves both keys in the keychain. Returns false if the keychain refused; the keys in use
    /// and in the keychain then stay as they were, so they still match after a restart.
    func saveKeys(appToken: String, userKey: String) -> Bool {
        let token = appToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = userKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Keychain.write(token, account: Account.appToken) else {
            AppLog.warning("Pushover keys could not be saved in the keychain; the old keys are kept")
            return false
        }
        guard Keychain.write(user, account: Account.userKey) else {
            // Put the old token back, so the keychain does not hold a mismatched pair.
            Keychain.write(self.appToken, account: Account.appToken)
            AppLog.warning("Pushover keys could not be saved in the keychain; the old keys are kept")
            return false
        }
        self.appToken = token
        self.userKey = user
        AppLog.info("Pushover keys saved in the keychain")
        return true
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
        let outcome = await Self.post(body, to: Pushover.endpoint, timeout: 20, retry: retry)
        switch outcome {
        case .sent: AppLog.info("Pushover sent: \(message.title)")
        case .rejected, .failed: AppLog.warning("Pushover not sent (\(message.title)): \(Self.describe(outcome))")
        }
        record(outcome, problem: "the last alert was not sent")
        return outcome
    }

    /// On the first launch of a new build, checks once that Pushover can be reached, without
    /// sending a notification. Run right after an update, so a firewall asks about the new
    /// build while you are at the Mac, not when the first real alert must go out.
    func checkIfNewBuild() {
        guard hasKeys, let build = UpdateInstaller.ownCodeHash() else { return }
        guard UserDefaults.standard.string(forKey: Self.checkedBuildKey) != build else { return }
        AppLog.info("New build \(build.prefix(12)): checking that Pushover can be reached")
        Task {
            // A firewall prompt holds the connection until it is answered: allow two minutes.
            let outcome = await Self.post(
                Pushover.validationBody(token: appToken, user: userKey),
                to: Pushover.validateEndpoint, timeout: 120, retry: true
            )
            if outcome == .sent {
                AppLog.info("Pushover reachable from this build; keys valid")
            } else {
                AppLog.warning("Pushover check after update failed: \(Self.describe(outcome))")
            }
            record(outcome, problem: "Pushover could not be reached since this version was installed")
        }
    }

    /// Remembers whether Pushover was reached, for the warning in the menu and in Settings.
    private func record(_ outcome: Pushover.Outcome, problem: String) {
        if outcome == .sent {
            connectionProblem = nil
            if let build = UpdateInstaller.ownCodeHash() {
                UserDefaults.standard.set(build, forKey: Self.checkedBuildKey)
            }
        } else {
            connectionProblem = "\(problem): \(Self.describe(outcome))"
        }
    }

    nonisolated static func describe(_ outcome: Pushover.Outcome) -> String {
        switch outcome {
        case .sent: return "sent"
        case .rejected(let reason): return "refused by Pushover: \(reason)"
        case .failed(let reason): return reason
        }
    }

    /// Posts the body, retrying network and server errors twice if `retry` is true.
    private nonisolated static func post(
        _ body: Data, to endpoint: String, timeout: TimeInterval, retry: Bool
    ) async -> Pushover.Outcome {
        var outcome = await post(body, to: endpoint, timeout: timeout)
        for delay in retryDelays where retry && outcome.shouldRetry {
            AppLog.warning("Pushover attempt failed (\(describe(outcome))); trying again in \(delay)")
            try? await Task.sleep(for: delay)
            outcome = await post(body, to: endpoint, timeout: timeout)
        }
        return outcome
    }

    private nonisolated static func post(
        _ body: Data, to endpoint: String, timeout: TimeInterval
    ) async -> Pushover.Outcome {
        guard let url = URL(string: endpoint) else { return .rejected("Invalid endpoint") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (bytes, response) = try await session.bytes(for: request)
            var data = Data()
            for try await byte in bytes {
                guard data.count < maxResponseSize else { return .failed("The answer from Pushover is too large") }
                data.append(byte)
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            return Pushover.outcome(statusCode: statusCode, body: data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Pushover answers with a few hundred bytes of JSON.
    private nonisolated static let maxResponseSize = 64 * 1024

    /// The requests carry the keys, so they go only to the Pushover address: redirects are
    /// refused (the 3xx answer then counts as a failure). No cookies or cache are kept.
    private nonisolated static let session = URLSession(
        configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil
    )
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
