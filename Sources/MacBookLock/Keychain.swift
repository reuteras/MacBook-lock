import Foundation
import Security

/// Generic passwords in the login keychain. Used for the Pushover keys, which should not sit
/// in plain text in the preferences file.
enum Keychain {
    private static let service = "io.github.reuteras.MacBookLock"

    static func read(_ account: String) -> String? {
        readData(account: account, service: service, what: account).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// One generic password item; `what` names it in the log.
    private static func readData(account: String, service: String, what: String) -> Data? {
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
                AppLog.warning("Could not read \(what) from the keychain: \(message(status))")
            }
            return nil
        }
        return data
    }

    /// Stores the value, replacing any earlier one. An empty value removes the item.
    /// The old value stays in place if the new one cannot be saved.
    @discardableResult
    static func write(_ value: String, account: String) -> Bool {
        guard !value.isEmpty else {
            delete(account)
            return true
        }
        let saved = store(
            Data(value.utf8),
            query: [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ],
            attributes: [kSecAttrLabel as String: "MacBook Lock (\(account))"]
        )
        if let saved { AppLog.warning("Could not save \(account) in the keychain: \(saved)") }
        return saved == nil
    }

    /// Updates the item in place, or adds it if there is none. Never deletes first, so a failure
    /// leaves the earlier value. Returns nil on success, otherwise the error message.
    private static func store(_ data: Data, query: [String: Any], attributes: [String: Any]) -> String? {
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return nil }
        guard update == errSecItemNotFound else { return message(update) }
        var item = query
        for (key, value) in attributes { item[key] = value }
        item[kSecValueData as String] = data
        let add = SecItemAdd(item as CFDictionary, nil)
        return add == errSecSuccess ? nil : message(add)
    }

    static func delete(_ account: String, service: String = service) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Peer Lock keys

    /// Pairing keys for Peer Lock, apart from the Pushover items (spec §9.7).
    static let peerService = "io.github.reuteras.MacBookLock.peer"

    static func readPeerKey(account: String) -> Data? {
        readData(account: account, service: peerService, what: "the Peer Lock key")
    }

    /// Stores the pairing key on this Mac only: never synced to iCloud Keychain.
    @discardableResult
    static func writePeerKey(_ key: Data, account: String) -> Bool {
        let saved = store(
            key,
            query: [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: peerService,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: false
            ],
            attributes: [
                kSecAttrLabel as String: "MacBook Lock (Peer Lock key)",
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
        )
        if let saved { AppLog.warning("Could not save the Peer Lock key in the keychain: \(saved)") }
        return saved == nil
    }

    private static func message(_ status: OSStatus) -> String {
        let text = SecCopyErrorMessageString(status, nil) as String?
        return "\(text ?? "error") (\(status))"
    }
}
