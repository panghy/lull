import Foundation
import WatchConnectivity

/// The iPhone's end of WatchConnectivity as the bridge needs it: a fake in tests.
@MainActor protocol WatchTransport: AnyObject {
    var isPaired: Bool { get }
    var isWatchAppInstalled: Bool { get }
    var isReachable: Bool { get }
    /// Set by the bridge: one message, `transferUserInfo` or live, from the Watch.
    var onMessage: (([String: Any]) -> Void)? { get set }
    /// Set by the bridge: the Watch was paired, unpaired, or its app installed or removed.
    var onStateChange: (() -> Void)? { get set }
    func activate()
    func sendMessage(_ message: [String: Any])
    func transferUserInfo(_ userInfo: [String: Any])
    func updateApplicationContext(_ context: [String: Any])
}

/// Hands the Apple Watch its own device token, once, and keeps it quietly up to date.
///
/// - The token travels in a `watchAuth` message (live over `sendMessage`, else one `transferUserInfo`): never in
///   `applicationContext`, which only holds non-secret hints.
/// - It is minted only when the Watch asks (`requestAuth`) or once per sign-in while the Watch has not confirmed (`authAck`): a routine
///   launch never mints again.
/// - Signing out tells the Watch (`signOut`), and the server's sign-out ends the Watch's session by itself (`parent_device_id` cascade).
@MainActor
final class PhoneWatchBridge {
    struct Hints: Equatable {
        var activeBabyId: String?
        var lastMl: Int
        var lastMilk: String
        var lastLocation: String
    }

    static let ackKey = "watch.provisionedAck"

    private let transport: WatchTransport
    private let api: APIClient
    private let defaults: UserDefaults
    private let appBuild: String
    private let isSignedIn: () -> Bool
    private let hints: () -> Hints
    private let clock: () -> Date
    private var minting = false
    /// The one proactive mint of this launch/sign-in was made: later syncs must not mint again (the 10 an hour cap, and a token that
    /// replaces one whose `authAck` is still in transit would cost the Watch its queued logs). Only the Watch's `requestAuth` mints after it.
    private var proactiveAttempted = false

    init(transport: WatchTransport, api: APIClient, defaults: UserDefaults = .standard, appBuild: String, isSignedIn: @escaping () -> Bool,
         hints: @escaping () -> Hints, clock: @escaping () -> Date = { Date() }) {
        self.transport = transport; self.api = api; self.defaults = defaults; self.appBuild = appBuild
        self.isSignedIn = isSignedIn; self.hints = hints; self.clock = clock
    }

    /// The Watch has confirmed it stored a token: no more minting until the next sign-in.
    var watchProvisionedAck: Bool { defaults.bool(forKey: Self.ackKey) }

    func start() {
        transport.onMessage = { [weak self] message in
            guard let self else { return }
            Task { @MainActor in await self.handle(message) }
        }
        transport.onStateChange = { [weak self] in
            guard let self else { return }
            Task { @MainActor in await self.watchStateChanged(isPaired: self.transport.isPaired, isWatchAppInstalled: self.transport.isWatchAppInstalled) }
        }
        transport.activate()
    }

    /// A message from the Watch.
    func handle(_ message: [String: Any]) async {
        switch message["type"] as? String {
        case "requestAuth": await mintAndSend(proactive: false)
        case "authAck": defaults.set(true, forKey: Self.ackKey)
        default: break
        }
    }

    /// Once per sign-in, while a Watch with the app is paired and has not confirmed a token yet.
    func provisionIfNeeded() async {
        guard !watchProvisionedAck, !proactiveAttempted else { return }
        await mintAndSend(proactive: true)
    }

    /// The Watch was unpaired or its app removed: its token is ended on the server, and a later re-pair provisions cleanly.
    func watchStateChanged(isPaired: Bool, isWatchAppInstalled: Bool) async {
        guard !(isPaired && isWatchAppInstalled), watchProvisionedAck || proactiveAttempted else { return }
        defaults.set(false, forKey: Self.ackKey)
        proactiveAttempted = false
        if isSignedIn() { try? await api.revokeWatchToken() }
    }

