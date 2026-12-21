import XCTest
import SwiftData
@testable import Lull

/// The fields the planner (panghy/lull#6, server/README.md "Planner") returns: `update.replanAt`, `safety: "doctor"`,
/// `plan.note`, `rows[].sleepEventId` and reasoning `off`.
@MainActor final class PlannerFieldsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        clockNow = now
    }

    func day(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }

    func makeStore(seed: Bool = false) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: seed)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.replanPullDelay = 0.05
        return (store, mock, session)
    }

    func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    func http() -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
    }

    // MARK: 1. replanAt

    func testReplanAtTriggersOnePullAfterTheTime() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(statusLine: "waiting", replanAt: clockNow.addingTimeInterval(0.1)))
        XCTAssertEqual(mock.planPulls, 0, "not before the time")
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
        XCTAssertEqual(store.statusLine, "pulled", "the pulled update is applied")
    }

    func testANewerUpdateWithoutReplanAtCancelsThePull() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.1)))
        let newer = PlanDTO(rows: [], createdAt: clockNow.addingTimeInterval(5))
        store.applyPlanUpdate(PlanUpdate(plan: newer, statusLine: "newer"))
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 0, "nothing is pending any more")
        XCTAssertEqual(store.statusLine, "newer")
    }

    func testANewerReplanAtReplacesTheOldOne() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.1)))
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.4)))
        await wait(0.3)
        XCTAssertEqual(mock.planPulls, 0, "the first time was replaced")
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1, "one pull, at the newer time")
    }

    func testTheSameUpdateTwiceStillPullsOnce() async throws {
        let (store, mock, _) = try makeStore()
        let u = PlanUpdate(replanAt: clockNow.addingTimeInterval(0.1))
        store.applyPlanUpdate(u); store.applyPlanUpdate(u)
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
    }

    func testAPullThatKeepsAskingForAnotherStopsAfterTwelve() async throws {
        let (store, mock, _) = try makeStore()
        store.replanPullDelay = 0.01
        mock.fetchReplanAt = { self.clockNow }
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow))
        await wait(2.5)
        XCTAssertEqual(mock.planPulls, 12, "a server that always has one more call waiting does not make a loop")
    }

    func testTheChainAlsoStopsAfterTheTimeLimit() async throws {
        let (store, mock, _) = try makeStore()
        store.replanPullDelay = 0.1
        store.maxReplanSpan = 0.5
        mock.fetchReplanAt = { self.clockNow }
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow))
        await wait(2)
        XCTAssertTrue((3...6).contains(mock.planPulls), "about 5 pulls fit in 0.5 s, not 12: \(mock.planPulls)")
    }

    func testSignOutCancelsThePull() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.1)))
        store.wipeLocal()
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 0)
    }

    func testAPullAnswerAfterANewerUpdateIsDropped() async throws {
        let (store, mock, _) = try makeStore()
        mock.onFetchPlan = { store.applyPlanUpdate(PlanUpdate(plan: PlanDTO(rows: [], createdAt: self.clockNow.addingTimeInterval(5)), statusLine: "newer")) }
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
        XCTAssertEqual(store.statusLine, "newer", "the late answer of the pull does not overwrite it")
    }

    func testNoPullWhileWritesAreQueued() async throws {
        let (store, mock, _) = try makeStore()
        mock.offline = true
        store.log(EventKind.note, payload: ["text": "x"])
        XCTAssertEqual(store.pendingCount, 1)
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.5)
        mock.offline = false
        XCTAssertEqual(mock.planPulls, 0, "a plan without the unsent events must not replace the phone's")
    }

    func testPullFailuresAreQuiet() async throws {
        let (store, mock, session) = try makeStore()
        mock.failOnce["fetchPlan"] = .offline
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.5)
        XCTAssertNil(store.lastError)
        XCTAssertNotNil(session.token)
        mock.missingRoutes = ["plan"]
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.5)
        XCTAssertNil(store.lastError)
        XCTAssertNotNil(session.token)
    }

    func testReplanAtOnAWriteAnswerSchedulesThePull() async throws {
        let (store, mock, _) = try makeStore()
        mock.replanAt = clockNow.addingTimeInterval(0.05)
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
    }

    func testReplanAtInAChatTurnSchedulesThePull() async throws {
        let (store, mock, _) = try makeStore()
        mock.replanAt = clockNow.addingTimeInterval(0.05)
        await store.send("he fell asleep at 2")
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
    }

    func testGetPlanOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"statusLine":"x","activeStatuses":[],"replanAt":"2026-12-08T12:00:25Z"}"#) }
        let u = try await http().fetchPlan()
        XCTAssertEqual(u.statusLine, "x")
        XCTAssertNotNil(u.replanAt)
        XCTAssertEqual(HTTPStub.requests.last?.request.httpMethod, "GET")
        XCTAssertEqual(HTTPStub.requests.last?.request.url?.path, "/api/plan")
    }

    // MARK: 2. The doctor line

    func testSafetyIsDecodedOnAChatMessage() throws {
        let m = try LullJSON.decoder.decode(ChatMessageDTO.self, from: Data(#"{"id":"1","kind":"model","text":"Call your doctor.","createdAt":"2026-12-08T12:00:00Z","safety":"doctor"}"#.utf8))
        XCTAssertEqual(m.safety, "doctor")
        XCTAssertTrue(m.isDoctorLine)
        let plain = try LullJSON.decoder.decode(ChatMessageDTO.self, from: Data(#"{"id":"2","kind":"model","text":"Hi","createdAt":"2026-12-08T12:00:00Z"}"#.utf8))
        XCTAssertNil(plain.safety); XCTAssertFalse(plain.isDoctorLine)
    }

    func testDoctorLineFromAChatTurnStaysInTheChat() async throws {
        let (store, _, _) = try makeStore()
        await store.send("he has a fever")
        XCTAssertNil(store.doctorNotice(on: .home), "LUL-86: a chat message's line is not on Home")
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine }, "it is in the chat")
    }

    func testDoctorLineFromAnAnswerToAQuestion() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false, question: true)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        await store.refresh()
        let q = try XCTUnwrap(store.question)
        await store.answer(q, answers: [QuestionAnswer(itemId: "i1", option: "fever", text: nil, skipped: false)], on: .home)
        XCTAssertNotNil(store.doctorNotice(on: .home))
    }

    func testDoctorLineAlsoComesWithAPartialAnswer() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false, question: true)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        await store.refresh()
        let q = try XCTUnwrap(store.question)
        XCTAssertEqual(q.items.count, 2)
        // one of two items answered: the set stays open with the other item, and the doctor line is already there
        await store.answer(q, answers: [QuestionAnswer(itemId: "i1", option: "fever", text: nil, skipped: false)], on: .home)
        XCTAssertNotNil(store.doctorNotice(on: .home))
        XCTAssertEqual(store.question?.items.map(\.id), ["i2"], "only the item still waiting")
    }

    func testOnboardingAnswersShowTheDoctorLineToo() async throws {
        let (store, mock, _) = try makeStore()
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.step = .questions
        await m.loadQuestions()
        for item in m.questionSet!.items { m.answerQuestion(text: "he has a fever") ; _ = item }
        _ = await m.submitAnswers()
        XCTAssertNotNil(store.doctorNotice(on: .onboarding))
        XCTAssertEqual(m.step, .backfill)
    }

    func testDoctorNoticeCanBeDismissedAndSignOutClearsIt() async throws {
        let (store, mock, _) = try makeStore()
        mock.seedChat([ChatMessageDTO(id: "h1", kind: "model", text: "Please call your doctor.", createdAt: clockNow, safety: "doctor",
                                      safetyOrigin: "home")])
        await store.refresh()
        XCTAssertNotNil(store.doctorNotice(on: .home))
        store.dismissDoctorNotice(on: .home)
        XCTAssertNil(store.doctorNotice(on: .home))
        mock.seedChat([ChatMessageDTO(id: "h2", kind: "model", text: "Please call your doctor.", createdAt: clockNow, safety: "doctor",
                                      safetyOrigin: "home")])
        await store.refresh()
        XCTAssertNotNil(store.doctorNotice(on: .home), "a new line is a new banner")
        store.wipeLocal()
        XCTAssertNil(store.doctorNotice(on: .home))
    }

    // MARK: 3. plan.note and rows[].sleepEventId

    func testPlanNoteAndRowFieldsDecode() throws {
        let json = #"{"id":"p","status":"flagged","note":"Wake windows look long for his age.","createdAt":"2026-12-08T12:00:00Z","rows":[{"id":"nap-2","kind":"nap","earliest":"2026-12-08T13:00:00Z","likely":"2026-12-08T13:30:00Z","latest":"2026-12-08T14:00:00Z","sleepEventId":"abc","confidence":"medium","volumeMl":{"min":90,"max":130}}]}"#
        let p = try LullJSON.decoder.decode(PlanDTO.self, from: Data(json.utf8))
        XCTAssertEqual(p.note, "Wake windows look long for his age.")
        XCTAssertEqual(p.rows[0].sleepEventId, "abc")
        XCTAssertEqual(p.rows[0].confidence, "medium")
        XCTAssertEqual(p.rows[0].volumeMl, VolumeRange(min: 90, max: 130))
    }

    func testFlaggedPlanNoteIsShownOnlyWhileFlagged() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: PlanDTO(rows: [], status: "flagged", note: "Check the nap times.", createdAt: now)))
        XCTAssertEqual(store.planNote, "Check the nap times.")
        store.applyPlanUpdate(PlanUpdate(plan: PlanDTO(rows: [], status: "fresh", note: "old note", createdAt: now)))
        XCTAssertNil(store.planNote)
    }

    func testLocalShiftKeepsTheNote() {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        var plan = PlanDTO(rows: [mock.napRow(id: "n", likely: day(15, 45))], status: "flagged", note: "Careful.", createdAt: now)
        plan.rows[0].sleepEventId = "s1"
        let shifted = PlanShift.shift(plan, from: day(10), by: 3600)
        XCTAssertEqual(shifted.note, "Careful.")
        XCTAssertEqual(shifted.rows[0].sleepEventId, "s1")
    }

    func twoNaps() -> (PlanDTO, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        return (PlanDTO(rows: [mock.napRow(id: "nap-1", likely: day(9, 20)), mock.napRow(id: "nap-2", likely: day(10, 40))], createdAt: now), mock)
    }

    func testTheRowThatNamesTheSleepIsTheOneUsed() {
        var (plan, _) = twoNaps()
        // 10:10 is nearer to nap-2 by the clock, but the planner says this sleep is nap-1
        let sleep = EventDTO(id: "sleep-x", type: EventKind.sleep, start: day(10, 10), updatedAt: now)
        XCTAssertEqual(HomeModel.row(for: sleep, rows: plan.rows)?.id, "nap-2", "no id: nearest by time, as before")
        plan.rows[0].sleepEventId = sleep.id
        XCTAssertEqual(HomeModel.row(for: sleep, rows: plan.rows)?.id, "nap-1")
        let home = HomeModel.make(events: [sleep], plan: plan, now: day(10, 30), calendar: cal)
        XCTAssertEqual(home.sleepRow?.id, "nap-1")
    }

    func testBackupNudgesFollowTheRowThatNamesTheSleep() {
        var (plan, mock) = twoNaps()
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: day(10, 10), end: day(11, 30), updatedAt: now)
        plan.rows[0].sleepEventId = sleep.id
        let ids = LocalNudges(center: PlannerFieldsTests.FakeCenter()).points(plan: plan, events: [sleep], now: day(8)).map(\.id)
        XCTAssertFalse(ids.contains { $0.hasPrefix("nap-1.") }, "nap-1 was slept: its nudges are gone \(ids)")
        XCTAssertTrue(ids.contains { $0.hasPrefix("nap-2.") }, "nap-2 is still ahead \(ids)")
        _ = mock
    }

    @MainActor final class FakeCenter: NudgeCenter {
        func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void) { completion([]) }
        func remove(_ ids: [String]) {}
        func add(_ r: UNNotificationRequest) {}
    }

    func testTheLocalShiftUsesTheNamedRow() {
        var (plan, _) = twoNaps()
        plan.rows[0].sleepEventId = "s1"
        // asleep at 10:10 (nearer nap-2 by the clock), awake at 12:30: far too long for nap-1, so the rows after it move
        let named = PlanShift.sleepEnded(plan: plan, sleepStart: day(10, 10), at: day(12, 30), eventID: "s1")
        let moved = zip(plan.rows, named.rows).map { $1.likely.timeIntervalSince($0.likely) }
        XCTAssertEqual(moved[0], 0, "the sleeping row itself stays")
        XCTAssertEqual(moved[1], 3600, "nap-2 moves by the capped hour")
        let unnamed = PlanShift.sleepEnded(plan: plan, sleepStart: day(10, 10), at: day(12, 30))
        XCTAssertNotEqual(zip(plan.rows, unnamed.rows).map { $1.likely.timeIntervalSince($0.likely) }[1], 3600, "without the id the clock picks nap-2")
    }

    // MARK: 4. Reasoning off

    func testReasoningOffIsKeptWhenTheServerHasIt() async throws {
        let (store, mock, _) = try makeStore()
        mock.seedReasoning("off")
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        XCTAssertEqual(m.reasoningOptions, ["low", "medium", "high"])
        m.step = .key; m.keyText = "sk-or-v1-abcdef123456"
        _ = await m.saveKey()
        XCTAssertEqual(m.reasoning, "off", "the parent's earlier choice is not overwritten")
        XCTAssertEqual(m.reasoningOptions, ["off", "low", "medium", "high"])
        _ = await m.saveModel()
        XCTAssertEqual(mock.lastSettingsUpdate?.reasoning, "off")
    }

    func testSettingsCanChooseOff() async throws {
        let (store, mock, _) = try makeStore()
        let model = SettingsModel(api: mock, store: store)
        await model.load()
        await model.setReasoning("off")
        XCTAssertEqual(model.settings?.reasoning, "off")
    }
}
