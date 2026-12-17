import Foundation
import Security

/// Where the Watch's device token lives: the watchOS Keychain. A fake in tests.
nonisolated protocol WatchTokenVault: Sendable {
    @discardableResult func set(_ value: String?) -> Bool
    func read() -> String?
}

/// The Watch Keychain item: service `baby.lull.app.watchkitapp`, this device only (`AfterFirstUnlockThisDeviceOnly`), never synced to
/// iCloud Keychain (`kSecAttrSynchronizable = false`). The token is never logged.
nonisolated struct WatchKeychainVault: WatchTokenVault {
    static let service = "baby.lull.app.watchkitapp"
    static let account = "device-token"

    let service: String
    init(service: String = WatchKeychainVault.service) { self.service = service }

    /// The query that finds the item (synchronizable off, so a synced twin is never matched or created).
    var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    /// The attributes a stored token carries.
    static func attributes(for token: String) -> [String: Any] {
        [kSecValueData as String: Data(token.utf8),
         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    @discardableResult
    func set(_ value: String?) -> Bool {
        guard let value else {
            let st = SecItemDelete(query as CFDictionary)
            return st == errSecSuccess || st == errSecItemNotFound
        }
        SecItemDelete(query as CFDictionary)
        return SecItemAdd(query.merging(Self.attributes(for: value)) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// The stored item's attributes (tests read the accessibility class and the sync flag back).
    func storedAttributes() -> [String: Any]? {
        var q = query
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? [String: Any]
    }
}

/// The Watch's device token (`lull_dt_*`), handed over once by the iPhone over WatchConnectivity.
nonisolated final class WatchAuthStore: @unchecked Sendable {
    private let vault: WatchTokenVault
    private let lock = NSLock()
    private var memory: String?

    init(vault: WatchTokenVault = WatchKeychainVault()) {
        self.vault = vault
        memory = vault.read()
    }

    var token: String? { lock.withLock { memory } }
    var hasToken: Bool { token != nil }

    /// Stores the token; false when the Keychain refused (the token is then kept for this run only).
    @discardableResult
    func store(_ token: String) -> Bool {
        lock.withLock { memory = token }
        return vault.set(token)
    }

    /// Forgets the token (sign-out, a 401).
    func wipe() {
        lock.withLock { memory = nil }
        vault.set(nil)
    }

    /// Reads the Keychain again after a failed first read (the process started before first unlock).
    func reloadIfNeeded() {
        if token == nil, let t = vault.read() { lock.withLock { memory = t } }
    }
}