    private func mintAndSend(proactive: Bool) async {
        guard isSignedIn(), transport.isPaired, transport.isWatchAppInstalled, !minting else { return }
        if proactive { proactiveAttempted = true }
        minting = true
        defer { minting = false }
        guard let token = try? await api.mintWatchToken(appBuild: appBuild), isSignedIn() else { return }
        let h = hints()
        var message: [String: Any] = ["type": "watchAuth", "token": token, "lastMl": h.lastMl, "lastMilk": h.lastMilk, "lastLocation": h.lastLocation]
        if let id = h.activeBabyId { message["activeBabyId"] = id }
        send(message)
        publishHints()
    }

    /// The non-secret hints (`applicationContext`): the baby on screen and the quick-log defaults.
    func publishHints() {
        guard isSignedIn() else { return }
        let h = hints()
        var context: [String: Any] = ["lastMl": h.lastMl, "lastMilk": h.lastMilk, "lastLocation": h.lastLocation, "signedIn": true,
                                      "snapshotUpdatedAt": clock().timeIntervalSince1970]
        if let id = h.activeBabyId { context["activeBabyId"] = id }
        transport.updateApplicationContext(context)
    }

    /// Sign-out, delete account, leaving the family: the Watch wipes itself. The server ended its session already.
    func signedOut() {
        defaults.set(false, forKey: Self.ackKey)
        proactiveAttempted = false
        guard transport.isPaired else { return }
        send(["type": "signOut"])
        transport.updateApplicationContext(["signedIn": false, "snapshotUpdatedAt": clock().timeIntervalSince1970])
    }

    private func send(_ message: [String: Any]) {
        if transport.isReachable { transport.sendMessage(message) } else { transport.transferUserInfo(message) }
    }
}

/// The real session. Messages from the Watch arrive on a background queue and are handed to the main actor.
@MainActor
final class SystemWatchTransport: NSObject, WatchTransport, WCSessionDelegate {
    var onMessage: (([String: Any]) -> Void)?

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    var isPaired: Bool { session?.isPaired ?? false }
    var isWatchAppInstalled: Bool { session?.isWatchAppInstalled ?? false }
    var isReachable: Bool { session?.isReachable ?? false }

    var onStateChange: (() -> Void)?

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    func sendMessage(_ message: [String: Any]) {
        guard let session, session.activationState == .activated else { return }
        // A live message that fails (the Watch went away) falls back to the queued transfer, delivered once.
        session.sendMessage(message, replyHandler: nil, errorHandler: { _ in session.transferUserInfo(message) })
    }

    func transferUserInfo(_ userInfo: [String: Any]) {
        guard let session, session.activationState == .activated else { return }
        session.transferUserInfo(userInfo)
    }

    func updateApplicationContext(_ context: [String: Any]) {
        guard let session, session.activationState == .activated else { return }
        try? session.updateApplicationContext(context)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in self.onStateChange?() } }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let boxed = Boxed(message)
        Task { @MainActor in self.onMessage?(boxed.value) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let boxed = Boxed(userInfo)
        Task { @MainActor in self.onMessage?(boxed.value) }
    }
}

private nonisolated struct Boxed<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

/// No Watch: the mock server and the unit tests.
@MainActor
final class NullWatchTransport: WatchTransport {
    var isPaired: Bool { false }
    var isWatchAppInstalled: Bool { false }
    var isReachable: Bool { false }
    var onMessage: (([String: Any]) -> Void)?
    var onStateChange: (() -> Void)?
    func activate() {}
    func sendMessage(_ message: [String: Any]) {}
    func transferUserInfo(_ userInfo: [String: Any]) {}
    func updateApplicationContext(_ context: [String: Any]) {}
}
