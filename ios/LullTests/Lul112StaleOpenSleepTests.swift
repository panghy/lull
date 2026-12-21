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

/// LUL-112 round 7: in the forgotten-sleep picker the day and the "ago" line count from NOW (as on Home), not from the new sleep's start.
/// Every calendar pins its time zone AND locale.
@MainActor final class Lul112StalePickerReferenceTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.locale = Locale(identifier: "en_US_POSIX"); return c }()
    let loc = Locale(identifier: "en_US_POSIX")
    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    /// December 2026: the 21st is a Monday, so the 22nd is a Tuesday and the 20th a Sunday.
    func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    /// History +, a Tuesday 2:09 PM; the new sleep started Monday 7:00 PM; the open one began Saturday; the parent picks Sunday 7:10 PM.
    func testStalePickerCountsFromNowLikeHome() {
        let now = at(22, 14, 9), newStart = at(21, 19, 0), pick = at(20, 19, 10)
        let home = TimeSelection(value: pick, now: now, calendar: cal, locale: loc)
        let ask = OpenSleepAsk(open: OpenSleepInfo(id: "5e5e5e5e-0000-4000-8000-000000000002", start: at(19, 22, 0), isNight: true, expectedWakeAt: nil, startedBy: nil),
                               newStart: newStart, location: "crib", now: now, baby: BabyRef(name: "Milo", pronoun: .he), latestWake: nil, calendar: cal)
        let stale = ask.wakeSelection(pick, calendar: cal, locale: loc)
        XCTAssertEqual(stale.now, newStart, "still capped at the new sleep's start")
        XCTAssertEqual(stale.dayLabel, "Sun")
        XCTAssertEqual(stale.dayLabel, home.dayLabel)
        XCTAssertEqual(stale.hint, "2 days ago")
        XCTAssertEqual(stale.hint, home.hint)
        XCTAssertEqual(stale.readout, "7:10 PM")
        XCTAssertTrue(stale.hintWarns)
    }
    func testWithoutAReferenceNothingChanges() {
        let s = TimeSelection(value: at(20, 19, 10), now: at(21, 19, 0), calendar: cal, locale: loc)
        XCTAssertEqual(s.dayLabel, "Yesterday")
        XCTAssertEqual(s.hint, "23 h 50 min ago")
    }
    func testTheCapStillHoldsWithAReference() {
        var s = TimeSelection(value: at(21, 18, 0), now: at(21, 19, 0), calendar: cal, locale: loc, reference: at(22, 14, 9))
        s.nudge(120)
        XCTAssertEqual(s.value, at(21, 19, 0))
    }
}

