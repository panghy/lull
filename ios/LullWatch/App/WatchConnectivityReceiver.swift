import Foundation
import WatchConnectivity
import WatchKit

/// The deliveries the session has handed over but the main actor has not finished (counted from the delegate's own queue, so a
/// `.watchConnectivity` background task can wait for them before watchOS suspends the app).
nonisolated final class DeliveryCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var inFlight: Int { lock.withLock { count } }
    func begin() { lock.withLock { count += 1 } }
    func end() { lock.withLock { count = max(0, count - 1) } }
}

/// The Watch's end of WatchConnectivity. The iPhone hands the token over once (`watchAuth`, never in `applicationContext`); the context
/// carries only non-secret hints and the complication payload. `signOut` wipes the Watch.
///
/// Order matters: a sign-out (`signOut`, or `signedIn == false` in the context) is always handled before any complication payload, and a
/// payload is dropped whenever the Watch is signed out, so a face can never come back after a wipe.
@MainActor
final class WatchConnectivityReceiver: NSObject, WCSessionDelegate {
    private weak var store: WatchStore?
    private var started = false
    /// Deliveries still being written (see `drain`).
    nonisolated let deliveries = DeliveryCounter()
    /// The app is on screen: only then may a sign-in-less activation ask the iPhone for a token (a background or before-first-unlock wake
    /// must not). Injected in tests.
    var isForeground: () -> Bool = { WKApplication.shared().applicationState == .active }

    /// Wired at launch (a background wake included), not only when the UI appears. `activate: false` in tests.
    func attach(_ store: WatchStore, activate: Bool = true) {
        self.store = store
        // Both carry this Watch's `watchKey` when readable. With the Keychain locked (before first unlock) there is none: a `requestAuth` is
        // then deferred (the next activation or foreground asks again) rather than sent as a key-less, legacy-looking mint.
        store.requestAuth = { [weak self, weak store] in
            guard let store else { return }
            guard let key = store.auth.watchKey else { return }
            self?.send(["type": "requestAuth", "watchKey": key])
        }
        store.acknowledgeAuth = { [weak self, weak store] in
            var message: [String: Any] = ["type": "authAck"]
            if let key = store?.auth.watchKey { message["watchKey"] = key }
            self?.send(message)
        }
        guard activate, !started, WCSession.isSupported() else { return }
        started = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Key-less `watchAuth`s refused in a row (see `handle`).
    private var keylessAuthsIgnored = 0
    /// Tests read what the Watch would send instead of using the session.
    var outbound: (([String: Any]) -> Void)?

    private func send(_ message: [String: Any]) {
        if let outbound { outbound(message); return }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        if session.isReachable { session.sendMessage(message, replyHandler: nil, errorHandler: { _ in session.transferUserInfo(message) }) }
        else { session.transferUserInfo(message) }
    }

    /// One message or user-info transfer from the iPhone (`transferCurrentComplicationUserInfo` arrives here too). Tokens are never logged.
    func handle(_ message: [String: Any]) {
        guard let store else { return }
        // a sign-out first, whatever else the message carries
        if message["type"] as? String == "signOut" || message["signedIn"] as? Bool == false {
            store.wipeEverything()
            return
        }
        switch message["type"] as? String {
        case "watchAuth":
            guard let token = message["token"] as? String, token.hasPrefix("lull_dt_") else { return }
            // minted for one Watch's key: only that Watch may take it (an in-flight transfer for Watch A must not land on Watch B, nor
            // be written while this Watch's Keychain is locked). No key in the payload: a legacy iPhone build, accepted as before.
            if let raw = message["watchKey"] {
                guard let sent = raw as? String, let mine = store.auth.watchKey, sent.lowercased() == mine.lowercased() else { return }
                keylessAuthsIgnored = 0
            } else if store.auth.watchKey != nil, keylessAuthsIgnored < 1 {
                // A key-less token would sit on a `watch_key IS NULL` row that another Watch's key-less mint deletes: ask for a keyed one
                // instead. Only once, so an iPhone build that never sends a key (a legacy phone) is still served by its second reply.
                keylessAuthsIgnored += 1
                store.requestAuth()
                return
            }
            store.applyAuth(token: token, hints: WatchHints(message))
        case "complication":
            receiveComplication(message["payload"])
        default: break
        }
    }

    /// The iPhone's `applicationContext`: hints (a `signedIn: false` wipes) first, then the complication fallback.
    func handleContext(_ context: [String: Any]) {
        guard let store, !context.isEmpty else { return }
        store.applyHints(WatchHints(context))
        receiveComplication(context["complication"])
    }

    /// Validated through `ComplicationStore.decodePayload` (allowlisted keys, version 2, UUID ids) and dropped when signed out.
    private func receiveComplication(_ raw: Any?) {
        guard let store, store.isSignedIn, let data = raw as? Data, let payload = ComplicationStore.decodePayload(data) else { return }
        store.receiveComplication(payload)
    }

    /// Activation finished: the Keychain is read again first (a launch before first unlock), the context applied, and a token asked for
    /// only when still signed out and the app is on screen. A background wake never sends `requestAuth`.
    func activationCompleted(context: [String: Any]) {
        store?.reloadAuthIfNeeded()
        handleContext(context)
        if store?.isSignedIn == false, isForeground() { store?.requestAuth() }
    }

    /// Waits (up to `timeout`) until the session is activated, has no content pending and every delivery it handed over is written: the
    /// `.watchConnectivity` background task must not complete before. True when drained.
    func drain(timeout: TimeInterval, isActivated: @escaping () -> Bool, hasContentPending: @escaping () -> Bool,
               poll: TimeInterval = 0.05) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        // a cancelled task (watchOS ended the background task) stops at once rather than spinning on the main actor until the deadline
        while !Task.isCancelled, Date() < deadline {
            if isActivated(), !hasContentPending(), deliveries.inFlight == 0 { return true }
            do { try await Task.sleep(for: .seconds(poll)) } catch { break }
        }
        return isActivated() && !hasContentPending() && deliveries.inFlight == 0
    }

    /// Hands one delivery to the main actor, counted until it is done.
    nonisolated private func deliver(_ work: @escaping @MainActor () -> Void) {
        deliveries.begin()
        let counter = deliveries
        Task { @MainActor in
            work()
            counter.end()
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = UncheckedBox(session.receivedApplicationContext)
        deliver { self.activationCompleted(context: context.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let boxed = UncheckedBox(applicationContext)
        deliver { self.handleContext(boxed.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let boxed = UncheckedBox(message)
        deliver { self.handle(boxed.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let boxed = UncheckedBox(userInfo)
        deliver { self.handle(boxed.value) }
    }
}

private struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }
