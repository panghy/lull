import XCTest
import SwiftData
@testable import Lull

/// Two phones in one family: the other parent's writes arrive by the server's silent 'sync' push (no polling in the app).
@MainActor final class SyncPushTests: XCTestCase {
    var cal = Calendar.current
    var clockNow: Date!
    var containers: [ModelContainer] = []
    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        HTTPStub.requests = []; HTTPStub.respond = { _, _ in (200, "{}") }; HTTPStub.headers = [:]
    }

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal), mock)
    }

    func testASilentSyncPushPullsTheEventsAndTheAskTabsMessages() async throws {
        let (store, mock) = try makeStore()
        await store.refresh()
        let before = store.chat.count
        mock.injectOtherPhone(message: ChatMessageDTO(id: "from-other-phone", kind: "parent", text: "Is he due a nap?", createdAt: clockNow))
        let pulled = await store.handleSyncPush()
        XCTAssertTrue(pulled)
        XCTAssertEqual(store.chat.count, before + 1, "the Ask tab's messages come with the same pull")
    }

    func http(device: String?) -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" }, deviceProvider: { device })
    }

    func testEveryRequestNamesThisDeviceSoTheServerSkipsTheSender() async throws {
        _ = try? await http(device: "abc123").settings()
        XCTAssertEqual(HTTPStub.requests.last?.request.value(forHTTPHeaderField: "X-Lull-Device"), "abc123")
        HTTPStub.requests = []
        _ = try? await http(device: nil).settings()
        XCTAssertNil(HTTPStub.requests.last?.request.value(forHTTPHeaderField: "X-Lull-Device"), "no push token yet: the server falls back to the session's device")
    }

    func testThePushTokenIsKeptAsTheDeviceName() {
        let id = DeviceIdentity()
        XCTAssertNil(id.name)
        id.setPushToken(Data([0xAB, 0x01, 0xFF]))
        XCTAssertEqual(id.name, "ab01ff")
    }

    // MARK: Returning to the app shows the planning light, not "plan not refreshed"

    func staleStore() async throws -> (AppStore, MockAPIClient) {
        let (store, mock) = try makeStore()
        mock.offline = true
        await store.refresh()
        XCTAssertTrue(store.planNotRefreshed, "the last pull failed: the cached plan is old")
        mock.offline = false
        return (store, mock)
    }

    func testWhileTheForegroundPullRunsThePlanningLightShowsAndTheStaleMessageDoesNot() async throws {
        let (store, mock) = try await staleStore()
        XCTAssertTrue(store.planStaleShown)
        let gate = AsyncGate()
        mock.onSnapshot = { await gate.wait() }
        let pull = Task { await store.refresh(showPlanning: true) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(store.isPlanning, "the same planning light as an update")
        XCTAssertFalse(store.planStaleShown, "and no stale message or dimming while it loads")
        await gate.open()
        await pull.value
        XCTAssertFalse(store.isPlanning); XCTAssertFalse(store.planStaleShown); XCTAssertFalse(store.planNotRefreshed)
    }

    func testIfThePullFailsTheStaleMessageComesBack() async throws {
        let (store, mock) = try await staleStore()
        mock.offline = true
        await store.refresh(showPlanning: true)
        XCTAssertTrue(store.planStaleShown)
        XCTAssertFalse(store.isPlanning)
    }

    func testASyncPushPullIsSilent() async throws {
        let (store, mock) = try await staleStore()
        let gate = AsyncGate()
        mock.onSnapshot = { await gate.wait() }
        let pull = Task { await store.handleSyncPush() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(store.isPlanning, "pushes show no animation")
        XCTAssertTrue(store.planStaleShown, "and do not hide the message")
        await gate.open()
        _ = await pull.value
    }
}

/// Holds a mock pull until the test opens it.
actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if opened { return }; await withCheckedContinuation { waiters.append($0) } }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters = [] }
}
