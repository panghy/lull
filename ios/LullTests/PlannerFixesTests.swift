import XCTest
import SwiftData
@testable import Lull

/// Review fixes for the planner fields (panghy/lull#7): the planner's real answers, lenient decoding, the re-plan pull
/// chain, the local plan while a call runs, the Home doctor banner and the server clock.
@MainActor final class PlannerFixesTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        HTTPStub.headers = [:]
    }

    func day(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
    func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    func makeStore(context: ModelContext? = nil, mock: MockAPIClient? = nil) throws -> (AppStore, MockAPIClient, ModelContext) {
        let mock = mock ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        var ctx = context
        if ctx == nil { let c = try LullSchema.container(inMemory: true); containers.append(c); ctx = c.mainContext }
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: ctx!, session: session, clock: { self.clockNow }, calendar: cal)
        store.replanPullDelay = 0.05
        return (store, mock, ctx!)
    }

    func row(_ id: String, _ kind: String = "nap", at likely: Date, link: String? = nil) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: likely.addingTimeInterval(-900), likely: likely, latest: likely.addingTimeInterval(900), sleepEventId: link)
    }

    func plan(_ rows: [PlanRow], created: Date? = nil) -> PlanDTO { PlanDTO(rows: rows, createdAt: created ?? clockNow) }

    // MARK: 1. The planner's real answers (Fixtures/planner-responses.json, from the planner's own handlers)

    func realAnswer(_ key: String) throws -> Data {
        let path = #filePath.replacingOccurrences(of: "PlannerFixesTests.swift", with: "Fixtures/planner-responses.json")
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: try XCTUnwrap(doc[key], key))
    }

    func testTheRealPlanAnswerDecodesWithEveryRowField() throws {
        let u = try LullJSON.decoder.decode(PlanUpdate.self, from: realAnswer("plan"))
        let rows = try XCTUnwrap(u.plan?.rows)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.map(\.confidence), ["high", "low", "medium", "medium"])
        XCTAssertEqual(rows[3].volumeMl, VolumeRange(min: 90, max: 130))
        XCTAssertNotNil(rows[0].gradient?.ladder, "the gradient with its ladder")
        XCTAssertEqual(u.statusLine, "Asleep at 1:40. Wake him by 3:00.")
    }

    func testTheRealWriteChatAndAnswerBodiesDecode() throws {
        let push = try LullJSON.decoder.decode(PushResponse.self, from: realAnswer("push"))
        XCTAssertEqual(push.results.count, 3)
        XCTAssertEqual(push.update?.plan?.rows.count, 4)
        let chat = try LullJSON.decoder.decode(ChatTurn.self, from: realAnswer("chat"))
        XCTAssertEqual(chat.update?.plan?.rows.count, 4)
        let doctor = try LullJSON.decoder.decode(ChatTurn.self, from: realAnswer("chatDoctor"))
        XCTAssertTrue(doctor.messages.first?.isDoctorLine == true)
        let partial = try LullJSON.decoder.decode(ChatTurn.self, from: realAnswer("partialAnswer"))
        XCTAssertTrue(partial.messages.contains { $0.isDoctorLine })
        let history = try LullJSON.decoder.decode([ChatMessageDTO].self, from: realAnswer("chatHistory"))
        XCTAssertTrue(history.contains { $0.isDoctorLine })
        let sync = try LullJSON.decoder.decode(SyncPage.self, from: realAnswer("sync"))
        XCTAssertEqual(sync.events.count, 3)
        let flagged = try LullJSON.decoder.decode(PlanUpdate.self, from: realAnswer("flagged"))
        XCTAssertNotNil(flagged.plan)
    }

    func testOneOddFieldNeverBreaksTheWholeUpdate() throws {
        let t = #""earliest":"2026-12-08T13:00:00Z","likely":"2026-12-08T13:30:00Z","latest":"2026-12-08T14:00:00Z""#
        let json = """
        {"plan":{"status":"fresh","createdAt":"2026-12-08T12:00:00Z","rows":[
          {"id":"a","kind":"nap",\(t),"confidence":0.7,"volumeMl":"lots","gradient":"none","sleepEventId":5,"why":["x"],"hardLimit":"soon"},
          {"id":"b","kind":"nap","likely":"nope"},
          {"id":"c","kind":"bedtime",\(t),"confidence":"high","volumeMl":{"min":"a"}}]},
         "statusLine":"kept","decision":"broken","question":{"id":1},"activeStatuses":"no","replanAt":"tomorrow-ish"}
        """
        let u = try LullJSON.decoder.decode(PlanUpdate.self, from: Data(json.utf8))
        XCTAssertEqual(u.statusLine, "kept")
        XCTAssertEqual(u.plan?.rows.map(\.id), ["a", "c"], "the row that cannot be read is left out, the others stay")
        XCTAssertNil(u.plan?.rows[0].confidence); XCTAssertNil(u.plan?.rows[0].volumeMl); XCTAssertNil(u.plan?.rows[0].gradient)
        XCTAssertNil(u.plan?.rows[0].sleepEventId); XCTAssertNil(u.plan?.rows[0].hardLimit)
        XCTAssertEqual(u.plan?.rows[1].confidence, "high")
        XCTAssertNil(u.decision); XCTAssertNil(u.question); XCTAssertNil(u.activeStatuses); XCTAssertNil(u.replanAt)
    }

    /// LUL-64: a promoted feed's first due time (`dueAt`, ISO) decodes; an odd shape is dropped without losing the row.
    func testAFeedRowsDueAtDecodesAndABadShapeIsDropped() throws {
        let t = #""earliest":"2026-12-08T13:00:00Z","likely":"2026-12-08T13:30:00Z","latest":"2026-12-08T14:00:00Z""#
        let json = """
        {"plan":{"status":"fresh","createdAt":"2026-12-08T12:00:00Z","rows":[
          {"id":"a","kind":"feed",\(t),"dueNow":true,"dueAt":"2026-12-08T13:10:00Z"},
          {"id":"b","kind":"feed",\(t),"dueNow":true,"dueAt":"2026-12-08T13:10:00.500Z"},
          {"id":"c","kind":"feed",\(t),"dueAt":7},
          {"id":"d","kind":"feed",\(t),"dueAt":"soon"},
          {"id":"e","kind":"feed",\(t)}]},
         "statusLine":"kept"}
        """
        let u = try LullJSON.decoder.decode(PlanUpdate.self, from: Data(json.utf8))
        let rows = try XCTUnwrap(u.plan?.rows)
        XCTAssertEqual(rows.map(\.id), ["a", "b", "c", "d", "e"], "no row is lost to its dueAt")
        let due = try XCTUnwrap(rows[0].dueAt)
        XCTAssertEqual(due.timeIntervalSince1970, try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-08T13:10:00Z")).timeIntervalSince1970)
        XCTAssertEqual(rows[0].feedDue, due, "the reminder is anchored at dueAt")
        XCTAssertNotNil(rows[1].dueAt, "fractional seconds")
        XCTAssertNil(rows[2].dueAt); XCTAssertNil(rows[3].dueAt); XCTAssertNil(rows[4].dueAt)
        XCTAssertEqual(rows[4].feedDue, rows[4].likely, "no dueAt: likely")
    }

    func testAPlanThatCannotBeReadStillLeavesTheStatusLine() throws {
        let u = try LullJSON.decoder.decode(PlanUpdate.self, from: Data(#"{"plan":{"rows":"x"},"statusLine":"hi"}"#.utf8))
        XCTAssertNil(u.plan); XCTAssertEqual(u.statusLine, "hi")
    }

    func testAPlainNumberIsAVolumeToo() throws {
        let v = try LullJSON.decoder.decode(VolumeRange.self, from: Data("120".utf8))
        XCTAssertEqual(v, VolumeRange(min: 120, max: 120))
    }

    // MARK: 2. The pull chain and what cancels it

    func testAnUnrelatedAnswerWithoutAPlanDoesNotCancelAPendingPull() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan([row("n", at: day(15))]), replanAt: clockNow.addingTimeInterval(0.1)))
        store.applyPlanUpdate(PlanUpdate(statusLine: "unrelated"))
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
    }

    func testAnOlderAnswerWithoutReplanAtDoesNotCancelThePull() async throws {
        let (store, mock, _) = try makeStore()
        let older = plan([row("n", at: day(15))], created: clockNow.addingTimeInterval(-60))
        store.applyPlanUpdate(PlanUpdate(plan: plan([row("n", at: day(15))]), replanAt: clockNow.addingTimeInterval(0.1)))
        store.applyPlanUpdate(PlanUpdate(plan: older, statusLine: "older"))
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1, "an older answer says nothing about the call that is still running")
    }

    func testANewerAnswerWithoutReplanAtCancelsThePull() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan([row("n", at: day(15))]), replanAt: clockNow.addingTimeInterval(0.1)))
        let newer = plan([row("n", at: day(15, 30))], created: clockNow.addingTimeInterval(5))
        store.applyPlanUpdate(PlanUpdate(plan: newer, statusLine: "newer"))
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 0)
        XCTAssertEqual(store.plan?.rows.first?.likely, day(15, 30))
    }

    func testAPullThatReturnsAnotherReplanAtSchedulesTheNextOne() async throws {
        let (store, mock, _) = try makeStore()
        var left = 2
        mock.fetchReplanAt = { left -= 1; return left > 0 ? self.clockNow.addingTimeInterval(0.05) : nil }
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(1.2)
        XCTAssertEqual(mock.planPulls, 2, "the second pull ran because the first answer still had a replanAt, then it stopped")
    }

    func testAPullAnswerIsDroppedWhenANewerPlanArrivedMeanwhile() async throws {
        let (store, mock, _) = try makeStore()
        let newer = plan([row("n", at: day(16))], created: clockNow.addingTimeInterval(9))
        mock.onFetchPlan = { store.applyPlanUpdate(PlanUpdate(plan: newer, statusLine: "newer")) }
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.6)
        XCTAssertEqual(store.statusLine, "newer")
    }

    // MARK: 3. A plan with replanAt does not replace the local plan

    func testAnInterimPlanDoesNotReplaceTheLocalShiftOrTurnUpdatingOff() async throws {
        let (store, mock, _) = try makeStore()
        mock.offline = true
        let base = plan([row("nap", at: day(14, 30)), row("bed", "bedtime", at: day(19))], created: clockNow)
        store.applyPlanUpdate(PlanUpdate(plan: base))
        store.log(EventKind.sleep, start: day(14, 50), payload: ["location": "crib"])
        let shifted = try XCTUnwrap(store.plan)
        XCTAssertNotEqual(shifted, base, "the phone moved the later rows")
        XCTAssertTrue(store.updating)
        // The server's interim answer is built from the events it had: older than the phone's plan.
        store.applyPlanUpdate(PlanUpdate(plan: base, statusLine: "interim", replanAt: clockNow.addingTimeInterval(30)))
        XCTAssertEqual(store.plan, shifted, "the shifted plan stays while the call runs")
        XCTAssertTrue(store.updating, "still updating: the real answer has not come")
        // The final answer (no replanAt) replaces it and ends "updating".
        mock.offline = false
        store.applyPlanUpdate(PlanUpdate(plan: plan([row("nap", at: day(14, 50))], created: clockNow.addingTimeInterval(60)), statusLine: "final"))
        XCTAssertEqual(store.plan?.rows.count, 1)
    }

    func testAnInterimPlanOnAnUntouchedPhoneIsShown() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan([row("n", at: day(15))]), replanAt: clockNow.addingTimeInterval(30)))
        XCTAssertEqual(store.plan?.rows.first?.likely, day(15))
    }

    func testUpdatingEndsWhenNoPullIsPossibleAfterAnInterimAnswer() async throws {
        let (store, mock, _) = try makeStore()
        mock.failAlways["fetchPlan"] = .offline
        store.applyPlanUpdate(PlanUpdate(plan: plan([row("n", at: day(15))]), replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.5)
        XCTAssertFalse(store.updating, "a pull that fails does not leave the spinner on")
    }

    // MARK: 4. The clock fallback skips rows that belong to another sleep

    func testTheClockFallbackSkipsARowLinkedToAnotherSleep() {
        let a = row("a", at: day(14), link: "s1"), b = row("b", at: day(14, 40))
        let s2 = EventDTO(id: "s2", type: EventKind.sleep, start: day(14, 5), updatedAt: day(14, 5))
        XCTAssertEqual(HomeModel.row(for: s2, rows: [a, b])?.id, "b", "a is s1's row")
        XCTAssertNil(HomeModel.row(for: s2, rows: [a]), "no free row near: none")
        let s1 = EventDTO(id: "s1", type: EventKind.sleep, start: day(14, 5), updatedAt: day(14, 5))
        XCTAssertEqual(HomeModel.row(for: s1, rows: [a, b])?.id, "a", "its own row first")
    }

    func testTheLocalShiftAlsoSkipsALinkedRow() {
        let a = row("a", at: day(14), link: "s1"), b = row("b", at: day(14, 40))
        let p = plan([a, b, row("bed", "bedtime", at: day(19))])
        let shifted = PlanShift.sleepStarted(plan: p, at: day(15, 10), eventID: "s2")
        XCTAssertEqual(shifted.rows.first { $0.id == "a" }?.likely, day(14), "row a is not moved for another sleep")
        XCTAssertNotEqual(shifted.rows.first { $0.id == "bed" }?.likely, day(19))
    }

    // MARK: 5. The Home doctor banner survives a relaunch and comes from the chat history

    /// A doctor line; LUL-86: only one an answer on Home triggered (`safetyOrigin: "home"`) is a Home banner.
    func doctorLine(_ id: String, at t: Date, origin: String? = "home") -> ChatMessageDTO {
        ChatMessageDTO(id: id, kind: "model", text: "Please call your doctor.", createdAt: t, safety: "doctor", safetyOrigin: origin)
    }

    func testDoctorBannerSurvivesARelaunch() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([doctorLine("d1", at: clockNow.addingTimeInterval(-600))])
        let (store, _, ctx) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertNotNil(store.doctorNotice(on: .home))
        let (again, _, _) = try makeStore(context: ctx, mock: mock)
        XCTAssertNotNil(again.doctorNotice(on: .home), "still there after the app starts again")
    }

    func testADismissedBannerStaysDismissedAcrossRelaunchesUntilANewLine() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([doctorLine("d1", at: clockNow.addingTimeInterval(-600))])
        let (store, _, ctx) = try makeStore(mock: mock)
        await store.refresh()
        store.dismissDoctorNotice(on: .home)
        let (again, _, _) = try makeStore(context: ctx, mock: mock)
        XCTAssertNil(again.doctorNotice(on: .home))
        mock.seedChat([doctorLine("d2", at: clockNow.addingTimeInterval(-60))])
        await again.refresh()
        XCTAssertNotNil(again.doctorNotice(on: .home), "a new doctor line is a new banner")
    }

    func testTheBannerIsBuiltFromTheChatHistoryToo() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([doctorLine("d1", at: clockNow.addingTimeInterval(-600))])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertEqual(store.doctorNotice(on: .home)?.id, "d1", "a line another phone's Home answer made")
        store.dismissDoctorNotice(on: .home)
        await store.refresh()
        XCTAssertNil(store.doctorNotice(on: .home), "dismissed for this id")
    }

    func testAnOldDoctorLineIsNotABannerAnyMore() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([doctorLine("d0", at: clockNow.addingTimeInterval(-3 * 86_400))])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertTrue(store.chat.contains { $0.id == "d0" }, "it stays in the chat")
    }

    func testSignOutClearsTheBannerAndWhatWasDismissed() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([doctorLine("d1", at: clockNow.addingTimeInterval(-600))])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        store.dismissDoctorNotice(on: .home)
        store.wipeLocal()
        XCTAssertNil(store.doctorNotice(on: .home))
        await store.refresh()
        XCTAssertNotNil(store.doctorNotice(on: .home), "what was dismissed went with the account")
    }

    // MARK: 6. The server's clock

    func testThePullWaitsForTheServersClockNotThePhones() async throws {
        let (store, mock, _) = try makeStore()
        mock.serverTimeOffset = 0.4 // the server is 0.4 s ahead: its replanAt is already 0.4 s closer than it looks
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.5)))
        await wait(0.35)
        XCTAssertEqual(mock.planPulls, 1, "0.5 - 0.4 + 0.05 = 0.15 s, not 0.55 s")
    }

    func testAServerBehindThePhoneWaitsLonger() async throws {
        let (store, mock, _) = try makeStore()
        mock.serverTimeOffset = -0.5
        store.applyPlanUpdate(PlanUpdate(replanAt: clockNow.addingTimeInterval(0.1)))
        await wait(0.3)
        XCTAssertEqual(mock.planPulls, 0, "0.1 + 0.5 + 0.05 s")
        await wait(0.8)
        XCTAssertEqual(mock.planPulls, 1)
    }

    func testTheRealClientReadsTheDateHeader() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        let client = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
        XCTAssertEqual(client.serverTimeOffset, 0)
        HTTPStub.headers = ["Date": "Tue, 08 Dec 2026 12:00:00 GMT"]
        HTTPStub.respond = { _, _ in (200, #"{"activeStatuses":[]}"#) }
        _ = try await client.fetchPlan()
        let expected = Date(timeIntervalSince1970: 1_796_731_200).timeIntervalSinceNow
        XCTAssertEqual(client.serverTimeOffset, expected, accuracy: 5)
    }

    func testTheSyncServerTimeIsUsedToo() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        let client = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
        let t = Date().addingTimeInterval(120)
        HTTPStub.respond = { _, _ in (200, #"{"events":[],"cursor":"0","hasMore":false,"serverTime":"\#(LullJSON.string(t))"}"#) }
        _ = try await client.sync(since: nil, limit: 10)
        XCTAssertEqual(client.serverTimeOffset, 120, accuracy: 3)
    }

    // MARK: 7. Queued writes are checked again when the pull returns

    func testAWriteQueuedWhileThePullRunsKeepsTheLocalPlan() async throws {
        let (store, mock, _) = try makeStore()
        mock.onFetchPlan = {
            mock.offline = true
            store.log(EventKind.note, payload: ["text": "x"])
        }
        store.applyPlanUpdate(PlanUpdate(statusLine: "before", replanAt: clockNow.addingTimeInterval(0.05)))
        await wait(0.6)
        XCTAssertEqual(mock.planPulls, 1)
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertEqual(store.statusLine, "before", "the pulled plan does not have that write: it is not applied")
    }

    // MARK: 8. Onboarding answers after sign-out

    func testAnAnswerThatArrivesAfterSignOutIsDropped() async throws {
        let (store, mock, _) = try makeStore()
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.step = .questions
        await m.loadQuestions()
        for _ in m.questionSet!.items { m.answerQuestion(text: "he has a fever") }
        mock.onAnswer = { store.wipeLocal() }
        let ok = await m.submitAnswers()
        XCTAssertFalse(ok)
        XCTAssertNotEqual(m.step, .backfill)
        XCTAssertNil(store.doctorNotice(on: .onboarding), "the old account's doctor line does not reach the next one")
        XCTAssertTrue(store.chat.isEmpty)
    }
}
