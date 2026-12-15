import XCTest
import SwiftData
@testable import Lull

/// Several babies: `X-Lull-Baby` on every baby-scoped request, each baby's cache and sync cursor, the offline queue sending
/// each write with its own baby, the switch, a cache from before babies, and the recovery from `404 baby_not_found`.
@MainActor final class MultiBabyStoreTests: XCTestCase {
    var cal = Calendar.current
    var clockNow = Date()
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
    let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func makeMock(twoBabies: Bool = true) -> MockAPIClient {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.calendar = cal
        mock.baby = theo
        if twoBabies { mock.addBaby(mia, awakeDay: true) }
        return mock
    }

    func makeStore(_ mock: MockAPIClient, container: ModelContainer? = nil) throws -> (AppStore, ModelContainer) {
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.multi.\(UUID().uuidString)")!)
        return (store, c)
    }

    // MARK: The wire

    func testTheHeaderGoesOnScopedRequestsAndNotOnTheBabyList() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStub.self]
        HTTPStub.requests = []
        HTTPStub.respond = { req, _ in
            if req.url!.path.hasSuffix("/babies") { return (200, #"{"babies":[]}"#) }
            return (200, Fixtures.syncPage(events: [], cursor: "1", hasMore: false))
        }
        let api = HTTPAPIClient(base: URL(string: "https://lull.test/api")!, session: URLSession(configuration: config), tokenProvider: { "tok" })
        _ = try await BabyScope.$current.withValue("b2") { try await api.sync(since: nil, limit: 10) }
        _ = try await BabyScope.$current.withValue("b2") { try await api.babies() }
        _ = try await api.sync(since: nil, limit: 10)
        XCTAssertEqual(HTTPStub.requests.count, 3)
        XCTAssertEqual(HTTPStub.requests[0].request.value(forHTTPHeaderField: "X-Lull-Baby"), "b2")
        XCTAssertNil(HTTPStub.requests[1].request.value(forHTTPHeaderField: "X-Lull-Baby"), "the baby list is a family route")
        XCTAssertNil(HTTPStub.requests[2].request.value(forHTTPHeaderField: "X-Lull-Baby"), "no scope, no header")
    }

    func testTheServersBabyErrorsAreRecognised() {
        XCTAssertTrue(APIError.server(404, #"{"error":{"code":"baby_not_found","message":"x"}}"#).isBabyNotFound)
        XCTAssertFalse(APIError.server(404, #"{"error":{"code":"not_found"}}"#).isBabyNotFound)
        XCTAssertTrue(APIError.server(409, #"{"error":{"code":"app_update_required"}}"#).isAppUpdateRequired)
        XCTAssertFalse(APIError.offline.isBabyNotFound)
    }

    // MARK: A cache from before babies

    func testACacheFromBeforeBabiesBecomesTheFirstBabysOnTheFirstPull() async throws {
        let mock = makeMock(twoBabies: false)
        let (store, _) = try makeStore(mock)
        let e = store.log(EventKind.diaper, payload: ["kind": "wet"])
        XCTAssertNil(store.currentBabyID)
        store.saveBlob("plan", PlanDTO(rows: [], createdAt: clockNow))
        await store.refresh()
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertNotNil(store.event(id: e.id), "the event stays on screen")
        XCTAssertEqual(store.blob("cursor", String.self, baby: theo.id) != nil, true, "the cursor is the baby's")
        XCTAssertNotNil(store.blob("cursor", String.self), "and read for the baby on screen")
        let row = try XCTUnwrap(store.context.fetch(FetchDescriptor<CachedEvent>()).first { $0.id == e.id })
        XCTAssertEqual(row.babyId, theo.id)
    }

    func testAnInstallWithASavedBabyAdoptsItAtLaunch() throws {
        let mock = makeMock(twoBabies: false)
        let (first, c) = try makeStore(mock)
        first.log(EventKind.diaper, payload: ["kind": "wet"])
        // what an older build saved: the baby under the plain key, rows with no baby
        let legacy = CacheBlob(key: "baby", data: try LullJSON.encoder.encode(theo), updatedAt: clockNow)
        c.mainContext.insert(legacy); try c.mainContext.save()
        let (store, _) = try makeStore(mock, container: c)
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertEqual(store.baby?.name, "Theo")
        XCTAssertEqual(store.events.count, 1)
    }

    // MARK: Switching and each baby's cache

    func testEachBabyHasItsOwnEventsPlanAndCursor() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertEqual(store.babies.map(\.name), ["Theo", "Mia"])
        let theoEvents = Set(store.events.map(\.id))
        XCTAssertFalse(theoEvents.isEmpty)
        store.switchBaby(to: mia.id)
        XCTAssertEqual(store.baby?.name, "Mia")
        XCTAssertTrue(store.events.isEmpty, "nothing of Theo's shows for Mia before her pull")
        await store.refresh()
        let miaEvents = Set(store.events.map(\.id))
        XCTAssertFalse(miaEvents.isEmpty)
        XCTAssertTrue(miaEvents.isDisjoint(with: theoEvents))
        XCTAssertEqual(store.home.phase, .awake, "Mia's own day")
        XCTAssertNotNil(store.blob("cursor", String.self, baby: mia.id))
        XCTAssertNotNil(store.blob("cursor", String.self, baby: theo.id))
        XCTAssertNotEqual(store.blob("plan", PlanDTO.self, baby: mia.id), store.blob("plan", PlanDTO.self, baby: theo.id))
        // back to Theo: his cache shows at once, before any pull
        mock.offline = true
        store.switchBaby(to: theo.id)
        XCTAssertEqual(Set(store.events.map(\.id)), theoEvents)
        XCTAssertEqual(store.baby?.name, "Theo")
        XCTAssertTrue(mock.babyHeaders.contains(mia.id) && mock.babyHeaders.contains(theo.id))
    }

    /// Each baby's chat brings its own suggested follow-up: a switch shows the other baby's (from its cache), never the last one's.
    func testTheChatSuggestionFollowsTheBaby() async throws {
        let mock = makeMock()
        mock.chatSuggestions = ["When should Theo nap?", "When should Mia nap?"]
        let (store, _) = try makeStore(mock)
        await store.refresh()
        await store.send("how is the day going")
        XCTAssertEqual(store.chatSuggestion, "When should Theo nap?")
        store.switchBaby(to: mia.id)
        XCTAssertNil(store.chatSuggestion, "Mia's thread is empty: the default, not Theo's")
        await store.send("how is the day going")
        XCTAssertEqual(store.chatSuggestion, "When should Mia nap?")
        mock.offline = true
        store.switchBaby(to: theo.id)
        XCTAssertEqual(store.chatSuggestion, "When should Theo nap?", "Theo's, from his cached thread")
    }

    func testEveryScopedRequestAfterTheBabyIsKnownCarriesItsHeader() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        store.switchBaby(to: mia.id)
        await store.refresh()
        let before = mock.babyHeaders.count
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        await store.send("is the nap on track")
        await store.refreshChat()
        let after = Array(mock.babyHeaders.dropFirst(before))
        XCTAssertFalse(after.isEmpty)
        XCTAssertEqual(Set(after.compactMap { $0 }), [mia.id])
        XCTAssertFalse(after.contains(nil), "no write without a header: with two babies it would be refused")
    }

    func testTheCurrentBabyIsKeptPerPhoneAcrossARelaunch() async throws {
        let mock = makeMock()
        let (store, c) = try makeStore(mock)
        await store.refresh()
        store.switchBaby(to: mia.id)
        let (again, _) = try makeStore(mock, container: c)
        XCTAssertEqual(again.currentBabyID, mia.id)
        XCTAssertEqual(again.baby?.name, "Mia")
        XCTAssertEqual(again.babies.count, 2)
    }

    // MARK: The offline queue

    func testQueuedWritesGoOutWithTheirOwnBabysHeader() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        mock.offline = true
        let forTheo = store.log(EventKind.diaper, payload: ["kind": "wet"])
        store.switchBaby(to: mia.id)
        let forMia = store.log(EventKind.diaper, payload: ["kind": "dirty"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 2)
        mock.offline = false
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        let sent = Dictionary(mock.pushHeaders.flatMap { p in p.ids.map { ($0, p.baby) } }, uniquingKeysWith: { $1 })
        XCTAssertEqual(sent[forTheo.id] ?? nil, theo.id, "Theo's diaper went as Theo's, though Mia is on screen")
        XCTAssertEqual(sent[forMia.id] ?? nil, mia.id)
        XCTAssertTrue(mock.events(of: theo.id).contains { $0.id == forTheo.id })
        XCTAssertTrue(mock.events(of: mia.id).contains { $0.id == forMia.id })
        XCTAssertNil(store.event(id: forTheo.id), "and it does not show on Mia's screen")
    }

    func testAnotherBabysWriteDoesNotPutItsPlanOnScreen() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        mock.offline = true
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        store.switchBaby(to: mia.id)
        mock.offline = false
        await store.refresh()
        let miaPlan = store.plan
        XCTAssertEqual(miaPlan?.rows.first?.id, "m-n2")
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.plan, miaPlan, "Theo's answer (his plan) did not replace Mia's")
    }

    func testAnotherBabysAnswerPlanIsKeptInThatBabysCache() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        XCTAssertNil(store.blob("plan", PlanDTO.self, baby: theo.id)?.note)
        mock.offline = true
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        store.switchBaby(to: mia.id)
        mock.offline = false
        mock.planFlaggedNote = "Theo's new plan"   // the answer to Theo's write carries this
        await store.flush()
        XCTAssertEqual(store.blob("plan", PlanDTO.self, baby: theo.id)?.note, "Theo's new plan", "kept for when Theo is shown")
        XCTAssertNotEqual(store.plan?.note, "Theo's new plan", "and not on Mia's screen")
    }

    // MARK: A baby removed elsewhere

    func testARemovedBabyOnScreenSwitchesToTheFirstOneWithANotice() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        store.switchBaby(to: mia.id)
        await store.refresh()
        XCTAssertFalse(store.events.isEmpty)
        mock.serverRemoveBaby(mia.id)
        await store.refresh()   // the pull for Mia answers 404 baby_not_found
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertEqual(store.baby?.name, "Theo")
        XCTAssertEqual(store.babies.map(\.id), [theo.id])
        XCTAssertEqual(store.babyNotice, "Mia was removed on another phone. Now showing Theo.")
        let rows = try store.context.fetch(FetchDescriptor<CachedEvent>())
        XCTAssertFalse(rows.contains { $0.babyId == mia.id }, "her cache is gone")
        XCTAssertNil(store.blob("cursor", String.self, baby: mia.id), "and her cursor")
    }

    func testTheWritesOfARemovedBabyAreDropped() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        store.switchBaby(to: mia.id)
        await store.refresh()
        mock.offline = true
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 1)
        mock.serverRemoveBaby(mia.id)
        mock.offline = false
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0, "it can never land: dropped, not retried")
        XCTAssertEqual(store.currentBabyID, theo.id)
    }

    func testABabyRemovedElsewhereLeavesTheListWithoutTouchingTheOneOnScreen() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        store.switchBaby(to: mia.id); await store.refresh()
        store.switchBaby(to: theo.id); await store.refresh()
        mock.serverRemoveBaby(mia.id)
        await store.refreshBabies()
        XCTAssertEqual(store.babies.map(\.id), [theo.id])
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertNil(store.babyNotice, "the baby on screen did not change")
        XCTAssertFalse(try store.context.fetch(FetchDescriptor<CachedEvent>()).contains { $0.babyId == mia.id })
    }

    // MARK: Sign out

    func testSigningOutForgetsTheBabies() async throws {
        let mock = makeMock()
        let (store, _) = try makeStore(mock)
        await store.refresh()
        store.switchBaby(to: mia.id)
        store.wipeLocal()
        XCTAssertNil(store.currentBabyID)
        XCTAssertTrue(store.babies.isEmpty)
        XCTAssertNil(store.blob("currentBaby", String.self))
    }
}
