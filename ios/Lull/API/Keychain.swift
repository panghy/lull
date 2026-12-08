import Foundation
import Security

enum Keychain {
    static let service = "baby.lull.app"

    static func set(_ value: String?, for account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// The device token for the API. Kept in the Keychain so it survives reinstalls of the cache.
final class SessionStore {
    private let account = "session-token"
    private var memory: String?
    private let useKeychain: Bool
    init(useKeychain: Bool = true) { self.useKeychain = useKeychain; memory = useKeychain ? Keychain.get(account) : nil }
    var token: String? {
        get { memory }
        set { memory = newValue; if useKeychain { Keychain.set(newValue, for: account) } }
    }
}
