import Foundation
import Security

/// Minimal Keychain wrapper for API keys and the Supabase session.
///
/// v2.4 hardening: items are saved as synchronizable (iCloud Keychain),
/// so the session and keys can survive the app being deleted and
/// reinstalled, as long as iCloud Keychain is on for the device.
/// Loads and deletes match both synchronizable and older
/// non-synchronizable items, so upgrading from earlier versions
/// keeps the existing login.
enum KeychainStore {
    private static let service = "com.jaydenso.livetranslate"

    private static func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    static func save(_ value: String, for key: String) {
        let data = Data(value.utf8)
        // Remove both the old non-synchronizable item and any
        // synchronizable one, so exactly one item remains.
        var deleteQuery = baseQuery(key)
        deleteQuery[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(deleteQuery as CFDictionary)
        var attrs = baseQuery(key)
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attrs[kSecAttrSynchronizable as String] = true
        let status = SecItemAdd(attrs as CFDictionary, nil)
        if status != errSecSuccess {
            // Fall back to a plain local item so saving never fails
            // outright (e.g. iCloud Keychain unavailable).
            var fallback = baseQuery(key)
            fallback[kSecValueData as String] = data
            fallback[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(fallback as CFDictionary, nil)
        }
    }

    static func load(_ key: String) -> String? {
        var query = baseQuery(key)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(_ key: String) {
        var query = baseQuery(key)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(query as CFDictionary)
    }
}
