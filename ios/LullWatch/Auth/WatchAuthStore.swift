import Foundation
import Security

/// Where the Watch's device token lives: the watchOS Keychain. A fake in tests.
nonisolated protocol WatchTokenVault: Sendable {
    @discardableResult func set(_ value: String?) -> Bool
    func read() -> String?
}

/// What a read of the per-Watch key found (LUL-43). `locked` (before first unlock) is not `notFound`: a locked Keychain may well hold a
/// key, so nothing is generated or overwritten then.
nonisolated enum WatchKeyRead: Equatable, Sendable {
    case found(String)
    case notFound
    case locked
}

/// Where the Watch's own random `watchKey` lives (a second Keychain item next to the token). A fake in tests.
nonisolated protocol WatchKeyVault: Sendable {
    @discardableResult func setKey(_ value: String?) -> Bool
    func readKey() -> WatchKeyRead
}

/// The Watch Keychain item: service `baby.lull.app.watchkitapp`, this device only (`AfterFirstUnlockThisDeviceOnly`), never synced to
/// iCloud Keychain (`kSecAttrSynchronizable = false`). The token is never logged.
nonisolated struct WatchKeychainVault: WatchTokenVault, WatchKeyVault {
    static let service = "baby.lull.app.watchkitapp"
    static let account = "device-token"
    /// The per-Watch random UUID (LUL-43): this Watch only, never synced, never logged.
    static let keyAccount = "watch-key"

    let service: String
    init(service: String = WatchKeychainVault.service) { self.service = service }

    /// The query that finds the item (synchronizable off, so a synced twin is never matched or created).
    var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    /// The query that finds the `watch-key` item.
    var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: Self.keyAccount,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    /// Classifies a Keychain status for a key read: only a missing item is `notFound`; a locked Keychain or any other failure is `locked`.
    static func classifyKeyRead(status: OSStatus, data: Data?) -> WatchKeyRead {
        switch status {
        case errSecSuccess:
            guard let data, let s = String(data: data, encoding: .utf8) else { return .locked }
            return .found(s)
        case errSecItemNotFound: return .notFound
        default: return .locked   // errSecInteractionNotAllowed (before first unlock) and anything unexpected: never overwrite
        }
    }

    @discardableResult
    func setKey(_ value: String?) -> Bool {
        guard let value else {
            let st = SecItemDelete(keyQuery as CFDictionary)
            return st == errSecSuccess || st == errSecItemNotFound
        }
        SecItemDelete(keyQuery as CFDictionary)
        return SecItemAdd(keyQuery.merging(Self.attributes(for: value)) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    func readKey() -> WatchKeyRead {
        var q = keyQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        return Self.classifyKeyRead(status: st, data: out as? Data)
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
    private let keyVault: WatchKeyVault
    private let lock = NSLock()
    private var memory: String?
    private var memoryKey: String?

    init(vault: WatchTokenVault = WatchKeychainVault(), keyVault: WatchKeyVault? = nil) {
        self.vault = vault
        self.keyVault = keyVault ?? (vault as? WatchKeyVault) ?? WatchKeychainVault()
        memory = vault.read()
    }

    /// This Watch's random lowercase UUID (LUL-43), so one iPhone can tell its Watches apart. Generated lazily when the Keychain has no
    /// item; `nil` (never an ephemeral value, never an overwrite) while the Keychain is locked or a new key could not be stored.
    var watchKey: String? {
        lock.withLock {
            if let memoryKey { return memoryKey }
            switch keyVault.readKey() {
            case .found(let k):
                if let id = UUID(uuidString: k) { memoryKey = id.uuidString.lowercased(); return memoryKey }
                return generateKeyLocked()   // an unreadable-as-UUID item that did read: replace it
            case .notFound: return generateKeyLocked()
            case .locked: return nil
            }
        }
    }

    private func generateKeyLocked() -> String? {
        let k = UUID().uuidString.lowercased()
        guard keyVault.setKey(k) else { return nil }
        memoryKey = k
        return k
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
        lock.withLock {
            memory = nil; memoryKey = nil
            vault.set(nil)
            keyVault.setKey(nil)   // inside the lock: no concurrent read re-caches the old key; the next access mints a fresh one
        }
    }

    /// Reads the Keychain again after a failed first read (the process started before first unlock).
    func reloadIfNeeded() {
        if token == nil, let t = vault.read() { lock.withLock { memory = t } }
    }
}
