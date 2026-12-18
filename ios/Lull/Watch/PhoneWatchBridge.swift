import Foundation
import WatchConnectivity

/// The iPhone's end of WatchConnectivity as the bridge needs it: a fake in tests.
@MainActor protocol WatchTransport: AnyObject {
    var isPaired: Bool { get }
    var isWatchAppInstalled: Bool { get }
    var isReachable: Bool { get }
    /// The session finished activating (before that, paired and installed read false and nothing can be sent).
    var isActivated: Bool { get }
    /// A Lull complication is on the active Watch face.
    var isComplicationEnabled: Bool { get }
    /// What is left of today's complication transfer budget (Apple allows 50 a day).
    var remainingComplicationUserInfoTransfers: Int { get }
    /// Set by the bridge: one message, `transferUserInfo` or live, from the Watch.
    var onMessage: (([String: Any]) -> Void)? { get set }
    /// Set by the bridge: the Watch was paired, unpaired, or its app installed or removed.
    var onStateChange: (() -> Void)? { get set }
    /// Set by the bridge: activation completed (`activationDidCompleteWith`): the updates buffered before it are sent.
    var onActivated: (() -> Void)? { get set }
    func activate()
    func sendMessage(_ message: [String: Any])
    func transferUserInfo(_ userInfo: [String: Any])
    func updateApplicationContext(_ context: [String: Any])
    /// A high-priority transfer that wakes the Watch app in the background to refresh its complication (counts against the daily budget).
    func transferCurrentComplicationUserInfo(_ userInfo: [String: Any])
}

/// Hands the Apple Watch its own device token, once, and keeps it quietly up to date.
///
/// - The token travels in a `watchAuth` message (live over `sendMessage`, else one `transferUserInfo`): never in
///   `applicationContext`, which only holds non-secret hints.
/// - It is minted only when the Watch asks (`requestAuth`) or once per sign-in while the Watch has not confirmed (`authAck`): a routine
///   launch never mints again.
/// - Signing out tells the Watch (`signOut`), and the server's sign-out ends the Watch's session by itself (`parent_device_id` cascade).
/// - The complication payload (`ComplicationPayload`: every baby's generic phase, ids and names for the face editor's picker) goes through
///   the allowlisted `ComplicationStore.encodePayload` only, in a `transferCurrentComplicationUserInfo` while the day's budget lasts and
///   always in the one `applicationContext` (which also holds the hints, so neither clobbers the other). An unchanged payload sends nothing.
@MainActor
final class PhoneWatchBridge {
    struct Hints: Equatable {
        var activeBabyId: String?
        var lastMl: Int
        var lastMilk: String
        var lastLocation: String
        /// LUL-34: the family's unit. Rides in the signed-in context only (never in `signedOut()`, never in the complication payload).
        var volumeUnit: VolumeUnit = .ml
    }

    static let ackKey = "watch.provisionedAck"

    private let transport: WatchTransport
    private let api: APIClient
    private let defaults: UserDefaults
    private let appBuild: String
    private let isSignedIn: () -> Bool
    private let hints: () -> Hints
    private let clock: () -> Date
    private let complication: () -> ComplicationPayload?
    private let wait: @Sendable (TimeInterval) async -> Void
    private var minting = false
    /// The last payload sent: an identical one is not sent again (the 50 a day budget). Cleared on sign-out.
    private(set) var lastPushedPayload: ComplicationPayload?
    /// A publish or a sign-out asked for before the session finished activating: done on `onActivated`.
    private var pendingComplication = false
    private var pendingSignOut = false
    private var scheduledComplication: Task<Void, Never>?
    /// How long a burst of cache changes (a pull sets events and plan many times) waits before one complication publish.
    static let complicationDebounce: TimeInterval = 1
    /// The one proactive mint of this launch/sign-in was made: later syncs must not mint again (the 10 an hour cap, and a token that
    /// replaces one whose `authAck` is still in transit would cost the Watch its queued logs). Only the Watch's `requestAuth` mints after it.
    private var proactiveAttempted = false

    init(transport: WatchTransport, api: APIClient, defaults: UserDefaults = .standard, appBuild: String, isSignedIn: @escaping () -> Bool,
         hints: @escaping () -> Hints, clock: @escaping () -> Date = { Date() }, complication: @escaping () -> ComplicationPayload? = { nil },
         wait: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.transport = transport; self.api = api; self.defaults = defaults; self.appBuild = appBuild
        self.isSignedIn = isSignedIn; self.hints = hints; self.clock = clock; self.complication = complication; self.wait = wait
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
        transport.onActivated = { [weak self] in self?.activated() }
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
        var message: [String: Any] = ["type": "watchAuth", "token": token, "lastMl": h.lastMl, "lastMilk": h.lastMilk, "lastLocation": h.lastLocation,
                                       "volumeUnit": h.volumeUnit.rawValue]
        if let id = h.activeBabyId { message["activeBabyId"] = id }
        send(message)
        publishHints()
    }

