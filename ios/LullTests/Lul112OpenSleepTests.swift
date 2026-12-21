import XCTest
import SwiftData
@testable import Lull

/// LUL-112: starting a sleep while one is open asks instead (app half). The copy, the Woke earlier bounds, each button, a 409 from the
/// server (two phones racing), the `X-Lull-Caps` header (app yes, Lock Screen / widget writes no), and History's "Ended automatically" note.
@MainActor final class Lul112OpenSleepTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow: Date!
    var containers: [ModelContainer] = []
    let milo = BabyRef(name: "Milo", pronoun: .he)

    override func setUp() async throws {
        clockNow = at(14, 50)
        Fmt.use24hOverride = false
    }
    override func tearDown() { Fmt.use24hOverride = nil }

    func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: h, minute: m))! }

    func info(start: Date? = nil, night: Bool = false, expected: Date? = nil, by: OpenSleepInfo.StartedBy? = nil, id: String = "5e5e5e5e-0000-4000-8000-000000000001") -> OpenSleepInfo {
        OpenSleepInfo(id: id, start: start ?? at(14, 10), isNight: night, expectedWakeAt: expected, startedBy: by)
    }
    func ask(_ i: OpenSleepInfo? = nil, newStart: Date? = nil, now: Date? = nil, baby: BabyRef? = nil, latestWake: Date? = nil) -> OpenSleepAsk {
        OpenSleepAsk(open: i ?? info(), newStart: newStart ?? at(14, 50), location: "crib", now: now ?? at(14, 50), baby: baby ?? milo, latestWake: latestWake, calendar: cal)
    }

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.112.\(UUID().uuidString)")!)
        return (store, mock)
    }
    private func sleeps(_ s: AppStore) -> [EventDTO] { s.events.filter { $0.type == EventKind.sleep && !$0.deleted } }

    // MARK: The copy

    func testNapCopy() { XCTAssertEqual(ask().title, "Milo's 2:10 PM nap is still going.") }
    func testNightCopy() {
        XCTAssertEqual(ask(info(start: at(19, 5), night: true), newStart: at(23, 0), now: at(23, 0)).title, "Milo's night sleep from 7:05 PM is still going.")
    }
    func testAnotherCaregiverCopy() {
        let by = OpenSleepInfo.StartedBy(memberId: "m-sam", name: "Sam")
        XCTAssertEqual(ask(info(by: by)).title, "Sam started a nap at 2:10 PM. Is Milo still asleep?")
    }
    func testANamelessBabyUsesThePronoun() {
        let they = BabyRef(name: nil, pronoun: .they), she = BabyRef(name: nil, pronoun: .she)
        XCTAssertEqual(ask(baby: they).title, "Their 2:10 PM nap is still going.")
        XCTAssertEqual(ask(baby: she).title, "Her 2:10 PM nap is still going.")
        let by = OpenSleepInfo.StartedBy(memberId: "m-sam", name: "Sam")
        XCTAssertEqual(ask(info(by: by), baby: they).title, "Sam started a nap at 2:10 PM. Are they still asleep?")
    }
    func testANamelessCaregiverFallsBackToTheOwnCopy() {
        let by = OpenSleepInfo.StartedBy(memberId: "m-x", name: nil)
        XCTAssertEqual(ask(info(by: by)).title, "Milo's 2:10 PM nap is still going.")
    }
    func testTheTimeFollowsThe24HourSetting() {
        Fmt.use24hOverride = true
        XCTAssertEqual(ask().title, "Milo's 14:10 nap is still going.")
    }

    // MARK: Woke earlier: the default and the bounds

    func testTheDefaultIsTheExpectedWake() {
        XCTAssertEqual(ask(info(expected: at(14, 40))).defaultWake, at(14, 40))
    }
    func testAnExpectedWakeInTheFutureIsCappedAtNow() {
        XCTAssertEqual(ask(info(expected: at(15, 30))).defaultWake, at(14, 50))
    }
    func testWithoutAnExpectedWakeTheDefaultIsInsideTheBounds() {
        let a = ask()
        XCTAssertTrue(a.isAllowedWake(a.defaultWake))
        XCTAssertGreaterThanOrEqual(a.defaultWake, at(14, 10))
    }
    func testAForgottenSleepLeadsWithWokeEarlierAndDefaultsToTheExpectedWake() {
        // the plan's latest wake was 3:00 PM; it is 5:30 PM now: more than 2 h later
        let a = ask(info(start: at(14, 10), expected: at(14, 55)), newStart: at(17, 30), now: at(17, 30), latestWake: at(15, 0))
        XCTAssertTrue(a.isForgotten)
        XCTAssertEqual(a.defaultWake, at(14, 55))
        XCTAssertFalse(ask(info(expected: at(14, 55)), newStart: at(16, 50), now: at(16, 50), latestWake: at(15, 0)).isForgotten, "under 2 h past the latest wake")
        XCTAssertFalse(ask().isForgotten, "no plan: not forgotten")
    }
    func testBeforeTheSleepsStartIsRejected() {
        let a = ask()
        XCTAssertFalse(a.isAllowedWake(at(14, 9)))
        XCTAssertTrue(a.isAllowedWake(at(14, 10)))
        XCTAssertEqual(a.clamped(at(13, 0)), at(14, 10))
    }
    func testAnEndEqualToTheNewStartIsAllowed() {
        let a = ask(newStart: at(14, 45), now: at(14, 50))
        XCTAssertTrue(a.isAllowedWake(at(14, 45)), "back to back")
        XCTAssertFalse(a.isAllowedWake(at(14, 46)), "it would overlap the new sleep")
    }
    func testAfterNowIsCapped() {
        let a = ask(newStart: at(14, 50), now: at(14, 50))
        XCTAssertFalse(a.isAllowedWake(at(14, 51)))
        XCTAssertEqual(a.clamped(at(16, 0)), at(14, 50))
        XCTAssertEqual(a.latestAllowedWake, at(14, 50))
    }

    // MARK: The buttons

    private func openNap(_ store: AppStore) -> EventDTO { store.logSleep(start: at(14, 10), end: nil, location: "crib") }

    func testStartingWhileOpenAsksAndSavesNothing() throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        let r = store.startSleep(.asleep(now: clockNow, location: "crib"))
        guard case .ask(let a) = r else { return XCTFail("expected an ask, got \(r)") }
        XCTAssertEqual(a.open.id, nap.id)
        XCTAssertEqual(a.newStart, clockNow)
        XCTAssertEqual(store.openSleepAsk, a)
        XCTAssertEqual(sleeps(store).count, 1, "no second sleep")
        XCTAssertNil(sleeps(store).first?.end)
    }

    func testStartingWithNothingOpenStarts() throws {
        let (store, _) = try makeStore()
        guard case .started(let e) = store.startSleep(.asleep(now: clockNow, location: "crib")) else { return XCTFail("expected started") }
        XCTAssertEqual(e.type, EventKind.sleep); XCTAssertNil(e.end)
        XCTAssertNil(store.openSleepAsk)
    }

    func testStillAsleepCancelsTheNewOne() throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        store.answerStillAsleep()
        XCTAssertNil(store.openSleepAsk)
        XCTAssertEqual(sleeps(store).map(\.id), [nap.id])
        XCTAssertNil(store.event(id: nap.id)?.end, "still open")
    }

    func testCancelChangesNothing() throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        store.cancelOpenSleepAsk()
        XCTAssertNil(store.openSleepAsk)
        XCTAssertEqual(sleeps(store).map(\.id), [nap.id])
        XCTAssertNil(store.event(id: nap.id)?.end)
    }

    func testWokeEarlierEndsTheOpenOneThenStartsTheNew() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "contact"))
        let ok = await store.answerWokeEarlier(at: at(14, 40))
        XCTAssertTrue(ok)
        XCTAssertNil(store.openSleepAsk)
        XCTAssertEqual(store.event(id: nap.id)?.end, at(14, 40))
        let open = sleeps(store).filter { $0.end == nil }
        XCTAssertEqual(open.count, 1, "one open sleep: the new one")
        XCTAssertEqual(open.first?.start, clockNow)
        XCTAssertEqual(open.first?.text("location"), "contact")
        XCTAssertNotEqual(open.first?.id, nap.id)
    }

    func testWokeEarlierAtTheNewStartIsBackToBack() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        let ok = await store.answerWokeEarlier(at: clockNow)
        XCTAssertTrue(ok)
        XCTAssertEqual(store.event(id: nap.id)?.end, clockNow)
    }

    func testWokeEarlierBeforeTheStartIsRefusedAndNothingChanges() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        let ok = await store.answerWokeEarlier(at: at(14, 0))
        XCTAssertFalse(ok)
        XCTAssertNotNil(store.openSleepAsk, "the sheet stays")
        XCTAssertNil(store.event(id: nap.id)?.end)
        XCTAssertEqual(sleeps(store).count, 1)
    }

    func testWokeEarlierAfterNowIsCapped() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        let ok = await store.answerWokeEarlier(at: at(16, 0))
        XCTAssertTrue(ok)
        XCTAssertEqual(store.event(id: nap.id)?.end, clockNow)
    }

    // MARK: The server's 409 (two phones racing)

    func testA409OpenSleepOpensTheSheetWithTheServersSleep() async throws {
        let (store, mock) = try makeStore()
        let other = info(start: at(14, 30), by: .init(memberId: "m-sam", name: "Sam"), id: "7a7a7a7a-0000-4000-8000-000000000002")
        mock.openSleepConflict = other
        // this phone does not know of it: it starts a sleep, the push is answered 409
        guard case .started(let mine) = store.startSleep(.asleep(now: clockNow, location: "crib")) else { return XCTFail("expected started") }
        await store.flush()
        let a = try XCTUnwrap(store.openSleepAsk, "the sheet opens with the server's open sleep")
        XCTAssertEqual(a.open, other)
        XCTAssertEqual(a.newStart, mine.start)
        XCTAssertTrue(a.title.hasPrefix("Sam started a nap at 2:30 PM. "), a.title)
        XCTAssertNil(store.event(id: mine.id), "the rejected sleep is not kept")
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testStillAsleepAfterA409LeavesNoNewSleep() async throws {
        let (store, mock) = try makeStore()
        mock.openSleepConflict = info(by: .init(memberId: "m-sam", name: "Sam"))
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        await store.flush()
        store.answerStillAsleep()
        XCTAssertNil(store.openSleepAsk)
        XCTAssertTrue(sleeps(store).filter { $0.end == nil }.isEmpty)
    }

    // MARK: The header

    private func stubbedClient() -> HTTPAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStub.self]
        HTTPStub.requests = []; HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (200, Fixtures.syncPage(events: [], cursor: "1", hasMore: false)) }
        return HTTPAPIClient(base: URL(string: "https://lull.test/api")!, session: URLSession(configuration: config), tokenProvider: { "tok" })
    }

    func testAppRequestsSendTheCapability() async throws {
        let api = stubbedClient()
        _ = try await api.sync(since: nil, limit: 10)
        XCTAssertEqual(HTTPStub.requests.first?.request.value(forHTTPHeaderField: "X-Lull-Caps"), "open-sleep-ask")
    }

    func testWidgetWritesDoNotSendTheCapability() async throws {
        let api = stubbedClient()
        _ = try await WidgetActionScope.$current.withValue(WidgetActionScope.commit) { try await api.sync(since: nil, limit: 10) }
        XCTAssertNil(HTTPStub.requests.first?.request.value(forHTTPHeaderField: "X-Lull-Caps"))
    }

    func testTheStreamedChatSendsTheCapability() async throws {
        let api = stubbedClient()
        HTTPStub.headers = ["Content-Type": "text/event-stream; charset=utf-8"]
        HTTPStub.respond = { _, _ in (200, "event: done\ndata: {\"turn\":{\"messages\":[]}}\n\n") }
        for try await _ in api.streamChat("hi") {}
        XCTAssertEqual(HTTPStub.requests.first?.request.value(forHTTPHeaderField: "X-Lull-Caps"), "open-sleep-ask")
    }

    func testA409OpenSleepBodyBecomesTheTypedError() async throws {
        let api = stubbedClient()
        HTTPStub.respond = { _, _ in
            (409, #"{"error":{"code":"open_sleep","message":"Already asleep."},"openSleep":{"id":"abc","start":"2026-12-21T14:10:00Z","isNight":false,"expectedWakeAt":null,"startedBy":{"memberId":"m-sam","name":"Sam"}}}"#)
        }
        do { _ = try await api.pushEvents([EventDTO(type: EventKind.sleep, start: at(14, 50))]); XCTFail("expected a throw") }
        catch let e as APIError {
            guard case .openSleep(let o) = e else { return XCTFail("got \(e)") }
            XCTAssertEqual(o.id, "abc"); XCTAssertEqual(o.start, at(14, 10)); XCTAssertFalse(o.isNight); XCTAssertNil(o.expectedWakeAt)
            XCTAssertEqual(o.startedBy, .init(memberId: "m-sam", name: "Sam"))
        }
    }

    // MARK: History

    func testTheAutoNoteShowsOnlyForEndedByAuto() throws {
        let json = { (extra: String) in #"{"id":"a1","type":"sleep","startAt":"2026-12-21T13:00:00Z","endAt":"2026-12-21T14:00:00Z"\#(extra),"payload":{"location":"crib"},"updatedAt":"2026-12-21T14:00:00Z"}"# }
        let auto = try LullJSON.decoder.decode(EventDTO.self, from: Data(json(#","endedBy":"auto""#).utf8))
        let plain = try LullJSON.decoder.decode(EventDTO.self, from: Data(json("").utf8))
        let other = try LullJSON.decoder.decode(EventDTO.self, from: Data(json(#","endedBy":"parent""#).utf8))
        XCTAssertTrue(auto.endedAutomatically); XCTAssertFalse(plain.endedAutomatically, "decoding tolerates the key's absence")
        XCTAssertEqual(HistoryRowText.autoEndedNote(auto), "Ended automatically · tap to fix")
        XCTAssertNil(HistoryRowText.autoEndedNote(plain))
        XCTAssertNil(HistoryRowText.autoEndedNote(other), "only the value auto")
        var bottle = auto; bottle.type = EventKind.bottle
        XCTAssertNil(HistoryRowText.autoEndedNote(bottle), "only sleeps")
    }

    func testTheMarkIsNeverSentBack() throws {
        let json = #"{"id":"a1","type":"sleep","startAt":"2026-12-21T13:00:00Z","endAt":"2026-12-21T14:00:00Z","endedBy":"auto","payload":{},"updatedAt":"2026-12-21T14:00:00Z"}"#
        let e = try LullJSON.decoder.decode(EventDTO.self, from: Data(json.utf8))
        let sent = String(data: try LullJSON.encoder.encode(e), encoding: .utf8)!
        XCTAssertFalse(sent.contains("endedBy"), "the server owns the key; editing the end removes it there")
    }

    func testWokeEarlierSendsTheEndAndTheNewStartInOneBatch() async throws {
        let (store, mock) = try makeStore()
        let nap = openNap(store)
        await store.flush()
        let before = mock.pushBatches.count
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        _ = await store.answerWokeEarlier(at: at(14, 40))
        await store.flush()
        XCTAssertEqual(mock.pushBatches.count - before, 1, "one POST /events")
        XCTAssertEqual(mock.pushBatches.last?.count, 2)
        XCTAssertEqual(mock.pushBatches.last?.first, nap.id, "the end first, then the new sleep")
        XCTAssertTrue(mock.patchRequests.isEmpty)
    }

    // MARK: Re-opening, and the phone's real end after an auto-close

    func testReopeningWhileAnotherSleepIsOpenOpensTheSheet() async throws {
        let (store, mock) = try makeStore()
        let nap = store.logSleep(start: at(13, 0), end: at(13, 40), location: "crib")
        await store.flush()
        let other = info(start: at(14, 30), by: .init(memberId: "m-sam", name: "Sam"), id: "7a7a7a7a-0000-4000-8000-000000000002")
        mock.openSleepConflict = other
        store.reopenSleep(eventId: nap.id, forBaby: store.currentBabyID ?? "")
        await store.flush()
        let a = try XCTUnwrap(store.openSleepAsk, "the same sheet opens")
        XCTAssertEqual(a.open, other)
        XCTAssertEqual(a.newStart, nap.start)
        XCTAssertNil(store.lastError, "no error line")
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testThePhonesRealEndAfterAnAutoCloseIsAcceptedAndClearsTheMark() async throws {
        let (store, mock) = try makeStore()
        let nap = store.logSleep(start: at(13, 0), end: at(13, 40), location: "crib")
        await store.flush()
        mock.applyOpenSleepSwitches(["LULL_AUTO_ENDED": "1"])
        await store.refresh()
        XCTAssertEqual(store.event(id: nap.id)?.endedAutomatically, true)
        var e = try XCTUnwrap(store.event(id: nap.id)); e.end = at(13, 25)
        store.update(e)
        await store.flush()
        XCTAssertEqual(store.event(id: nap.id)?.end, at(13, 25))
        XCTAssertEqual(store.event(id: nap.id)?.endedAutomatically, false, "the mark goes with the edit")
        XCTAssertNil(store.lastError, "no stale-conflict message")
    }
}
