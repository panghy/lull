import XCTest
import SwiftData
@testable import Lull

/// LUL-110 (app half): `plan.likelyUnloggedSleep` -> one dim line on Home, and never the server's raw guard text.
@MainActor final class Lul110UnloggedSleepTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.locale = Locale(identifier: "en_US"); return c }()   // locale pinned: the weekday and date words must not follow the machine
    var containers: [ModelContainer] = []
    var noon: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))! }
    let raw = "The wake window before a planned nap is 6 h. That is more than twice the top of the usual range at this age (1 h)."
    override func tearDown() { Fmt.use24hOverride = nil }

    private func makeStore() throws -> AppStore { try makeStoreAndMock().0 }
    private func makeStoreAndMock(now: Date? = nil) throws -> (AppStore, MockAPIClient) {
        let now = now ?? cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let mock = MockAPIClient(clock: { now }, seed: false)
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal), mock)
    }
    private func decode(_ extra: String) throws -> PlanDTO {
        let json = #"{"rows":[],"status":"fresh","createdAt":"2026-12-08T13:10:00Z"\#(extra)}"#
        return try LullJSON.decoder.decode(PlanDTO.self, from: Data(json.utf8))
    }
    private func wake(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
    private func show(_ store: AppStore, _ plan: PlanDTO) { store.applyPlanUpdate(PlanUpdate(plan: plan, statusLine: nil)) }

    // MARK: decoding

    func testDecodesThePresentField() throws {
        let p = try decode(#","likelyUnloggedSleep":{"lastWakeAt":"2026-12-08T08:40:00Z"}"#)
        XCTAssertEqual(p.likelyUnloggedSleep?.lastWakeAt, wake(8, 40))
    }
    func testAnOlderServerWithoutTheFieldDecodes() throws {
        let p = try decode("")
        XCTAssertNil(p.likelyUnloggedSleep)
    }
    func testAMalformedTimeIsAbsentAndTheRestOfThePlanDecodes() throws {
        let p = try decode(#","note":"n","likelyUnloggedSleep":{"lastWakeAt":"soon"}"#)
        XCTAssertNil(p.likelyUnloggedSleep)
        XCTAssertEqual(p.note, "n")
        XCTAssertNil(try decode(#","likelyUnloggedSleep":"x""#).likelyUnloggedSleep)
    }

    func testAMillisecondTimestampDecodes() throws {
        let p = try decode(#","likelyUnloggedSleep":{"lastWakeAt":"2026-12-08T08:40:00.000Z"}"#)
        XCTAssertEqual(p.likelyUnloggedSleep?.lastWakeAt, wake(8, 40))
    }
    func testFlaggedPlusTheHintThroughJSONShowsOnlyTheFlaggedLine() throws {
        let store = try makeStore()
        let json = #"{"rows":[],"status":"flagged","note":"raw guard text","createdAt":"2026-12-08T13:10:00Z","likelyUnloggedSleep":{"lastWakeAt":"2026-12-08T08:40:00Z"}}"#
        show(store, try LullJSON.decoder.decode(PlanDTO.self, from: Data(json.utf8)))
        XCTAssertEqual(store.planNotice, .flagged)
    }

    // MARK: Home model

    /// The server's hint is as old as the plan: a sleep logged here since hides the line at once, without waiting for a newer plan.
    private func hinted(_ store: AppStore) {
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: wake(8, 40))
        show(store, plan)
        XCTAssertNotNil(store.planNotice, "the line shows before the log")
    }
    func testStartingASleepHidesTheLineAtOnce() throws {
        let store = try makeStore(); hinted(store)
        store.log(EventKind.sleep, start: wake(14, 10))
        XCTAssertNil(store.planNotice)
    }
    func testAPastSleepEndingAfterTheWakeHidesTheLine() throws {
        let store = try makeStore(); hinted(store)
        store.log(EventKind.sleep, start: wake(9, 0), end: wake(10, 0))
        XCTAssertNil(store.planNotice)
    }
    func testASleepThatEndedBeforeTheWakeKeepsTheLine() throws {
        let store = try makeStore(); hinted(store)
        store.log(EventKind.sleep, start: wake(6, 0), end: wake(8, 0))
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 0)), "LUL-110 r4: the line names the ring's awake-since, the local wake")
    }
    /// The server cuts times to milliseconds, so a nap that ends a hair after the (cut) wake is the nap the hint is measured from, not a new one.
    func testASleepEndingWithinAMillisecondOfTheWakeKeepsTheLine() throws {
        let store = try makeStore(); hinted(store)
        store.log(EventKind.sleep, start: wake(7, 0), end: wake(8, 40).addingTimeInterval(0.0004))
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 40)))
    }
    func testASleepEndingTwoSecondsAfterTheWakeHidesTheLine() throws {
        let store = try makeStore(); hinted(store)
        store.log(EventKind.sleep, start: wake(7, 0), end: wake(8, 40).addingTimeInterval(2))
        XCTAssertNil(store.planNotice)
    }

    /// A sleep the server has (synced), after the wake: it hides the line; deleting it brings the line back.
    func testDeletingASyncedSleepAfterTheWakeBringsTheLineBack() async throws {
        let store = try makeStore(); hinted(store)
        let e = store.log(EventKind.sleep, start: wake(9, 0), end: wake(10, 0))
        await store.flush()
        XCTAssertNil(store.planNotice, "the synced sleep hides the line")
        XCTAssertTrue(store.delete(id: e.id))
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 40)), "the line is back")
        await store.flush()
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 40)), "and stays after the delete reaches the server")
    }
    /// The chat's Undo of a "deleted that sleep" receipt restores it: the line hides again.
    func testAChatUndoRestoreOfThatSleepHidesTheLineAgain() async throws {
        let (store, mock) = try makeStoreAndMock(); hinted(store)
        let e = store.log(EventKind.sleep, start: wake(9, 0), end: wake(10, 0))
        await store.flush()
        XCTAssertTrue(store.delete(id: e.id)); await store.flush()
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 40)))
        mock.seedChat([ChatMessageDTO(id: "u1", kind: "receipt", text: "Deleted the sleep", createdAt: noon, undo: UndoOp(op: "restore", eventId: nil, event: e))])
        await store.refresh()
        hinted2(store)
        let m = try XCTUnwrap(store.chat.first { $0.id == "u1" })
        store.undo(m)
        XCTAssertNil(store.planNotice, "the restored sleep hides the line again")
    }
    private func hinted2(_ store: AppStore) {
        var plan = PlanDTO(rows: [], createdAt: Date().addingTimeInterval(60)); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: wake(8, 40))
        show(store, plan)
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 40)), "the line shows before the undo")
    }

    // MARK: age-out (the server's UNLOGGED_SLEEP_MAX_AGE_MS: 24 h)

    func testAWakeOlderThan24HoursShowsNoLine() throws {
        let now = wake(14, 10)
        let store = try makeStoreAndMock(now: now).0
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: now.addingTimeInterval(-25 * 3600))
        show(store, plan)
        XCTAssertNil(store.planNotice, "a cached plan offline must not say 'since 11:59 PM' a day later")
    }
    func testAWakeExactly24HoursAgoShowsNoLine() throws {
        let now = wake(14, 10)
        let store = try makeStoreAndMock(now: now).0
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: now.addingTimeInterval(-24 * 3600))
        show(store, plan)
        XCTAssertNil(store.planNotice, "the server's cut is now - wake >= 24 h")
    }
    func testAWake23HoursAgoReadsYesterdayAt() throws {
        let now = wake(14, 10)
        let store = try makeStoreAndMock(now: now).0
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: now.addingTimeInterval(-23 * 3600))
        show(store, plan)
        Fmt.use24hOverride = false
        let n = try XCTUnwrap(store.planNotice)
        XCTAssertEqual(n.text(calendar: cal, now: now), "No sleep logged since yesterday at 3:10 PM. Log a sleep ›")
    }

    /// The mock behind LULL_UNLOGGED_SLEEP=1: no seeded sleep runs or ends after the wake, or the line would hide itself.
    func testTheMockDropsTheSleepsSinceTheWake() {
        let local = Calendar.current   // the mock seeds its day in the device's calendar, as LULL_NOW reads it
        let now = local.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        let t = now.addingTimeInterval(-5.5 * 3600)   // 8:40, the switch's wake
        let mock = MockAPIClient(clock: { now })
        func since() -> Bool { mock.events.values.contains { $0.type == EventKind.sleep && ($0.endAt ?? .distantFuture) > t } }
        XCTAssertTrue(since(), "the seeded day has naps")
        mock.dropSleeps(endingAfter: t)
        XCTAssertFalse(since())
        XCTAssertTrue(mock.events.values.contains { $0.type != EventKind.sleep }, "the day's feeds and diapers stay")
    }

    // MARK: an old wake

    private func day(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
    func testAWakeFromYesterdayReadsYesterdayAt() {
        let n = PlanNotice.unloggedSleep(since: day(7, 20, 40))
        Fmt.use24hOverride = false
        XCTAssertEqual(n.text(calendar: cal, now: noon), "No sleep logged since yesterday at 8:40 PM. Log a sleep ›")
        XCTAssertEqual(n.accessibilityLabel(calendar: cal, now: noon), "No sleep logged since yesterday at 8:40 PM")
        Fmt.use24hOverride = true
        XCTAssertEqual(n.text(calendar: cal, now: noon), "No sleep logged since yesterday at 20:40. Log a sleep ›")
        XCTAssertEqual(n.accessibilityLabel(calendar: cal, now: noon), "No sleep logged since yesterday at 20:40")
        XCTAssertEqual(n.leadText(calendar: cal, now: noon), "No sleep logged since yesterday at 20:40. ")
    }
    // MARK: older than yesterday (round 5): the weekday for 2-6 days, the month and day from 7

    private var us: Calendar { var c = cal; c.locale = Locale(identifier: "en_US"); return c }
    private func lines(_ n: PlanNotice, _ c: Calendar) -> (text: String, label: String?) { (n.text(calendar: c, now: noon), n.accessibilityLabel(calendar: c, now: noon)) }
    func testTwoDaysBackReadsTheWeekday() {
        Fmt.use24hOverride = false
        let l = lines(.unloggedSleep(since: day(6, 20, 0)), us)   // Sunday the 6th; noon is Tuesday the 8th
        XCTAssertEqual(l.text, "No sleep logged since Sun at 8:00 PM. Log a sleep ›")
        XCTAssertEqual(l.label, "No sleep logged since Sun at 8:00 PM")
    }
    func testSixDaysBackStillReadsTheWeekday() {
        Fmt.use24hOverride = false
        XCTAssertEqual(lines(.unloggedSleep(since: day(2, 20, 0)), us).label, "No sleep logged since Wed at 8:00 PM")
    }
    func testSevenDaysBackReadsTheMonthAndDay() {
        Fmt.use24hOverride = false
        let l = lines(.unloggedSleep(since: day(1, 20, 0)), us)
        XCTAssertEqual(l.text, "No sleep logged since Dec 1 at 8:00 PM. Log a sleep ›")
        XCTAssertEqual(l.label, "No sleep logged since Dec 1 at 8:00 PM")
        XCTAssertEqual(lines(.unloggedSleep(since: day(1, 0, 0).addingTimeInterval(-60)), us).label, "No sleep logged since Nov 30 at 11:59 PM")
    }
    func testTheOlderFormsFollow24HourTime() {
        Fmt.use24hOverride = true
        XCTAssertEqual(lines(.unloggedSleep(since: day(6, 20, 0)), us).label, "No sleep logged since Sun at 20:00")
        XCTAssertEqual(lines(.unloggedSleep(since: day(1, 20, 0)), us).label, "No sleep logged since Dec 1 at 20:00")
    }
    func testTheOlderFormsFollowTheStoreTimeZone() {
        Fmt.use24hOverride = true
        var tokyo = us; tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 2026-12-06 16:00 UTC is 01:00 on Monday the 7th in Tokyo (yesterday there, from 2026-12-08 12:00 UTC = 21:00 on the 8th)
        XCTAssertEqual(PlanNotice.unloggedSleep(since: day(6, 16, 0)).accessibilityLabel(calendar: tokyo, now: day(8, 12, 0)), "No sleep logged since yesterday at 01:00")
        // 2026-12-05 16:00 UTC is 01:00 on Sunday the 6th in Tokyo: two days back
        XCTAssertEqual(PlanNotice.unloggedSleep(since: day(5, 16, 0)).accessibilityLabel(calendar: tokyo, now: day(8, 12, 0)), "No sleep logged since Sun at 01:00")
    }
    /// The weekday and month follow the calendar's locale, not English.
    func testTheOlderFormsFollowTheCalendarsLocale() {
        var de = cal; de.locale = Locale(identifier: "de_DE")
        Fmt.use24hOverride = true
        let l = lines(.unloggedSleep(since: day(6, 20, 0)), de).label ?? ""
        XCTAssertTrue(l.contains("So"), l)
        XCTAssertFalse(l.contains("Sun"), l)
    }

    // MARK: the action follows the rung (round 5): "Log a nap" for a wake today, "Log a sleep" before today

    private func action(_ t: Date, _ c: Calendar? = nil) -> String { PlanNotice.unloggedSleep(since: t).actionPhrase(calendar: c ?? us, now: noon) }
    func testTheActionReadsLogANapOnlyForAWakeToday() {
        XCTAssertEqual(action(day(8, 8, 40)), "Log a nap")
        XCTAssertEqual(action(day(8, 0, 0)), "Log a nap")
        XCTAssertEqual(action(day(7, 16, 30)), "Log a sleep", "yesterday")
        XCTAssertEqual(action(day(6, 20, 0)), "Log a sleep", "2 days back")
        XCTAssertEqual(action(day(2, 20, 0)), "Log a sleep", "6 days back")
        XCTAssertEqual(action(day(1, 20, 0)), "Log a sleep", "7 days back")
    }
    func testEachRungsWholeLine() {
        Fmt.use24hOverride = false
        func t(_ d: Date) -> String { PlanNotice.unloggedSleep(since: d).text(calendar: us, now: noon) }
        XCTAssertEqual(t(day(8, 8, 40)), "No sleep logged since 8:40 AM. Log a nap ›")
        XCTAssertEqual(t(day(7, 16, 30)), "No sleep logged since yesterday at 4:30 PM. Log a sleep ›")
        XCTAssertEqual(t(day(6, 20, 0)), "No sleep logged since Sun at 8:00 PM. Log a sleep ›")
        XCTAssertEqual(t(day(2, 20, 0)), "No sleep logged since Wed at 8:00 PM. Log a sleep ›")
        XCTAssertEqual(t(day(1, 20, 0)), "No sleep logged since Dec 1 at 8:00 PM. Log a sleep ›")
        Fmt.use24hOverride = true
        XCTAssertEqual(t(day(2, 20, 0)), "No sleep logged since Wed at 20:00. Log a sleep ›")
    }
    func testTheDateRungUsesTheLocalesOrder() {
        var gb = cal; gb.locale = Locale(identifier: "en_GB")
        Fmt.use24hOverride = true
        XCTAssertEqual(PlanNotice.unloggedSleep(since: day(1, 20, 0)).accessibilityLabel(calendar: gb, now: noon), "No sleep logged since 1 Dec at 20:00")
        var us2 = cal; us2.locale = Locale(identifier: "en_US")
        XCTAssertEqual(PlanNotice.unloggedSleep(since: day(1, 20, 0)).accessibilityLabel(calendar: us2, now: noon), "No sleep logged since Dec 1 at 20:00")
    }
    func testTheActionTapStillOpensTheSleepLogWhateverItSays() {
        XCTAssertEqual(PlanNotice.unloggedSleep(since: day(6, 20, 0)).accessibilityHint, "Opens the log on Sleep")
    }

    func testTheMidnightEdge() {
        Fmt.use24hOverride = false
        let midnight = day(8, 0, 0)
        XCTAssertTrue(PlanNotice.unloggedSleep(since: midnight.addingTimeInterval(-1)).text(calendar: cal, now: noon).hasPrefix("No sleep logged since yesterday at 11:59 PM."))
        XCTAssertTrue(PlanNotice.unloggedSleep(since: midnight).text(calendar: cal, now: noon).hasPrefix("No sleep logged since 12:00 AM."), "00:00 today is today")
        XCTAssertTrue(PlanNotice.unloggedSleep(since: day(7, 0, 0)).text(calendar: cal, now: noon).hasPrefix("No sleep logged since yesterday at 12:00 AM."))
        XCTAssertTrue(PlanNotice.unloggedSleep(since: day(6, 23, 59)).text(calendar: cal, now: noon).hasPrefix("No sleep logged since Sun at 11:59 PM."), "two days back is not yesterday: the weekday")
    }
    func testYesterdayFollowsTheStoreCalendarsTimeZone() {
        Fmt.use24hOverride = true
        var tokyo = cal; tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!   // UTC+9
        // 2026-12-08 12:00 UTC is 21:00 on the 8th in Tokyo; 2026-12-07 14:30 UTC is 23:30 on the 7th there: yesterday in Tokyo too
        XCTAssertTrue(PlanNotice.unloggedSleep(since: day(7, 14, 30)).text(calendar: tokyo, now: day(8, 12, 0)).hasPrefix("No sleep logged since yesterday at 23:30."))
        // 2026-12-07 15:30 UTC is 00:30 on the 8th in Tokyo: today there, though it is the 7th in UTC
        XCTAssertTrue(PlanNotice.unloggedSleep(since: day(7, 15, 30)).text(calendar: tokyo, now: day(8, 12, 0)).hasPrefix("No sleep logged since 00:30."))
    }


    func testTheLineIsDimWithNoFlagIn12And24Hour() throws {
        let store = try makeStore()
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: wake(8, 40))
        show(store, plan)
        let n = try XCTUnwrap(store.planNotice)
        Fmt.use24hOverride = false
        XCTAssertEqual(n.text(calendar: cal, now: noon), "No sleep logged since 8:40 AM. Log a nap ›")
        Fmt.use24hOverride = true
        XCTAssertEqual(n.text(calendar: cal, now: noon), "No sleep logged since 08:40. Log a nap ›")
        XCTAssertFalse(n.showsFlag)
        XCTAssertEqual(n.accessibilityHint, "Opens the log on Sleep")
        XCTAssertNil(PlanNotice.flagged.accessibilityHint)
    }
    /// P&D r2: VoiceOver reads the time (Fmt.time) without the call to action, and the hint says where the tap goes.
    func testVoiceOverLabelAndHintIn12And24Hour() {
        let n = PlanNotice.unloggedSleep(since: wake(8, 40))
        Fmt.use24hOverride = false
        XCTAssertEqual(n.accessibilityLabel(calendar: cal, now: noon), "No sleep logged since 8:40 AM")
        Fmt.use24hOverride = true
        XCTAssertEqual(n.accessibilityLabel(calendar: cal, now: noon), "No sleep logged since 08:40")
        XCTAssertEqual(n.accessibilityHint, "Opens the log on Sleep")
        XCTAssertNil(PlanNotice.flagged.accessibilityLabel(calendar: cal, now: noon))
    }
    /// The visible line is the sentence plus the tappable tail; the tail is "Log a nap" and ends the sentence text.
    func testTheTailOfTheLineIsTheActionPhrase() {
        Fmt.use24hOverride = false
        let n = PlanNotice.unloggedSleep(since: wake(8, 40))
        XCTAssertEqual(n.actionPhrase(calendar: cal, now: noon), "Log a nap")
        XCTAssertEqual(n.leadText(calendar: cal, now: noon), "No sleep logged since 8:40 AM. ")
        XCTAssertEqual(n.leadText(calendar: cal, now: noon) + n.actionPhrase(calendar: cal, now: noon) + " ›", n.text(calendar: cal, now: noon))
        XCTAssertTrue(n.text(calendar: cal, now: noon).hasSuffix("Log a nap ›"), "the line ends on the action")
        XCTAssertFalse(n.text(calendar: cal, now: noon).contains("keep the plan on track"))
    }
    func testAFlaggedPlanShowsThePlainLineWithTheFlagAndNeverTheGuardText() throws {
        let store = try makeStore()
        show(store, PlanDTO(rows: [], status: "flagged", note: raw))
        let n = try XCTUnwrap(store.planNotice)
        XCTAssertEqual(n.text(calendar: cal, now: noon), "Some of today's times may be off. Check that recent sleeps and feeds are logged.")
        XCTAssertTrue(n.showsFlag)
        XCTAssertFalse(n.text(calendar: cal, now: noon).contains("twice the top of the usual range"))
    }
    func testTheLineGoesWithThePlanRefresh() throws {
        let store = try makeStore()
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: wake(8, 40))
        show(store, plan)
        XCTAssertEqual(store.planNotice, .unloggedSleep(since: wake(8, 40)))
        show(store, PlanDTO(rows: [], createdAt: Date().addingTimeInterval(5)))
        XCTAssertNil(store.planNotice, "the line goes once the plan no longer carries the field")
    }
    /// The server sends both when a plan is flagged for another reason and a sleep looks unlogged: the flagged line keeps the spot.
    func testAFlaggedPlanThatAlsoCarriesTheHintShowsOnlyTheFlaggedLine() throws {
        let store = try makeStore()
        var plan = PlanDTO(rows: [], status: "flagged", note: raw); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: wake(8, 40))
        show(store, plan)
        XCTAssertEqual(store.planNotice, .flagged)
        XCTAssertTrue(store.planNotice?.showsFlag == true)
        XCTAssertFalse(store.planNotice?.text(calendar: cal, now: noon).contains("No sleep logged") ?? true)
    }
    func testAFreshPlanHasNoNotice() throws {
        let store = try makeStore(); show(store, PlanDTO(rows: []))
        XCTAssertNil(store.planNotice)
    }
    func testTappingOpensTheLogSheetOnSleep() {
        let e = expectation(forNotification: NotificationRouting.openLogSleep, object: nil)
        PlanNotice.openSleepLog()
        wait(for: [e], timeout: 1)
    }
}
