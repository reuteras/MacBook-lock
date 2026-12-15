import Foundation
import Security

/// Generic passwords in the login keychain. Used for the Pushover keys, which should not sit
/// in plain text in the preferences file.
enum Keychain {
    private static let service = "io.github.reuteras.MacBookLock"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound {
                AppLog.warning("Could not read \(account) from the keychain: \(message(status))")
            }
            return nil
        }
        return String(bytes: data, encoding: .utf8)
    }

    /// Stores the value, replacing any earlier one. An empty value removes the item.
    @discardableResult
    static func write(_ value: String, account: String) -> Bool {
        delete(account)
        guard !value.isEmpty else { return true }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "MacBook Lock (\(account))",
            kSecValueData as String: Data(value.utf8)
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            AppLog.warning("Could not save \(account) in the keychain: \(message(status))")
            return false
        }
        return true
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func message(_ status: OSStatus) -> String {
        let text = SecCopyErrorMessageString(status, nil) as String?
        return "\(text ?? "error") (\(status))"
    }
}
