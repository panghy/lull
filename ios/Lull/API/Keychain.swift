import Foundation
import Observation
import Security

enum Keychain {
    static let service = "baby.lull.app"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Stores or removes the value. Returns false if the Keychain refused (for example before first unlock).
    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        let q = base(account)
        guard let value, let data = value.data(using: .utf8) else {
            let st = SecItemDelete(q as CFDictionary)
            return st == errSecSuccess || st == errSecItemNotFound
        }
        // This device only: a restored backup on another phone must not reuse this phone's session.
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let st = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if st == errSecSuccess { return true }
        if st != errSecItemNotFound {
            // An item with other attributes (for example the old accessibility class): replace it.
            SecItemDelete(q as CFDictionary)
        }
        return SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    enum Read: Equatable { case value(String), missing, unavailable }

    static func read(_ account: String) -> Read {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess:
            guard let d = out as? Data, let s = String(data: d, encoding: .utf8) else { return .missing }
            return .value(s)
        case errSecItemNotFound: return .missing
        default: return .unavailable // errSecInteractionNotAllowed before first unlock, and the like
        }
    }

    static func get(_ account: String) -> String? {
        if case .value(let s) = read(account) { return s }
        return nil
    }
}

/// Where the session token is kept. The Keychain in the app; a fake in tests.
protocol TokenVault {
    @discardableResult func set(_ value: String?, for account: String) -> Bool
    func read(_ account: String) -> Keychain.Read
}

struct KeychainVault: TokenVault {
    func set(_ value: String?, for account: String) -> Bool { Keychain.set(value, for: account) }
    func read(_ account: String) -> Keychain.Read { Keychain.read(account) }
}

/// The device token for the API. Kept in the Keychain so it survives reinstalls of the cache.
@Observable
final class SessionStore {
    @ObservationIgnored private let account = "session-token"
    @ObservationIgnored private let useKeychain: Bool
    @ObservationIgnored private let vault: TokenVault
    /// The Keychain could not be read yet (the process started before first unlock). Retried by `reloadIfNeeded()`.
    @ObservationIgnored private var unreadable = false
    /// The last save or delete did not reach the Keychain. Retried by `reloadIfNeeded()`, so a sign-out is not
    /// undone by an old token that comes back at the next launch.
    @ObservationIgnored private var unsynced = false
    private var memory: String?

    init(useKeychain: Bool = true, vault: TokenVault = KeychainVault()) {
        self.useKeychain = useKeychain
        self.vault = vault
        if useKeychain { load() }
    }

    var token: String? {
        get { memory }
        set {
            memory = newValue
            unreadable = false
            if useKeychain { unsynced = !vault.set(newValue, for: account) }
        }
    }

    /// True while the Keychain does not hold what `token` says.
    var keychainOutOfSync: Bool { unsynced }

    /// Reads the Keychain again if the first read failed, and writes the token again if the last write failed.
    /// Call when the app becomes active or a notification action arrives.
    func reloadIfNeeded() {
        guard useKeychain else { return }
        if unsynced { unsynced = !vault.set(memory, for: account) }
        if unreadable && memory == nil { load() }
    }

    private func load() {
        switch vault.read(account) {
        case .value(let s): memory = s; unreadable = false
        case .missing: unreadable = false
        case .unavailable: unreadable = true
        }
    }
}
