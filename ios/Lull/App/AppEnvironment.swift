import Foundation
import SwiftData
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
    var apnsToken: String?

    private init() {
        let env = ProcessInfo.processInfo.environment
        isMock = env["LULL_MOCK"] == "1"
        session = SessionStore(useKeychain: !isMock)
        let underTest = env["XCTestConfigurationFilePath"] != nil
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        container = try! LullSchema.container(inMemory: isMock || underTest)

        var clock: () -> Date = { Date() }
        if let fixed = env["LULL_NOW"] {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
            if let base = f.date(from: fixed) {
                let up = ProcessInfo.processInfo.systemUptime
                clock = { base.addingTimeInterval(ProcessInfo.processInfo.systemUptime - up) }
            }
        }
        if isMock {
            session.token = "mock-token"
            api = MockAPIClient(clock: clock, seed: env["LULL_SEED"] != "0", decision: env["LULL_DECISION"] == "1",
                                question: env["LULL_QUESTION"] == "1", offline: env["LULL_OFFLINE"] == "1")
        } else {
            let s = session
            api = HTTPAPIClient(tokenProvider: { s.token })
        }
        store = AppStore(api: api, context: container.mainContext, clock: clock)
        let n = nudges
        store.onSyncFailed = { plan in if let plan { n.schedule(plan: plan) } }
        store.onSyncOK = { n.clear() }
    }

    func registerPush(token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        apnsToken = hex
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        Task { try? await api.registerDevice(apnsToken: hex, build: build) }
    }
}
