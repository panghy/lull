import Security
import XCTest
@testable import LullWatch

final class WatchAuthStoreTests: XCTestCase {
    func testKeychainItemIsThisDeviceOnlyAndNeverSynced() {
        let attrs = WatchKeychainVault.attributes(for: "lull_dt_x")
        XCTAssertEqual(attrs[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(attrs[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(WatchKeychainVault.service, "baby.lull.app.watchkitapp")
    }

    func testRealKeychainRoundTripKeepsTheAttributes() throws {
        let vault = WatchKeychainVault(service: "baby.lull.app.watchkitapp.tests.\(UUID().uuidString)")
        defer { vault.set(nil) }
        guard vault.set("lull_dt_test") else { throw XCTSkip("Keychain not available in this test host") }
        XCTAssertEqual(vault.read(), "lull_dt_test")
        let stored = try XCTUnwrap(vault.storedAttributes())
        XCTAssertEqual(stored[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(stored[kSecAttrSynchronizable as String] as? Bool ?? false, false)
        vault.set(nil)
        XCTAssertNil(vault.read())
    }

    func testStoreAndWipe() {
        let vault = MemoryVault()
        let auth = WatchAuthStore(vault: vault)
        XCTAssertFalse(auth.hasToken)
        auth.store("lull_dt_abc")
        XCTAssertEqual(WatchAuthStore(vault: vault).token, "lull_dt_abc")   // survives a relaunch
        auth.wipe()
        XCTAssertNil(auth.token); XCTAssertNil(vault.read())
    }

    func testReleaseClientIgnoresAnyBaseURLFromTheiPhone() {
        let hostile = "https://evil.example/api"
        XCTAssertEqual(WatchAPIClient.resolveBase(override: hostile, allowOverride: false), URL(string: "https://lull.family/api")!)
        XCTAssertEqual(WatchAPIClient.resolveBase(override: nil, allowOverride: false), WatchAPIClient.productionBase)
        // only a Debug build may be pointed elsewhere, and only at a real http(s) URL
        XCTAssertEqual(WatchAPIClient.resolveBase(override: hostile, allowOverride: true), URL(string: hostile)!)
        XCTAssertEqual(WatchAPIClient.resolveBase(override: "file:///etc/passwd", allowOverride: true), WatchAPIClient.productionBase)
    }

    @MainActor func testApplyAuthPinsProductionBaseInRelease() {
        let store = Fixture.store(signedIn: false)
        var acked = false
        store.acknowledgeAuth = { acked = true }
        store.applyAuth(token: "lull_dt_" + String(repeating: "B", count: 43), hints: WatchHints(activeBabyId: nil, lastMl: 90, apiBaseURL: "https://evil.example/api"))
        XCTAssertTrue(acked)
        XCTAssertTrue(store.isSignedIn)
        XCTAssertEqual(store.snapshot.lastMl, 90)
        if !WatchAPIClient.allowsBaseOverride { XCTAssertEqual(store.api.base, WatchAPIClient.productionBase) }
    }

    @MainActor func testSignOutMessageWipesTokenQueueSnapshotAndComplication() throws {
        let dir = Fixture.tempDir()
        let store = Fixture.store(dir: dir)
        var reloaded = 0
        store.reloadComplications = { reloaded += 1 }
        store.perform(.asleep)
        store.publishComplication()
        XCTAssertGreaterThan(store.queue.count, 0)
        XCTAssertNotNil(store.complication.load())

        store.applyHints(WatchHints(signedIn: false))

        XCTAssertFalse(store.isSignedIn); XCTAssertTrue(store.needsReconnect)
        XCTAssertNil(store.auth.token)
        XCTAssertEqual(store.queue.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.queue.fileURL.path))
        XCTAssertNil(store.snapshotStore.load())
        XCTAssertNil(store.complication.load())
        XCTAssertGreaterThan(reloaded, 0, "the watch face is told to redraw")
    }

    @MainActor func test401WipesEverythingAndAsksForANewToken() async {
        StubTransport.reset()
        StubTransport.handler = { _ in (401, Data("{}".utf8)) }
        let store = Fixture.store()
        var asked = false
        store.requestAuth = { asked = true }
        await store.refresh()
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNil(store.auth.token)
        XCTAssertNil(store.snapshotStore.load())
        XCTAssertTrue(asked)
    }

    func testNoTokenEverReachesTheContextHints() {
        // The hints that travel in `applicationContext` have no token field at all.
        let mirror = Mirror(reflecting: WatchHints())
        XCTAssertFalse(mirror.children.contains { ($0.label ?? "").lowercased().contains("token") })
        XCTAssertNil(WatchHints(["token": "lull_dt_x", "signedIn": true]).activeBabyId)
    }

    // MARK: Per-Watch key (LUL-43)

    func testWatchKeyIsGeneratedLowercaseOnceAndPersists() throws {
        let vault = MemoryVault()
        let auth = WatchAuthStore(vault: vault)
        let key = try XCTUnwrap(auth.watchKey)
        XCTAssertEqual(key, key.lowercased())
        XCTAssertNotNil(UUID(uuidString: key))
        XCTAssertEqual(auth.watchKey, key)
        XCTAssertEqual(WatchAuthStore(vault: vault).watchKey, key, "survives a relaunch")
    }

    func testALockedKeychainYieldsNoKeyAndNeverOverwrites() throws {
        let vault = MemoryVault()
        let key = try XCTUnwrap(WatchAuthStore(vault: vault).watchKey)
        vault.locked = true   // before first unlock
        let locked = WatchAuthStore(vault: vault)
        XCTAssertNil(locked.watchKey, "no ephemeral key is invented")
        vault.locked = false
        XCTAssertEqual(locked.watchKey, key, "the stored key is intact after unlock")
        // a never-created key while locked stays nil as well
        let fresh = MemoryVault(); fresh.locked = true
        XCTAssertNil(WatchAuthStore(vault: fresh).watchKey)
        fresh.locked = false
        XCTAssertNotNil(WatchAuthStore(vault: fresh).watchKey)
    }

    func testWipeRegeneratesAFreshKey() throws {
        let vault = MemoryVault()
        let auth = WatchAuthStore(vault: vault)
        let old = try XCTUnwrap(auth.watchKey)
        auth.wipe()
        let fresh = try XCTUnwrap(auth.watchKey)
        XCTAssertNotEqual(old, fresh)
    }

    @MainActor func testWipeEverythingRegeneratesTheKey() throws {
        let store = Fixture.store()
        let old = try XCTUnwrap(store.auth.watchKey)
        store.wipeEverything()
        XCTAssertNotEqual(try XCTUnwrap(store.auth.watchKey), old)
    }

    func testKeychainStatusClassification() {
        XCTAssertEqual(WatchKeychainVault.classifyKeyRead(status: errSecItemNotFound, data: nil), .notFound)
        XCTAssertEqual(WatchKeychainVault.classifyKeyRead(status: errSecInteractionNotAllowed, data: nil), .locked)
        XCTAssertEqual(WatchKeychainVault.classifyKeyRead(status: errSecSuccess, data: Data("abc".utf8)), .found("abc"))
        XCTAssertEqual(WatchKeychainVault.classifyKeyRead(status: errSecSuccess, data: nil), .locked)
        XCTAssertEqual(WatchKeychainVault.keyAccount, "watch-key")
    }

    func testTheKeyItemIsLocalAndAfterFirstUnlock() throws {
        let vault = WatchKeychainVault(service: "baby.lull.app.watchkitapp.test-\(UUID().uuidString)")
        defer { vault.setKey(nil) }
        guard vault.setKey("11111111-1111-4111-8111-111111111111") else { throw XCTSkip("Keychain not available in this test host") }
        XCTAssertEqual(vault.readKey(), .found("11111111-1111-4111-8111-111111111111"))
        var q = vault.keyQuery
        q[kSecReturnAttributes as String] = true
        var out: AnyObject?
        XCTAssertEqual(SecItemCopyMatching(q as CFDictionary, &out), errSecSuccess)
        let stored = try XCTUnwrap(out as? [String: Any])
        XCTAssertEqual(stored[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(stored[kSecAttrSynchronizable as String] as? Bool ?? false, false)
        XCTAssertEqual(stored[kSecAttrAccount as String] as? String, "watch-key")
        vault.setKey(nil)
        XCTAssertEqual(vault.readKey(), .notFound)
    }
}
