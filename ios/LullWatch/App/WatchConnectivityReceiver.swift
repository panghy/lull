import Foundation
import WatchConnectivity

/// The Watch's end of WatchConnectivity. The iPhone hands the token over once (`watchAuth`, never in `applicationContext`); the context
/// carries only non-secret hints and the complication payload. `signOut` wipes the Watch.
///
/// Order matters: a sign-out (`signOut`, or `signedIn == false` in the context) is always handled before any complication payload, and a
/// payload is dropped whenever the Watch is signed out, so a face can never come back after a wipe.
@MainActor
final class WatchConnectivityReceiver: NSObject, WCSessionDelegate {
    private weak var store: WatchStore?
    private var started = false

    /// Wired at launch (a background wake included), not only when the UI appears. `activate: false` in tests.
    func attach(_ store: WatchStore, activate: Bool = true) {
        self.store = store
        store.requestAuth = { [weak self] in self?.send(["type": "requestAuth"]) }
        store.acknowledgeAuth = { [weak self] in self?.send(["type": "authAck"]) }
        guard activate, !started, WCSession.isSupported() else { return }
        started = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func send(_ message: [String: Any]) {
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

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let context = UncheckedBox(session.receivedApplicationContext)
        Task { @MainActor in
            self.handleContext(context.value)
            if self.store?.isSignedIn == false { self.store?.requestAuth() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let boxed = UncheckedBox(applicationContext)
        Task { @MainActor in self.handleContext(boxed.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let boxed = UncheckedBox(message)
        Task { @MainActor in self.handle(boxed.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let boxed = UncheckedBox(userInfo)
        Task { @MainActor in self.handle(boxed.value) }
    }
}

private struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }
