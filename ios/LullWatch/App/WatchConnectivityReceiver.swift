import Foundation
import WatchConnectivity

/// The Watch's end of WatchConnectivity. The iPhone hands the token over once (`watchAuth`, never in `applicationContext`); the context
/// carries only non-secret hints. `signOut` wipes the Watch.
@MainActor
final class WatchConnectivityReceiver: NSObject, WCSessionDelegate {
    private weak var store: WatchStore?
    private var started = false

    func attach(_ store: WatchStore) {
        self.store = store
        store.requestAuth = { [weak self] in self?.send(["type": "requestAuth"]) }
        store.acknowledgeAuth = { [weak self] in self?.send(["type": "authAck"]) }
        guard !started, WCSession.isSupported() else { return }
        started = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func send(_ message: [String: Any]) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        if session.isReachable { session.sendMessage(message, replyHandler: nil, errorHandler: { _ in session.transferUserInfo(message) }) }
        else { session.transferUserInfo(message) }
    }

    /// One message from the iPhone. Tokens are never logged.
    func handle(_ message: [String: Any]) {
        guard let store else { return }
        switch message["type"] as? String {
        case "watchAuth":
            guard let token = message["token"] as? String, token.hasPrefix("lull_dt_") else { return }
            store.applyAuth(token: token, hints: WatchHints(message))
        case "signOut":
            store.wipeEverything()
        default: break
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let hints = WatchHints(session.receivedApplicationContext)
        let hasContext = !session.receivedApplicationContext.isEmpty
        Task { @MainActor in
            if hasContext { self.store?.applyHints(hints) }
            if self.store?.isSignedIn == false { self.store?.requestAuth() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let hints = WatchHints(applicationContext)
        Task { @MainActor in self.store?.applyHints(hints) }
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