    /// The one `applicationContext`: the non-secret hints and, once one was sent, the complication payload. Nil when signed out.
    func applicationContext() -> [String: Any]? {
        guard isSignedIn() else { return nil }
        let h = hints()
        var context: [String: Any] = ["lastMl": h.lastMl, "lastMilk": h.lastMilk, "lastLocation": h.lastLocation, "signedIn": true,
                                      "volumeUnit": h.volumeUnit.rawValue, "snapshotUpdatedAt": clock().timeIntervalSince1970]
        if let id = h.activeBabyId { context["activeBabyId"] = id }
        if let payload = lastPushedPayload, let data = ComplicationStore.encodePayload(payload) { context["complication"] = data }
        return context
    }

    /// The non-secret hints (`applicationContext`): the baby on screen and the quick-log defaults (the complication payload rides along).
    func publishHints() {
        guard let context = applicationContext() else { return }
        transport.updateApplicationContext(context)
    }

    /// Publishes the complication after a burst of changes settles (the cache's every event and plan change).
    func scheduleComplication() {
        scheduledComplication?.cancel()
        scheduledComplication = Task { [weak self, wait] in
            await wait(Self.complicationDebounce)
            guard !Task.isCancelled else { return }
            self?.publishComplication()
        }
    }

    /// Waits for a scheduled publish (tests).
    func settleComplication() async { await scheduledComplication?.value }

    /// Sends the Watch face payload built from the iPhone's own cache (never from a push's `userInfo`). An unchanged one sends nothing; an empty
    /// one (no baby left) is always sent so the Watch wipes its face.
    func publishComplication() {
        scheduledComplication?.cancel()
        guard isSignedIn() else { return }
        // signed in again: a sign-out still waiting for activation is stale and must not wipe the new session's Watch
        pendingSignOut = false
        guard transport.isActivated else { pendingComplication = true; return }
        guard transport.isPaired, transport.isWatchAppInstalled, let payload = complication() else { return }
        let isWipe = payload.babies.isEmpty
        guard isWipe || payload.differsInContent(from: lastPushedPayload) else { return }
        guard let encoded = ComplicationStore.encodePayload(payload) else { return }
        // a wipe already sent goes again only in the context: the budget is not spent on the same empty face
        let alreadyWiped = isWipe && lastPushedPayload?.babies.isEmpty == true
        lastPushedPayload = payload
        if !alreadyWiped, transport.isComplicationEnabled, transport.remainingComplicationUserInfoTransfers > 0 {
            transport.transferCurrentComplicationUserInfo(["type": "complication", "payload": encoded])
        }
        if let context = applicationContext() { transport.updateApplicationContext(context) }
    }

    /// The session finished activating: what was asked for before it goes now.
    private func activated() {
        if pendingSignOut {
            pendingSignOut = false
            if !isSignedIn() { sendSignOut() }
        }
        if pendingComplication { pendingComplication = false; publishComplication() }
    }

    /// Sign-out, delete account, leaving the family: the Watch wipes itself. The server ended its session already. The context keeps no
    /// complication and no baby.
    func signedOut() {
        defaults.set(false, forKey: Self.ackKey)
        proactiveAttempted = false
        lastPushedPayload = nil
        pendingComplication = false
        scheduledComplication?.cancel()
        guard transport.isActivated else { pendingSignOut = true; return }
        sendSignOut()
    }

    private func sendSignOut() {
        guard transport.isPaired else { return }
        send(["type": "signOut"])
        transport.updateApplicationContext(["signedIn": false, "snapshotUpdatedAt": clock().timeIntervalSince1970])
        if transport.isComplicationEnabled, transport.remainingComplicationUserInfoTransfers > 0 {
            transport.transferCurrentComplicationUserInfo(["type": "signOut"])
        }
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
    var isActivated: Bool { session?.activationState == .activated }
    var isComplicationEnabled: Bool { session?.isComplicationEnabled ?? false }
    var remainingComplicationUserInfoTransfers: Int { session?.remainingComplicationUserInfoTransfers ?? 0 }

    var onStateChange: (() -> Void)?
    var onActivated: (() -> Void)?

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

    func transferCurrentComplicationUserInfo(_ userInfo: [String: Any]) {
        guard let session, session.activationState == .activated, session.isComplicationEnabled else { return }
        session.transferCurrentComplicationUserInfo(userInfo)
    }

    /// A background launch (a silent push) can publish before the session is up: the bridge buffered it and sends it now.
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor in self.onActivated?() }
    }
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
    var isActivated: Bool { true }
    var isComplicationEnabled: Bool { false }
    var remainingComplicationUserInfoTransfers: Int { 0 }
    var onMessage: (([String: Any]) -> Void)?
    var onStateChange: (() -> Void)?
    var onActivated: (() -> Void)?
    func activate() {}
    func transferCurrentComplicationUserInfo(_ userInfo: [String: Any]) {}
    func sendMessage(_ message: [String: Any]) {}
    func transferUserInfo(_ userInfo: [String: Any]) {}
    func updateApplicationContext(_ context: [String: Any]) {}
}