/// LUL-112 round 7 (review add-on): nap or night by the sleep's START on every path, the stale 409, DST, the shared day ladder.
/// Every calendar pins its time zone AND locale.
@MainActor final class Lul112Round7Tests: XCTestCase {
    func calendar(_ tz: String = "UTC", _ locale: String = "en_US_POSIX") -> Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; c.locale = Locale(identifier: locale); return c
    }
    lazy var cal = calendar()
    var containers: [ModelContainer] = []
    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func at(_ day: Int, _ h: Int, _ m: Int = 0, month: Int = 12, _ c: Calendar? = nil) -> Date {
        (c ?? cal).date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m))!
    }
    func makeStore(now: Date, calendar c: Calendar? = nil) throws -> (AppStore, MockAPIClient) {
        let k = c ?? cal
        let mock = MockAPIClient(clock: { now }, seed: false); mock.calendar = k
        let container = try LullSchema.container(inMemory: true); containers.append(container)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: container.mainContext, session: session, clock: { now }, calendar: k)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.112r7.\(UUID().uuidString)")!)
        return (store, mock)
    }

    // MARK: Nap or night is the sleep's own, by its start (MUST 1)

    /// A nap from yesterday 6:10 PM, still open at 8:00 AM (13 h 50: not stale). Home reads 8:00 AM as the night; the sleep is a nap.
    func testANapFromYesterdayEveningIsStillANapAtEightInTheMorning() throws {
        let now = at(21, 8, 0)
        let (store, _) = try makeStore(now: now)
        _ = store.logSleep(start: at(20, 18, 10), end: nil, location: "crib")
        guard case .ask(let a) = store.startSleep(.asleep(now: now, location: "crib")) else { return XCTFail("expected an ask") }
        XCTAssertFalse(a.isStale)
        XCTAssertFalse(a.open.isNight, "by its start (6:10 PM, no plan bedtime) it is a nap")
        XCTAssertEqual(a.kindPhrase, "nap")
        XCTAssertTrue(a.title.contains("nap from yesterday at 6:10 PM"), a.title)
    }
    /// The opposite: a night sleep from yesterday 7:05 PM, still open at 9:00 AM (13 h 55) while Home may read the morning as day.
    func testANightFromYesterdayEveningIsStillANightInTheMorning() throws {
        let now = at(21, 9, 0)
        let (store, _) = try makeStore(now: now)
        _ = store.logSleep(start: at(20, 19, 5), end: nil, location: "crib")
        guard case .ask(let a) = store.startSleep(.asleep(now: now, location: "crib")) else { return XCTFail("expected an ask") }
        XCTAssertFalse(a.isStale)
        XCTAssertTrue(a.open.isNight)
        XCTAssertTrue(a.title.contains("night sleep from yesterday at 7:05 PM"), a.title)
    }
    /// A stale NAP by its start while Home says night (3:00 AM, 37 h later).
    func testAStaleNapByItsStartIsANapWhileHomeSaysNight() throws {
        let now = at(21, 3, 0)
        let (store, _) = try makeStore(now: now)
        _ = store.logSleep(start: at(19, 14, 0), end: nil, location: "crib")
        guard case .ask(let a) = store.startSleep(.asleep(now: now, location: "crib")) else { return XCTFail("expected an ask") }
        XCTAssertTrue(a.isStale)
        XCTAssertFalse(a.open.isNight)
        XCTAssertEqual(a.title, "A nap from Sat at 2:00 PM was never ended.")
    }

    // MARK: A stale sleep from the server's 409 (SHOULD 2)

    func testAStaleSleepFromAnotherCaregiverOn409() async throws {
        let now = at(21, 14, 50)
        let (store, mock) = try makeStore(now: now)
        let start = now.addingTimeInterval(-44 * 3600)   // Sat 6:50 PM
        let other = OpenSleepInfo(id: "7a7a7a7a-0000-4000-8000-000000000044", start: start, isNight: false, expectedWakeAt: nil,
                                  startedBy: .init(memberId: "m-sam", name: "Sam"))
        mock.openSleepConflict = other
        guard case .started = store.startSleep(.asleep(now: now, location: "crib")) else { return XCTFail("expected started") }
        await store.flush()
        let a = try XCTUnwrap(store.openSleepAsk)
        XCTAssertTrue(a.isStale)
        XCTAssertEqual(a.title, "A nap from Sat at 6:50 PM was never ended.")
        XCTAssertFalse(a.showsStillAsleep)
        let r = await store.answerWokeEarlier(a, at: a.defaultWake)
        XCTAssertEqual(r, .saved)
        XCTAssertEqual(store.event(id: other.id)?.end, a.defaultWake, "the other caregiver's sleep was brought in and ended")
        XCTAssertEqual(a.defaultWake, start.addingTimeInterval(3600))
        XCTAssertNil(store.openSleepAsk)
    }

    // MARK: Daylight saving (SHOULD 3)

    func testANightFromTheEveningBeforeTheClocksGoBack() {
        let ny = calendar("America/New_York")
        let start = at(31, 19, 5, month: 10, ny)
        let info = OpenSleepInfo(id: "x", start: start, isNight: true, expectedWakeAt: nil, startedBy: nil)
        let a = OpenSleepAsk(open: info, newStart: at(2, 14, 50, month: 11, ny), location: "crib", now: at(2, 14, 50, month: 11, ny),
                             baby: BabyRef(name: "Milo", pronoun: .he), calendar: ny)
        XCTAssertTrue(a.isStale)
        XCTAssertEqual(a.defaultWake, at(1, 6, 30, month: 11, ny), "Nov 1 6:30 AM, in New York")
        XCTAssertEqual(ny.dateComponents([.hour, .minute], from: a.defaultWake).hour, 6)
        XCTAssertEqual(a.defaultWake.timeIntervalSince(start), (11 * 3600 + 25 * 60) + 3600, "the night is an hour longer in real time")
        XCTAssertEqual(a.title, "A night sleep from Sat at 7:05 PM was never ended.")
    }
    func testTheDayWordAcrossTheChange() {
        let ny = calendar("America/New_York")
        // Nov 1 is 25 hours long
        XCTAssertEqual(Fmt.dayWord(at(31, 23, 30, month: 10, ny), now: at(1, 8, 0, month: 11, ny), calendar: ny), "yesterday")
        XCTAssertEqual(Fmt.dayWord(at(1, 0, 30, month: 11, ny), now: at(2, 0, 10, month: 11, ny), calendar: ny), "yesterday", "23.7 h, but a calendar day back")
        XCTAssertEqual(Fmt.dayWord(at(31, 20, 0, month: 10, ny), now: at(2, 0, 30, month: 11, ny), calendar: ny), "Sat", "only 28.5 h, but two calendar days")
        XCTAssertNil(Fmt.dayWord(at(2, 0, 5, month: 11, ny), now: at(2, 9, 0, month: 11, ny), calendar: ny))
    }

    // MARK: The one ladder (SHOULD 5, 6, NIT 7)

    func testThePickerLabelUsesTheLadderAndTheMonthDayForAWeekOrMore() {
        let now = at(21, 14, 50)
        func label(_ d: Date, _ c: Calendar, _ l: String) -> String? { TimeSelection(value: d, now: now, calendar: c, locale: Locale(identifier: l)).dayLabel }
        XCTAssertNil(label(at(21, 9, 0), cal, "en_US_POSIX"))
        XCTAssertEqual(label(at(20, 19, 10), cal, "en_US_POSIX"), "Yesterday")
        XCTAssertEqual(label(at(19, 19, 10), cal, "en_US_POSIX"), "Sat")
        XCTAssertEqual(label(at(15, 19, 10), cal, "en_US_POSIX"), "Tue", "six days back is a weekday")
        XCTAssertEqual(label(at(14, 19, 10), cal, "en_US_POSIX"), "Dec 14", "seven days back is the date, not Monday again")
        let gb = calendar("UTC", "en_GB")
        XCTAssertEqual(label(at(14, 19, 10, gb), gb, "en_GB"), "14 Dec")
    }
    func testPlanNoticeAndTheSheetSayTheSameWords() {
        let now = at(21, 14, 50)
        for t in [at(21, 8, 40), at(20, 20, 40), at(19, 20, 40), at(14, 20, 40)] {
            let line = PlanNotice.unloggedSleep(since: t).accessibilityLabel(calendar: cal, now: now)
            XCTAssertEqual(line, "No sleep logged since \(Fmt.dayAndTime(t, now: now, calendar: cal))")
        }
    }
    func testAnOpenSleepOnALaterDayStillSaysAt() {
        // a clock that is behind: the open sleep "began tomorrow" at 6:10 PM
        let info = OpenSleepInfo(id: "x", start: at(22, 18, 10), isNight: false, expectedWakeAt: nil, startedBy: .init(memberId: "m-x", name: "Sam"))
        let a = OpenSleepAsk(open: info, newStart: at(21, 14, 50), location: "crib", now: at(21, 14, 50), baby: BabyRef(name: "Milo", pronoun: .he), calendar: cal)
        XCTAssertEqual(a.title, "Sam started a nap at 6:10 PM. Is Milo still asleep?")
    }
}
