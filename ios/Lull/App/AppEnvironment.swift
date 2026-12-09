import Foundation
import SwiftData
import UIKit
@preconcurrency import UserNotifications

/// Builds the store once for the whole process, so notification buttons can use it before any view exists.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let container: ModelContainer
    let store: AppStore
    let session: SessionStore
    let api: APIClient
    let isMock: Bool
    let nudges = LocalNudges()
    let registrar: DeviceRegistrar

    private init() {
        let env = ProcessInfo.processInfo.environment
        isMock = env["LULL_MOCK"] == "1"
        session = SessionStore(useKeychain: !isMock)
        let underTest = env["XCTestConfigurationFilePath"] != nil
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        container = LullSchema.openOrFallback(inMemory: isMock || underTest).0

        var clock: () -> Date = { Date() }
        if let fixed = env["LULL_NOW"] {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
            if let base = f.date(from: fixed) {
                let up = ProcessInfo.processInfo.systemUptime
                clock = { base.addingTimeInterval(ProcessInfo.processInfo.systemUptime - up) }
            }
        }
        if isMock {
            // LULL_ONBOARDING=1: a new, signed-out account with no key, no events and no plan (the first-run flow).
            let firstRun = env["LULL_ONBOARDING"] == "1"
            if !firstRun { session.token = "mock-token" }
            let mock = MockAPIClient(clock: clock, seed: env["LULL_SEED"] != "0" && !firstRun, decision: env["LULL_DECISION"] == "1",
                                     question: env["LULL_QUESTION"] == "1", offline: env["LULL_OFFLINE"] == "1", hasKey: !firstRun)
            // LULL_MISSING_ROUTES=settings,onboarding,plan,chat: the proposed routes answer 404, like the server today.
            mock.missingRoutes = Set((env["LULL_MISSING_ROUTES"] ?? "").split(separator: ",").map(String.init))
            api = mock
        } else {
            let s = session
            api = HTTPAPIClient(tokenProvider: { s.token })
        }
        registrar = DeviceRegistrar(api: api)
        store = AppStore(api: api, context: container.mainContext, session: session, clock: clock)
        let n = nudges, r = registrar
        store.onSyncFailed = { plan, events in if let plan { n.schedule(plan: plan, events: events) } }
        store.onSyncOK = { n.clear(); Task { await r.retryIfNeeded() } }
        store.onSessionExpired = { [weak self] in self?.afterSignOut() }
        let st = store
        registrar.onUnauthorized = { st.expireSession() }
    }

    func registerPush(token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        // "1.0 (42)": the version and the build number, as the server stores `appBuild`.
        let info = Bundle.main.infoDictionary
        let build = "\(info?["CFBundleShortVersionString"] as? String ?? "0") (\(info?["CFBundleVersion"] as? String ?? "0"))"
        let r = registrar
        Task { await r.register(token: hex, build: build) }
    }

    /// The last step of onboarding, and the Settings row: ask for permission, and register for pushes when granted.
    /// The mock build never shows the system prompt.
    func requestNotificationPermission() async -> Bool {
        if isMock { return true }
        let granted = await NotificationSetup.requestPermission()
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        return granted
    }

    /// Settings → Sign out / Delete account.
    func endSession(deleteAccount: Bool, force: Bool) async -> AppStore.EndSessionResult {
        let r = await store.endSession(deleteAccount: deleteAccount, force: force)
        if r == .done { afterSignOut() }
        return r
    }

    /// Re-plans the offline backup nudges, for example after the night-mode switch changes.
    func rescheduleBackupNudges() {
        guard store.planNotRefreshed, let plan = store.plan else { return }
        nudges.schedule(plan: plan, events: store.events)
    }

    /// The phone stops getting this account's nudges: local ones, delivered ones and pushes.
    private func afterSignOut() {
        nudges.clear()
        registrar.reset()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        if !isMock { UIApplication.shared.unregisterForRemoteNotifications() }
    }
}
