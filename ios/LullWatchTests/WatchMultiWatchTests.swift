import XCTest
@testable import LullWatch

/// LUL-43: this Watch's own `watchKey` rides in `requestAuth` and `authAck`, and a `watchAuth` minted for another Watch is ignored.
@MainActor final class WatchMultiWatchTests: XCTestCase {
    let token = "lull_dt_" + String(repeating: "Z", count: 43)

    func setup(signedIn: Bool = false, vault: MemoryVault = MemoryVault()) -> (WatchStore, WatchConnectivityReceiver, Box) {
        let store = Fixture.store(signedIn: signedIn, vault: vault)
        let r = WatchConnectivityReceiver()
        let box = Box()
        r.outbound = { box.sent.append($0) }
        r.attach(store, activate: false)
        return (store, r, box)
    }
    final class Box { var sent: [[String: Any]] = [] }

    func testRequestAuthAndAuthAckCarryTheWatchKey() throws {
        let (store, r, box) = setup()
        let key = try XCTUnwrap(store.auth.watchKey)
        store.requestAuth()
        XCTAssertEqual(box.sent.last?["type"] as? String, "requestAuth")
        XCTAssertEqual(box.sent.last?["watchKey"] as? String, key)
        r.handle(["type": "watchAuth", "token": token, "watchKey": key.uppercased()])
        XCTAssertTrue(store.isSignedIn)
        let ack = try XCTUnwrap(box.sent.last)
        XCTAssertEqual(ack["type"] as? String, "authAck")
        XCTAssertEqual(ack["watchKey"] as? String, key)
    }

    func testAWatchAuthForAnotherWatchIsIgnored() throws {
        let (store, r, box) = setup()
        r.handle(["type": "watchAuth", "token": token, "watchKey": "22222222-2222-4222-8222-222222222222"])
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNil(store.auth.token)
        XCTAssertTrue(box.sent.isEmpty)
        r.handle(["type": "watchAuth", "token": token, "watchKey": 5])
        XCTAssertFalse(store.isSignedIn)
    }

    func testAWatchAuthWithAKeyIsIgnoredWhileTheKeychainIsLocked() {
        let vault = MemoryVault(); vault.locked = true
        let (store, r, box) = setup(vault: vault)
        r.handle(["type": "watchAuth", "token": token, "watchKey": "22222222-2222-4222-8222-222222222222"])
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNil(store.auth.token)
        // and a requestAuth is deferred (nothing sent) rather than sent key-less
        store.requestAuth()
        XCTAssertTrue(box.sent.isEmpty)
        vault.locked = false
        store.requestAuth()
        XCTAssertNotNil(box.sent.last?["watchKey"] as? String)
    }

    func testAKeyLessWatchAuthIsRefusedOnceAndAKeyedOneAsked() throws {
        let (store, r, box) = setup()
        let key = try XCTUnwrap(store.auth.watchKey)
        r.handle(["type": "watchAuth", "token": token])
        XCTAssertFalse(store.isSignedIn, "no token sits on a key-less server row")
        XCTAssertEqual(box.sent.last?["type"] as? String, "requestAuth")
        XCTAssertEqual(box.sent.last?["watchKey"] as? String, key)
        // an iPhone that never sends a key is served by its second reply
        r.handle(["type": "watchAuth", "token": token])
        XCTAssertTrue(store.isSignedIn)
    }

    func testAKeyLessWatchAuthIsAcceptedWhenThisWatchHasNoReadableKey() {
        let vault = MemoryVault(); vault.locked = true
        let (store, r, _) = setup(vault: vault)
        r.handle(["type": "watchAuth", "token": token])
        XCTAssertTrue(store.isSignedIn)
    }
}
