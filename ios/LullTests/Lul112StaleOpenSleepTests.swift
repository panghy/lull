import XCTest
import SwiftData
import SwiftUI
@testable import Lull

/// LUL-112 round 6: the day in the "still going?" title, and a sleep left open more than 16 hours asks one question (when did they wake?).
/// Every calendar here pins its time zone AND locale: the Mac runs Asia/Singapore + en_SG.
@MainActor final class Lul112StaleOpenSleepTests: XCTestCase {
    func calendar(_ tz: String = "UTC", _ locale: String = "en_US_POSIX") -> Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; c.locale = Locale(identifier: locale); return c
    }
    lazy var cal = calendar()
    var containers: [ModelContainer] = []
    let milo = BabyRef(name: "Milo", pronoun: .he)
    let they = BabyRef(name: nil, pronoun: .they)

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    /// December 2026: the 21st is a Monday.
    func at(_ day: Int, _ h: Int, _ m: Int = 0, _ c: Calendar? = nil) -> Date {
        (c ?? cal).date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }
    func ask(start: Date, now: Date, night: Bool = false, newStart: Date? = nil, baby: BabyRef? = nil, by: String? = nil, c: Calendar? = nil) -> OpenSleepAsk {
        let info = OpenSleepInfo(id: "5e5e5e5e-0000-4000-8000-000000000002", start: start, isNight: night, expectedWakeAt: nil,
                                 startedBy: by.map { OpenSleepInfo.StartedBy(memberId: "m-x", name: $0) })
        return OpenSleepAsk(open: info, newStart: newStart ?? now, location: "crib", now: now, baby: baby ?? milo, latestWake: nil, calendar: c ?? cal)
    }

    // MARK: The day ladder (the same as LUL-110's)

    func testTheLadderTodayYesterdayWeekdayDate() {
        let now = at(21, 14, 50)
        XCTAssertEqual(Fmt.dayAndTime(at(21, 6, 10), now: now, calendar: cal), "6:10 AM")
        XCTAssertEqual(Fmt.dayAndTime(at(20, 18, 10), now: now, calendar: cal), "yesterday at 6:10 PM")
        XCTAssertEqual(Fmt.dayAndTime(at(19, 18, 10), now: now, calendar: cal), "Sat at 6:10 PM")
        XCTAssertEqual(Fmt.dayAndTime(at(15, 18, 10), now: now, calendar: cal), "Tue at 6:10 PM", "six days back is still a weekday")
        XCTAssertEqual(Fmt.dayAndTime(at(14, 18, 10), now: now, calendar: cal), "Dec 14 at 6:10 PM", "seven days back is the date")
    }
    func testTheDateFollowsTheLocalesOrder() {
        let gb = calendar("UTC", "en_GB")
        XCTAssertEqual(Fmt.dayAndTime(at(14, 18, 10, gb), now: at(21, 14, 50, gb), calendar: gb), "14 Dec at 6:10 PM")
    }
    func testTheDayIsTheStoresCalendarsNotUTC() {
        let sg = calendar("Asia/Singapore")
        let now = at(21, 10, 0, sg)                      // Mon 10:00 in Singapore (02:00 UTC)
        XCTAssertEqual(Fmt.dayAndTime(at(21, 0, 30, sg), now: now, calendar: sg), "12:30 AM", "Singapore's today (UTC says Sunday)")
        XCTAssertEqual(Fmt.dayAndTime(at(20, 22, 0, sg), now: now, calendar: sg), "yesterday at 10:00 PM")
    }

    // MARK: The title

    func testTodayKeepsTheOldCopy() {
        XCTAssertEqual(ask(start: at(21, 14, 10), now: at(21, 14, 50)).title, "Milo's 2:10 PM nap is still going. Is Milo still asleep?")
        XCTAssertEqual(ask(start: at(21, 14, 10), now: at(21, 14, 50), baby: they).title, "Their 2:10 PM nap is still going. Are they still asleep?")
    }
    func testYesterdayNap() {
        let a = ask(start: at(20, 18, 10), now: at(21, 8, 0), baby: they)
        XCTAssertFalse(a.isStale)
        XCTAssertEqual(a.title, "Their nap from yesterday at 6:10 PM is still going. Are they still asleep?")
        XCTAssertEqual(ask(start: at(20, 18, 10), now: at(21, 8, 0)).title, "Milo's nap from yesterday at 6:10 PM is still going. Is Milo still asleep?")
    }
    func testYesterdayNightSleep() {
        XCTAssertEqual(ask(start: at(20, 19, 5), now: at(21, 8, 0), night: true).title,
                       "Milo's night sleep from yesterday at 7:05 PM is still going. Is Milo still asleep?")
        XCTAssertEqual(ask(start: at(21, 0, 20), now: at(21, 12, 0), night: true).title,
                       "Milo's night sleep from 12:20 AM is still going. Is Milo still asleep?", "today: no day")
    }
    func testAnotherCaregiversSleepFromYesterday() {
        XCTAssertEqual(ask(start: at(20, 18, 10), now: at(21, 8, 0), by: "Sam").title, "Sam started a nap yesterday at 6:10 PM. Is Milo still asleep?")
        XCTAssertEqual(ask(start: at(20, 18, 10), now: at(21, 8, 0), baby: they, by: "Sam").title, "Sam started a nap yesterday at 6:10 PM. Are they still asleep?")
        XCTAssertEqual(ask(start: at(21, 14, 10), now: at(21, 14, 50), by: "Sam").title, "Sam started a nap at 2:10 PM. Is Milo still asleep?")
    }
    func testTheTitleFollowsThe24HourSetting() {
        Fmt.use24hOverride = true
        XCTAssertEqual(ask(start: at(20, 18, 10), now: at(21, 8, 0), baby: they).title, "Their nap from yesterday at 18:10 is still going. Are they still asleep?")
    }
    func testTheStaleTitleCarriesTheDay() {
        let now = at(21, 14, 50)
        XCTAssertEqual(ask(start: at(20, 18, 10), now: now).title, "A nap from yesterday at 6:10 PM was never ended.")
        XCTAssertEqual(ask(start: at(19, 18, 10), now: now).title, "A nap from Sat at 6:10 PM was never ended.")
        XCTAssertEqual(ask(start: at(14, 18, 10), now: now).title, "A nap from Dec 14 at 6:10 PM was never ended.")
        XCTAssertEqual(ask(start: at(19, 19, 5), now: now, night: true).title, "A night sleep from Sat at 7:05 PM was never ended.")
        XCTAssertEqual(ask(start: at(19, 18, 10), now: now, by: "Sam").title, "A nap from Sat at 6:10 PM was never ended.", "the question is the same whoever started it")
    }
    func testTheStaleSublineUsesThePronounRules() {
        let a = ask(start: at(19, 18, 10), now: at(21, 14, 50))
        XCTAssertEqual(a.staleSubline, "When did Milo wake?")
        XCTAssertEqual(ask(start: at(19, 18, 10), now: at(21, 14, 50), baby: they).staleSubline, "When did they wake?")
        XCTAssertEqual(ask(start: at(19, 18, 10), now: at(21, 14, 50), baby: BabyRef(name: nil, pronoun: .she)).staleSubline, "When did she wake?")
    }

    // MARK: Fifteen hours fifty-nine vs sixteen hours one

    func testTheStaleBoundary() {
        let start = at(20, 18, 10)
        let under = ask(start: start, now: start.addingTimeInterval(15 * 3600 + 59 * 60))
        let over = ask(start: start, now: start.addingTimeInterval(16 * 3600 + 60))
        let exactly = ask(start: start, now: start.addingTimeInterval(16 * 3600))
        XCTAssertFalse(under.isStale); XCTAssertTrue(under.title.hasSuffix("still asleep?"))
        XCTAssertTrue(over.isStale); XCTAssertTrue(over.title.hasSuffix("was never ended."))
        XCTAssertFalse(exactly.isStale, "more than 16 h")
        XCTAssertEqual(BackfillDraft.maxNight, 16 * 3600)
        XCTAssertEqual(OpenSleepAsk.staleAfter, BackfillDraft.maxNight, "one constant")
    }
    func testAStaleSheetDoesNotOfferStillAsleepAndOpensOnThePicker() {
        let start = at(20, 18, 10)
        XCTAssertTrue(ask(start: start, now: start.addingTimeInterval(16 * 3600 + 60)).showsStillAsleep == false)
        XCTAssertTrue(ask(start: start, now: start.addingTimeInterval(15 * 3600 + 59 * 60)).showsStillAsleep)
    }
    func testAReopenedSleepIsNeverTheStaleQuestion() {
        var a = ask(start: at(14, 18, 10), now: at(21, 14, 50)); a.reopening = true
        XCTAssertFalse(a.isStale, "Woke earlier makes no sense for a re-open")
    }

    // MARK: The defaults

    func testANapDefaultsToAnHourAfterItStarted() {
        let a = ask(start: at(19, 18, 10), now: at(21, 14, 50))
        XCTAssertEqual(a.defaultWake, at(19, 19, 10))
    }
    func testANightSleepDefaultsToHalfPastSixTheNextMorning() {
        XCTAssertEqual(ask(start: at(19, 19, 5), now: at(21, 14, 50), night: true).defaultWake, at(20, 6, 30))
        XCTAssertEqual(ask(start: at(20, 0, 20), now: at(21, 14, 50), night: true).defaultWake, at(20, 6, 30), "started after midnight: that morning")
    }
    func testTheNightMorningIsInTheStoresCalendar() {
        let sg = calendar("Asia/Singapore")
        XCTAssertEqual(ask(start: at(19, 19, 5, sg), now: at(21, 14, 50, sg), night: true, c: sg).defaultWake, at(20, 6, 30, sg))
    }
    func testTheDefaultIsClampedToTheNewSleepsStart() {
        // History's + for an earlier day: the new sleep starts at 05:00 on the 20th, before 06:30
        let a = ask(start: at(19, 19, 5), now: at(21, 14, 50), night: true, newStart: at(20, 5, 0))
        XCTAssertEqual(a.defaultWake, at(20, 5, 0))
    }
    func testTheNonStaleDefaultIsUnchanged() {
        let info = OpenSleepInfo(id: "x", start: at(21, 14, 10), isNight: false, expectedWakeAt: at(21, 14, 40), startedBy: nil)
        let a = OpenSleepAsk(open: info, newStart: at(21, 14, 50), location: "crib", now: at(21, 14, 50), baby: milo, calendar: cal)
        XCTAssertEqual(a.defaultWake, at(21, 14, 40))
    }

    // MARK: Saving

    func makeStore(now: Date) throws -> AppStore {
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.112f.\(UUID().uuidString)")!)
        return store
    }
    func testTheStaleSaveEndsTheOldSleepAtThePickedTimeAndStartsTheNewOne() async throws {
        let now = at(21, 14, 50)
        let store = try makeStore(now: now)
        let old = store.logSleep(start: at(19, 19, 5), end: nil, location: "crib")
        guard case .ask(let a) = store.startSleep(.asleep(now: now, location: "contact")) else { return XCTFail("expected an ask") }
        XCTAssertTrue(a.isStale)
        let r = await store.answerWokeEarlier(a, at: a.defaultWake)
        XCTAssertEqual(r, .saved)
        XCTAssertEqual(store.event(id: old.id)?.end, at(20, 6, 30))
        let open = store.events.filter { $0.type == EventKind.sleep && !$0.deleted && $0.end == nil }
        XCTAssertEqual(open.count, 1); XCTAssertEqual(open.first?.start, now); XCTAssertEqual(open.first?.text("location"), "contact")
    }
    func testTheStaleSaveIsOneBatchAndNeverOverwritesARealEnd() async throws {
        let now = at(21, 14, 50)
        let mock = MockAPIClient(clock: { now }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.112f.\(UUID().uuidString)")!)
        let old = store.logSleep(start: at(19, 18, 10), end: nil, location: "crib")
        await store.flush()
        let before = mock.pushBatches.count
        guard case .ask(let a) = store.startSleep(.asleep(now: now, location: "crib")) else { return XCTFail("expected an ask") }
        _ = await store.answerWokeEarlier(a, at: at(19, 19, 40))
        await store.flush()
        XCTAssertEqual(mock.pushBatches.count - before, 1)
        XCTAssertEqual(mock.pushBatches.last?.first, old.id)
        XCTAssertEqual(mock.pushBatches.last?.count, 2)
        XCTAssertEqual(store.event(id: old.id)?.end, at(19, 19, 40))
    }
    func testAPickedTimeBeforeTheStartIsStillRefused() async throws {
        let now = at(21, 14, 50)
        let store = try makeStore(now: now)
        let old = store.logSleep(start: at(19, 18, 10), end: nil, location: "crib")
        guard case .ask(let a) = store.startSleep(.asleep(now: now, location: "crib")) else { return XCTFail("expected an ask") }
        let r = await store.answerWokeEarlier(a, at: at(19, 18, 10))
        XCTAssertEqual(r, .beforeStart)
        XCTAssertNil(store.event(id: old.id)?.end)
    }
}
