import XCTest
import SwiftData
import SwiftUI
@testable import Lull

/// LUL-112: starting a sleep while one is open asks instead (app half). The copy, the Woke earlier bounds, each button, a 409 from the
/// server (two phones racing), the `X-Lull-Caps` header (app yes, Lock Screen / widget writes no), and History's "Ended automatically" note.
@MainActor final class Lul112OpenSleepTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.locale = Locale(identifier: "en_US_POSIX"); return c }()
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

    func testNapCopy() { XCTAssertEqual(ask().title, "Milo's 2:10 PM nap is still going. Is Milo still asleep?") }
    func testNightCopy() {
        XCTAssertEqual(ask(info(start: at(19, 5), night: true), newStart: at(23, 0), now: at(23, 0)).title, "Milo's night sleep from 7:05 PM is still going. Is Milo still asleep?")
    }
    func testAnotherCaregiverCopy() {
        let by = OpenSleepInfo.StartedBy(memberId: "m-sam", name: "Sam")
        XCTAssertEqual(ask(info(by: by)).title, "Sam started a nap at 2:10 PM. Is Milo still asleep?")
    }
    func testANamelessBabyUsesThePronoun() {
        let they = BabyRef(name: nil, pronoun: .they), she = BabyRef(name: nil, pronoun: .she)
        XCTAssertEqual(ask(baby: they).title, "Their 2:10 PM nap is still going. Are they still asleep?")
        XCTAssertEqual(ask(baby: she).title, "Her 2:10 PM nap is still going. Is she still asleep?")
        let by = OpenSleepInfo.StartedBy(memberId: "m-sam", name: "Sam")
        XCTAssertEqual(ask(info(by: by), baby: they).title, "Sam started a nap at 2:10 PM. Are they still asleep?")
    }
    func testANamelessCaregiverFallsBackToTheOwnCopy() {
        let by = OpenSleepInfo.StartedBy(memberId: "m-x", name: nil)
        XCTAssertEqual(ask(info(by: by)).title, "Milo's 2:10 PM nap is still going. Is Milo still asleep?")
    }
    func testTheTimeFollowsThe24HourSetting() {
        Fmt.use24hOverride = true
        XCTAssertEqual(ask().title, "Milo's 14:10 nap is still going. Is Milo still asleep?")
    }

    // MARK: Woke earlier: the default and the bounds

    func testTheDefaultIsTheExpectedWake() {
        XCTAssertEqual(ask(info(expected: at(14, 40))).defaultWake, at(14, 40))
    }
    func testAnExpectedWakeInTheFutureIsCappedAtNow() {
        XCTAssertEqual(ask(info(expected: at(15, 30))).defaultWake, at(14, 50))
    }
    func testWithoutAnExpectedWakeTheDefaultIsNow() {
        let a = ask()
        XCTAssertEqual(a.defaultWake, at(14, 50), "now: the readout, the hint and the Now chip all say the same")
        XCTAssertTrue(a.isAllowedWake(a.defaultWake))
        XCTAssertGreaterThanOrEqual(a.defaultWake, at(14, 11))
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
        XCTAssertFalse(a.isAllowedWake(at(14, 10)), "strictly after the start: 1 minute at least")
        XCTAssertTrue(a.isAllowedWake(at(14, 11)))
        XCTAssertEqual(a.clamped(at(13, 0)), at(14, 11))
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
        XCTAssertEqual(ok, .saved)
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
        XCTAssertEqual(ok, .saved)
        XCTAssertEqual(store.event(id: nap.id)?.end, clockNow)
    }

    func testWokeEarlierBeforeTheStartIsRefusedAndNothingChanges() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        let ok = await store.answerWokeEarlier(at: at(14, 0))
        XCTAssertEqual(ok, .beforeStart)
        XCTAssertNotNil(store.openSleepAsk, "the sheet stays")
        XCTAssertNil(store.event(id: nap.id)?.end)
        XCTAssertEqual(sleeps(store).count, 1)
    }

    func testWokeEarlierAfterNowIsCapped() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        let ok = await store.answerWokeEarlier(at: at(16, 0))
        XCTAssertEqual(ok, .saved)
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
            guard case .openSleep(let found) = e, let o = found else { return XCTFail("got \(e)") }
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
        XCTAssertEqual(HistoryRowText.autoEndedNote(auto), "Ended automatically when a new sleep started. Tap to fix the time.")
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

    // MARK: r2: the review's and P&D's findings

    func testThePickerRangeIsStrictlyBetweenStartPlusAMinuteAndNow() {
        let a = ask(newStart: at(14, 50), now: at(14, 50))
        XCTAssertEqual(a.earliestWake, at(14, 11))
        XCTAssertEqual(a.clamped(at(14, 50).addingTimeInterval(5 * 60)), at(14, 50), "+5 cannot pass now")
        XCTAssertEqual(a.clamped(at(14, 10).addingTimeInterval(-5 * 60)), at(14, 11), "-5 cannot reach the start")
    }

    func testABackDatedNewSleepBeforeTheOpenOneDoesNotAsk() throws {
        let (store, _) = try makeStore()
        _ = openNap(store)
        let r = store.startSleep(.asleep(now: at(13, 0), location: "crib"))
        XCTAssertEqual(r, .refused, "it would overlap: the old overlap message stays")
        XCTAssertNil(store.openSleepAsk)
        XCTAssertEqual(sleeps(store).count, 1)
    }

    func testWokeEarlierIsRefusedWhenTheNewSleepStartsBeforeTheOpenOne() async throws {
        let (store, _) = try makeStore()
        let nap = openNap(store)
        store.openSleepAsk = ask(info(start: nap.start), newStart: at(14, 0), now: at(14, 50))
        let r = await store.answerWokeEarlier(at: at(14, 30))
        XCTAssertEqual(r, .beforeStart)
        XCTAssertNil(store.event(id: nap.id)?.end)
        XCTAssertEqual(sleeps(store).count, 1)
    }

    func testAPatch409IsDroppedOnceAndTheServersCopyComesBack() async throws {
        let (store, mock) = try makeStore()
        let nap = store.logSleep(start: at(13, 0), end: at(13, 40), location: "crib")
        await store.flush()
        mock.openSleepConflict = info(start: at(14, 30), id: "7a7a7a7a-0000-4000-8000-000000000002")
        var e = try XCTUnwrap(store.event(id: nap.id)); e.end = nil
        store.update(e)
        await store.flush(); await store.flush()
        XCTAssertEqual(mock.patchRequests.filter { $0.id == nap.id }.count, 1, "not retried for ever")
        XCTAssertEqual(store.pendingCount, 0)
        await store.refresh()
        XCTAssertEqual(store.event(id: nap.id)?.end, at(13, 40), "the server's copy is back")
    }

    func testAnOpenSleepNotInTheCacheAndNoNetworkIsUnreachableNotBeforeStart() async throws {
        let (store, mock) = try makeStore()
        store.openSleepAsk = ask(info(start: at(14, 10), id: "7a7a7a7a-0000-4000-8000-000000000009"))
        mock.offline = true
        let r = await store.answerWokeEarlier(at: at(14, 30))
        XCTAssertEqual(r, .unreachable)
        XCTAssertEqual(sleeps(store).count, 0, "the open sleep is never invented")
        XCTAssertNotNil(store.openSleepAsk, "the sheet stays")
    }

    func testWokeEarlierAfterA409EndsTheServersSleepAndStartsTheNewOne() async throws {
        let (store, mock) = try makeStore()
        let theirs = EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 30), payload: ["location": "crib"], source: "tap")
        mock.seedServerEvent(theirs)
        mock.openSleepConflict = info(start: at(14, 30), by: .init(memberId: "m-sam", name: "Sam"), id: theirs.id)
        _ = store.startSleep(.asleep(now: at(14, 45), location: "crib"))
        await store.flush()
        XCTAssertEqual(store.openSleepAsk?.open.id, theirs.id)
        let r = await store.answerWokeEarlier(at: at(14, 40))
        XCTAssertEqual(r, .saved)
        await store.flush()
        XCTAssertEqual(store.event(id: theirs.id)?.end, at(14, 40))
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 1)
        XCTAssertNil(store.lastError)
    }

    func testAnEndAlreadySavedByAnotherPhoneStillStartsTheNewSleep() async throws {
        let (store, mock) = try makeStore()
        var theirs = EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 30), end: at(14, 35), payload: ["location": "crib"], source: "tap")
        theirs.updatedAt = at(14, 36)
        mock.seedServerEvent(theirs)
        store.openSleepAsk = ask(info(start: at(14, 30), id: theirs.id), newStart: at(14, 45), now: at(14, 45))
        let r = await store.answerWokeEarlier(at: at(14, 40))
        XCTAssertEqual(r, .saved)
        await store.flush()
        XCTAssertNil(store.lastError, "no stale-conflict message")
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 1, "the new sleep is open")
        XCTAssertEqual(store.event(id: theirs.id)?.end, at(14, 35), "their real wake time is not overwritten")
    }

    func testAnEndAlreadyInTheCacheIsLeftAloneToo() async throws {
        let (store, mock) = try makeStore()
        var theirs = EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 30), end: at(14, 35), payload: ["location": "crib"], source: "tap")
        theirs.updatedAt = at(14, 36)
        mock.seedServerEvent(theirs)
        await store.refresh()   // the cache holds their end before the call
        let a = ask(info(start: at(14, 30), id: theirs.id), newStart: at(14, 45), now: at(14, 45))
        let r = await store.answerWokeEarlier(a, at: at(14, 40))
        XCTAssertEqual(r, .saved)
        await store.flush()
        XCTAssertEqual(store.event(id: theirs.id)?.end, at(14, 35))
        XCTAssertFalse(mock.pushedEvents.contains { $0.id == theirs.id && $0.end == at(14, 40) }, "their event was not written with our end")
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 1)
    }

    func testTwoTapsOnSaveLeaveOneNewOpenSleepAndOnePut() async throws {
        let (store, mock) = try makeStore()
        let nap = openNap(store); await store.flush()
        guard case .ask(let a) = store.startSleep(.asleep(now: clockNow, location: "crib")) else { return XCTFail("expected an ask") }
        let r1 = await store.answerWokeEarlier(a, at: at(14, 30))
        let r2 = await store.answerWokeEarlier(a, at: at(14, 30))   // the second tap, with the sheet's own ask
        XCTAssertEqual(r1, .saved); XCTAssertEqual(r2, .saved)
        await store.flush()
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 1, "one new open sleep")
        XCTAssertEqual(mock.pushedEvents.filter { $0.type == EventKind.sleep && $0.end == nil && $0.id != nap.id }.count, 1, "one put of the new sleep")
    }

    func testASecondAsksRetryIsNotClearedByTheFirstOnesEnd() async throws {
        let (store, a) = try askedStore()
        var otherStarted = false
        await store.presentOpenSleepAsk(a, present: { show in
            if !show, !otherStarted { otherStarted = true; store.openSleepRepresentingCount += 1 }   // another ask's retry starts while this one runs
        }, wait: { _ in })
        XCTAssertEqual(store.openSleepRepresentingCount, 1, "only the other retry is still counted")
        XCTAssertTrue(store.openSleepRepresenting)
    }

    func testTheAnnouncementWaitsForTheSheetToClose() async throws {
        let (store, mock) = try makeStore()
        let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
        let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
        store.familyAccount = { AccountDTO(member: me, members: [me, sam]) }
        var said: [String] = []
        store.announce = { said.append($0) }
        store.openSleepAnnounceDelay = .milliseconds(80)
        mock.seedServerEvent(EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 10), payload: ["location": "crib"], source: "tap", memberId: "m-sam"))
        await store.refresh()
        XCTAssertEqual(store.startSleep(.asleep(now: twoMinutes(90), location: "crib")), .dropped)
        XCTAssertTrue(said.isEmpty, "not at once: VoiceOver would drop it while the sheet closes")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(said, ["Sam started this sleep at 2:10 PM."])
    }

    func testAPlainMy409CopyWhenIStartedTheOpenSleepMyself() async throws {
        let (store, mock) = try makeStore()
        let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
        store.familyAccount = { AccountDTO(member: me, members: [me]) }
        mock.openSleepConflict = info(start: at(14, 30), by: .init(memberId: "m-me", name: "Clement"), id: "7a7a7a7a-0000-4000-8000-000000000002")
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        await store.flush()
        let t = try XCTUnwrap(store.openSleepAsk).title
        XCTAssertFalse(t.contains("started"), t)
        XCTAssertTrue(t.hasSuffix("is still going. Are they still asleep?") || t.contains("still going."), t)
    }

    func testA409WithoutItsBodyStillAsksUsingTheRefreshedCache() async throws {
        let (store, mock) = try makeStore()
        let theirs = EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 30), payload: ["location": "crib"], source: "tap")
        mock.seedServerEvent(theirs)
        mock.openSleepConflict = info(start: at(14, 30), id: theirs.id)
        mock.openSleepConflictBodyless = true
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        await store.flush()
        for _ in 0..<150 where store.openSleepAsk == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.openSleepAsk?.open.id, theirs.id, "asked, with the open sleep the refresh found")
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.pendingCount, 0, "dropped, not retried")
    }

    func testA409WithOnlyItsCodeDecodesToTheTypedErrorNotAServerError() async throws {
        let api = stubbedClient()
        HTTPStub.respond = { _, _ in (409, #"{"error":{"code":"open_sleep","message":"Already asleep."}}"#) }
        do { _ = try await api.pushEvents([EventDTO(type: EventKind.sleep, start: at(14, 50))]); XCTFail("expected a throw") }
        catch let e as APIError { XCTAssertEqual(e, .openSleep(nil)) }
    }

    func testA409InsideABatchKeepsTheFeedsAndDropsOnlyTheSleep() async throws {
        let (store, mock) = try makeStore()
        mock.openSleepConflict = info(start: at(14, 30), by: .init(memberId: "m-sam", name: "Sam"), id: "7a7a7a7a-0000-4000-8000-000000000002")
        let feed = store.log(EventKind.bottle, start: clockNow, payload: ["takenMl": 120])
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        let diaper = store.log(EventKind.diaper, start: clockNow, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertNotNil(store.event(id: feed.id)); XCTAssertNotNil(store.event(id: diaper.id))
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 0, "only the sleep is dropped")
        XCTAssertNotNil(store.openSleepAsk)
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testA409ForABabyNotOnScreenKeepsAMessageAndAnOnScreenOneKeepsAnUnrelatedError() async throws {
        let (store, mock) = try makeStore()
        store.lastError = "Something unrelated"
        mock.openSleepConflict = info(start: at(14, 30), id: "7a7a7a7a-0000-4000-8000-000000000002")
        _ = store.startSleep(.asleep(now: clockNow, location: "crib"))
        await store.flush()
        XCTAssertEqual(store.lastError, "Something unrelated", "an unrelated error is not wiped")
        XCTAssertEqual(OpenSleepAsk.offScreenMessage(baby: milo), "Milo's sleep wasn't saved: another sleep is open. Check History.")
        XCTAssertEqual(OpenSleepAsk.offScreenMessage(baby: BabyRef(name: nil, pronoun: .they)), "Their sleep wasn't saved: another sleep is open. Check History.")
    }

    func testTheAutoNoteNeedsAnEnd() throws {
        var e = EventDTO(type: EventKind.sleep, start: at(13, 0)); e.endedBy = "auto"
        XCTAssertNil(HistoryRowText.autoEndedNote(e), "a re-opened sleep is not ended")
        e.end = at(14, 0)
        XCTAssertEqual(HistoryRowText.autoEndedNote(e), "Ended automatically when a new sleep started. Tap to fix the time.")
    }

    private func luminance(_ c: Color) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ v: CGFloat) -> Double { let d = Double(v); return d <= 0.03928 ? d / 12.92 : pow((d + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    private func contrast(_ a: Color, _ b: Color) -> Double { let x = luminance(a), y = luminance(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }

    func testTheCancelButtonHasAtLeast45To1ContrastInEveryTheme() {
        for (name, p) in [("awake", TintPalette.awake), ("asleep", .asleep), ("night", .night)] {
            let fg = OpenSleepSheet.cancelColor(p)
            XCTAssertGreaterThanOrEqual(contrast(fg, p.bg), 4.5, "\(name) on bg")
            XCTAssertGreaterThanOrEqual(contrast(fg, p.card), 4.5, "\(name) on card")
        }
    }

    func testCancellingTheSheetAfterAReopen409LeavesNoOpAndTheServersCopyBack() async throws {
        let (store, mock) = try makeStore()
        let nap = store.logSleep(start: at(13, 0), end: at(13, 40), location: "crib")
        await store.flush()
        mock.openSleepConflict = info(start: at(14, 30), id: "7a7a7a7a-0000-4000-8000-000000000002")
        var e = try XCTUnwrap(store.event(id: nap.id)); e.end = nil
        store.update(e)
        await store.flush()
        XCTAssertNotNil(store.openSleepAsk)
        store.cancelOpenSleepAsk()
        XCTAssertEqual(store.pendingCount, 0, "the refused PATCH is not in the queue")
        await store.flush(); await store.refresh()
        XCTAssertEqual(mock.patchRequests.filter { $0.id == nap.id }.count, 1)
        XCTAssertEqual(store.event(id: nap.id)?.end, at(13, 40))
    }

    func testTheSheetThatAskedClosesBeforeTheAskIsSet() throws {
        let (store, _) = try makeStore()
        _ = openNap(store)
        var askWasStillNil: Bool?
        let r = store.startSleep(.asleep(now: clockNow, location: "crib"), willAsk: { askWasStillNil = store.openSleepAsk == nil })
        guard case .ask = r else { return XCTFail("expected an ask") }
        XCTAssertEqual(askWasStillNil, true, "close() runs first, so a sheet presented by History's + is gone before the root shows the ask")
        var calledWhenNothingIsOpen = false
        let (other, _) = try makeStore()
        _ = other.startSleep(.asleep(now: clockNow, location: "crib"), willAsk: { calledWhenNothingIsOpen = true })
        XCTAssertFalse(calledWhenNothingIsOpen)
    }

    // MARK: round 3

    func testWokeEarlierIsOfferedOnlyWhenARangeExists() {
        XCTAssertTrue(ask().canWakeEarlier)
        // the other caregiver tapped together with us: the open sleep is 30 s old, so nothing can be picked
        let race = ask(info(start: at(14, 49)), newStart: at(14, 49).addingTimeInterval(30), now: at(14, 49).addingTimeInterval(30))
        XCTAssertTrue(race.rangeIsEmpty)
        XCTAssertFalse(race.canWakeEarlier, "it could only say \"That is before the sleep began.\"")
        var re = ask(); re.reopening = true
        XCTAssertFalse(re.canWakeEarlier)
    }

    func testThePresentationIsRetriedOnlyWhenTheSheetNeverAppeared() {
        typealias P = OpenSleepPresentation
        XCTAssertTrue(P.needsRetry(askID: "a", requestedID: "a", shownID: nil), "asked, never shown: present again")
        XCTAssertFalse(P.needsRetry(askID: "a", requestedID: "a", shownID: "a"), "shown")
        XCTAssertFalse(P.needsRetry(askID: nil, requestedID: "a", shownID: nil), "the ask was answered meanwhile")
        XCTAssertFalse(P.needsRetry(askID: "b", requestedID: "a", shownID: nil), "another ask replaced it")
    }

    // MARK: The double-tap rule (P&D): a new start less than 2 minutes after the open sleep's start is not a question

    private func twoMinutes(_ delta: TimeInterval) -> Date { at(14, 10).addingTimeInterval(delta) }

    func testTheDoubleTapWindowIsOneNamedConstant() { XCTAssertEqual(OpenSleepAsk.doubleTapWindow, 120) }

    func testALocalSecondStartAt159IsDroppedAndNothingIsQueued() async throws {
        let (store, mock) = try makeStore()
        _ = openNap(store); await store.flush()
        let puts = mock.pushBatches.count
        XCTAssertEqual(store.startSleep(.asleep(now: twoMinutes(119), location: "crib")), .dropped)
        XCTAssertNil(store.openSleepAsk)
        XCTAssertEqual(sleeps(store).count, 1)
        XCTAssertEqual(store.pendingCount, 0)
        await store.flush()
        XCTAssertEqual(mock.pushBatches.count, puts, "nothing was sent")
    }

    func testALocalSecondStartAtExactlyTwoMinutesAsks() throws {
        let (store, _) = try makeStore()
        _ = openNap(store)
        guard case .ask = store.startSleep(.asleep(now: twoMinutes(120), location: "crib")) else { return XCTFail("expected an ask at 2:00") }
    }

    func testTheDistanceIsFromTheOpenStartNotFromNow() throws {
        let (store, _) = try makeStore()
        _ = openNap(store)   // opened at 14:10; it is 14:50 now
        XCTAssertEqual(store.startSleep(.asleep(now: twoMinutes(30), location: "crib")), .dropped, "a back-dated start 30 s after the open one")
        guard case .ask = store.startSleep(.asleep(now: clockNow, location: "crib")) else { return XCTFail("40 minutes after the open start: ask") }
    }

    func testANewStartThreeHoursAfterAJustCreatedOpenSleepAsks() throws {
        let (store, _) = try makeStore()
        let nap = store.logSleep(start: clockNow, end: nil, location: "crib")
        clockNow = nap.start.addingTimeInterval(3 * 3600)
        guard case .ask = store.startSleep(.asleep(now: clockNow, location: "crib")) else { return XCTFail("expected an ask") }
    }

    private enum Who { case sam, unnamed, me }
    private func race409(_ who: Who, at delta: TimeInterval) async throws -> (AppStore, MockAPIClient) {
        let (store, mock) = try makeStore()
        let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
        let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
        store.familyAccount = { AccountDTO(member: me, members: [me, sam]) }
        let by: OpenSleepInfo.StartedBy = switch who {
        case .sam: .init(memberId: "m-sam", name: "Sam")
        case .unnamed: .init(memberId: "m-x", name: nil)
        case .me: .init(memberId: "m-me", name: "Clement")
        }
        mock.openSleepConflict = info(start: at(14, 10), by: by, id: "7a7a7a7a-0000-4000-8000-000000000002")
        _ = store.startSleep(.asleep(now: twoMinutes(delta), location: "crib"))
        await store.flush()
        return (store, mock)
    }

    func testA409At159FromANamedCaregiverNoticesWithTheirName() async throws {
        let (store, _) = try await race409(.sam, at: 119)
        XCTAssertNil(store.openSleepAsk); XCTAssertEqual(store.openSleepNotice, "Sam started this sleep at 2:10 PM.")
        XCTAssertEqual(store.pendingCount, 0); XCTAssertTrue(sleeps(store).filter { $0.end == nil }.isEmpty)
    }
    func testA409At159FromAnUnnamedCaregiverNoticesWithoutAName() async throws {
        let (store, _) = try await race409(.unnamed, at: 119)
        XCTAssertNil(store.openSleepAsk); XCTAssertEqual(store.openSleepNotice, "This sleep was started at 2:10 PM.")
    }
    func testA409At159FromMyselfIsSilent() async throws {
        let (store, _) = try await race409(.me, at: 119)
        XCTAssertNil(store.openSleepAsk); XCTAssertNil(store.openSleepNotice)
    }
    func testA409AtExactlyTwoMinutesAsksAndHasNoNotice() async throws {
        for who in [Who.sam, .unnamed, .me] {
            let (store, _) = try await race409(who, at: 120)
            XCTAssertNotNil(store.openSleepAsk, "\(who)"); XCTAssertNil(store.openSleepNotice, "\(who)")
        }
    }
    func testTheNoticeFollowsThe24HourSetting() async throws {
        Fmt.use24hOverride = true
        let (store, _) = try await race409(.sam, at: 119)
        XCTAssertEqual(store.openSleepNotice, "Sam started this sleep at 14:10.")
    }

    func testALocalDoubleTapOnAnotherCaregiversSleepNoticesToo() async throws {
        let (store, mock) = try makeStore()
        let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
        let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
        store.familyAccount = { AccountDTO(member: me, members: [me, sam]) }
        mock.seedServerEvent(EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 10), payload: ["location": "crib"], source: "tap", memberId: "m-sam"))
        await store.refresh()
        XCTAssertEqual(store.startSleep(.asleep(now: twoMinutes(90), location: "crib")), .dropped)
        XCTAssertEqual(store.openSleepNotice, "Sam started this sleep at 2:10 PM.")
    }

    // MARK: round 4: the retry never closes a sheet that did appear; VoiceOver

    private func askedStore() throws -> (AppStore, OpenSleepAsk) {
        let (store, _) = try makeStore()
        _ = openNap(store)
        guard case .ask(let a) = store.startSleep(.asleep(now: clockNow, location: "crib")) else { throw XCTSkip("expected an ask") }
        return (store, a)
    }

    func testARetryThatClosesALateSheetKeepsTheAskAndThePendingDecisionAndWokeEarlierSaves() async throws {
        let (store, a) = try askedStore()
        store.pendingDecision = DecisionPick(decisionId: "d1", question: "q", answer: "a", choice: "putting_down", category: nil, sleepId: nil)
        let t1 = UUID(), t2 = UUID()
        await store.presentOpenSleepAsk(a, present: { show in
            if !show {
                // the sheet was only slow: it appears, and the retry's own dismissal takes it away again
                store.openSleepSheetAppeared(askID: a.id, token: t1)
                store.openSleepSheetDisappeared(askID: a.id, token: t1)
                store.rootSheetDismissed()
            } else { store.openSleepSheetAppeared(askID: a.id, token: t2) }
        }, wait: { _ in })
        XCTAssertEqual(store.openSleepAsk?.id, a.id, "the ask is kept")
        XCTAssertNotNil(store.pendingDecision, "the decision is kept")
        XCTAssertEqual(store.openSleepShownID, a.id)
        XCTAssertFalse(store.openSleepRepresenting, "the retry is over")
        let r = await store.answerWokeEarlier(at: at(14, 30))
        XCTAssertEqual(r, .saved, "Woke earlier still saves")
    }

    func testAnOlderSheetsDisappearAfterTheNewOnesAppearDoesNotClearIt() throws {
        let (store, a) = try askedStore()
        let old = UUID(), new = UUID()
        store.openSleepSheetAppeared(askID: a.id, token: old)
        store.openSleepSheetAppeared(askID: a.id, token: new)
        store.openSleepSheetDisappeared(askID: a.id, token: old)
        XCTAssertEqual(store.openSleepAsk?.id, a.id)
        XCTAssertEqual(store.openSleepShownID, a.id)
        XCTAssertEqual(store.openSleepShownToken, new)
        store.openSleepSheetDisappeared(askID: a.id, token: new)   // the current sheet goes away for real
        XCTAssertNil(store.openSleepAsk); XCTAssertNil(store.openSleepShownID)
    }

    func testARootDismissalOutsideTheRetryStillDropsThePendingDecision() throws {
        let (store, _) = try askedStore()
        store.pendingDecision = DecisionPick(decisionId: "d1", question: "q", answer: "a", choice: "putting_down", category: nil, sleepId: nil)
        store.rootSheetDismissed()
        XCTAssertNil(store.pendingDecision)
    }

    func testNoRetryWhenTheSheetAppearedDuringTheWait() async throws {
        let (store, a) = try askedStore()
        var closed = 0
        await store.presentOpenSleepAsk(a, present: { if !$0 { closed += 1 } }, wait: { _ in
            store.openSleepSheetAppeared(askID: a.id, token: UUID())
        })
        XCTAssertEqual(closed, 0, "it appeared: nothing to retry")
    }

    func testTheRetryDoesNotPresentAnAskThatWasAnsweredMeanwhile() async throws {
        let (store, a) = try askedStore()
        var opened = 0, waits = 0
        await store.presentOpenSleepAsk(a, present: { if $0 { opened += 1 } }, wait: { _ in
            waits += 1
            if waits == 2 { store.answerStillAsleep() }   // during the pause between closing and presenting again
        })
        XCTAssertEqual(opened, 0)
        XCTAssertFalse(store.openSleepRepresenting)
    }

    func testTheFirstWaitIsLongerThanASlowDeviceNeeds() { XCTAssertGreaterThanOrEqual(OpenSleepPresentation.firstWait, .milliseconds(1200)) }

    func testTheDoubleTapNoticeIsAnnounced() async throws {
        let (store, mock) = try makeStore()
        let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
        let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
        store.familyAccount = { AccountDTO(member: me, members: [me, sam]) }
        var said: [String] = []
        store.announce = { said.append($0) }
        mock.seedServerEvent(EventDTO(id: "7a7a7a7a-0000-4000-8000-000000000002", type: EventKind.sleep, start: at(14, 10), payload: ["location": "crib"], source: "tap", memberId: "m-sam"))
        await store.refresh()
        store.openSleepAnnounceDelay = .zero
        XCTAssertEqual(store.startSleep(.asleep(now: twoMinutes(90), location: "crib")), .dropped)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(said, ["Sam started this sleep at 2:10 PM."])
    }

    func testTheNoticeClearsItselfForSightedUsersButStaysWhileVoiceOverRuns() async throws {
        for voiceOver in [false, true] {
            let (store, _) = try makeStore()
            let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
            store.familyAccount = { AccountDTO(member: me, members: [me]) }
            store.voiceOverRunning = { voiceOver }
            store.openSleepNoticeLifetime = .milliseconds(40)
            store.noteDoubleTap(openStart: at(14, 10), by: "m-x", name: "Sam")
            XCTAssertNotNil(store.openSleepNotice)
            try await Task.sleep(for: .milliseconds(250))
            if voiceOver { XCTAssertNotNil(store.openSleepNotice, "kept until tapped while VoiceOver runs") }
            else { XCTAssertNil(store.openSleepNotice, "sighted users: it goes by itself") }
        }
    }

    /// Found with animations on: a stray onDisappear (the Log sheet's own dismissal re-creating the sheet) cleared the store's ask while the
    /// ask's sheet was on screen, and Woke earlier then said "That is before the sleep began." The sheet answers from its own ask.
    func testWokeEarlierWorksFromTheSheetsOwnAskWhenTheStoresWasClearedByAStrayDisappear() async throws {
        let (store, a) = try askedStore()
        let nap = try XCTUnwrap(sleeps(store).first)
        store.openSleepAsk = nil   // the stray clear
        let r = await store.answerWokeEarlier(a, at: at(14, 30))
        XCTAssertEqual(r, .saved)
        XCTAssertEqual(store.event(id: nap.id)?.end, at(14, 30))
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 1, "the new sleep is open")
    }
}
