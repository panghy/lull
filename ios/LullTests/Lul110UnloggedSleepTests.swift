import XCTest
import SwiftData
@testable import Lull

/// LUL-110 (app half): `plan.likelyUnloggedSleep` -> one dim line on Home, and never the server's raw guard text.
@MainActor final class Lul110UnloggedSleepTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var containers: [ModelContainer] = []
    let raw = "The wake window before a planned nap is 6 h. That is more than twice the top of the usual range at this age (1 h)."
    override func tearDown() { Fmt.use24hOverride = nil }

    private func makeStore() throws -> AppStore {
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return AppStore(api: MockAPIClient(clock: { now }, seed: false), context: c.mainContext, session: session, clock: { now }, calendar: cal)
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

    // MARK: Home model

    func testTheLineIsDimWithNoFlagIn12And24Hour() throws {
        let store = try makeStore()
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: wake(8, 40))
        show(store, plan)
        let n = try XCTUnwrap(store.planNotice)
        Fmt.use24hOverride = false
        XCTAssertEqual(n.text(calendar: cal), "No sleep logged since 8:40 AM. Log a nap to keep the plan on track.")
        Fmt.use24hOverride = true
        XCTAssertEqual(n.text(calendar: cal), "No sleep logged since 08:40. Log a nap to keep the plan on track.")
        XCTAssertFalse(n.showsFlag)
        XCTAssertEqual(n.accessibilityHint, "Opens the sleep log")
    }
    func testAFlaggedPlanShowsThePlainLineWithTheFlagAndNeverTheGuardText() throws {
        let store = try makeStore()
        show(store, PlanDTO(rows: [], status: "flagged", note: raw))
        let n = try XCTUnwrap(store.planNotice)
        XCTAssertEqual(n.text(calendar: cal), "Some of today's times may be off. Check that recent sleeps and feeds are logged.")
        XCTAssertTrue(n.showsFlag)
        XCTAssertFalse(n.text(calendar: cal).contains("twice the top of the usual range"))
        XCTAssertEqual(store.planNote, raw, "the server's note stays available to the debug page")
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
        XCTAssertFalse(store.planNotice?.text(calendar: cal).contains("No sleep logged") ?? true)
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
