import XCTest
import SwiftData
@testable import Lull

/// LUL-163: in night mode, Home hides a stale daytime planner `statusLine` until a plan made at or after `nightStart`
/// (the open night sleep's start, falling back to an open `plan.night.startedAt`) arrives. Day mode is unchanged.
@MainActor final class Lul163NightStatusLineTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US")
        return c
    }()
    var containers: [ModelContainer] = []

    override func tearDown() {
        Fmt.use24hOverride = nil
        super.tearDown()
    }

    private func d(_ day: Int, _ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    private func sleep(_ id: String, start: Date, end: Date? = nil) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: end ?? start)
    }

    /// Daytime plan generated at 14:00 with an afternoon nap around 3:45 PM and bedtime around 7:30 PM (morning from 6:00 AM).
    private func daytimePlan(createdAt: Date, night: NightDTO? = nil, nightKnown: Bool = false) -> PlanDTO {
        let nap = PlanRow(
            id: "n2",
            kind: PlanKind.nap,
            earliest: d(11, 15, 30),
            likely: d(11, 15, 45),
            latest: d(11, 16, 0),
            gradient: Gradient(cueFrom: d(11, 15, 25), idealDown: d(11, 15, 45), mustDownBy: d(11, 16, 0),
                               shouldWakeBy: d(11, 16, 45), mustWakeBy: d(11, 17, 0))
        )
        let bed = PlanRow(
            id: "bed",
            kind: PlanKind.bedtime,
            earliest: d(11, 19, 15),
            likely: d(11, 19, 30),
            latest: d(11, 19, 45),
            gradient: Gradient(cueFrom: d(11, 19, 10), idealDown: d(11, 19, 30), mustDownBy: d(11, 19, 45),
                               canWakeFrom: d(12, 6, 0))
        )
        return PlanDTO(rows: [nap, bed], dayStart: d(11, 7, 0), createdAt: createdAt, night: night, nightKnown: nightKnown)
    }

    private func nightPlan(createdAt: Date, nightStartedAt: Date, sleepEventId: String = "bed-sleep") -> PlanDTO {
        let bed = PlanRow(
            id: "bed",
            kind: PlanKind.bedtime,
            earliest: d(11, 19, 15),
            likely: d(11, 19, 30),
            latest: d(11, 19, 45),
            gradient: Gradient(canWakeFrom: d(12, 6, 0)),
            sleepEventId: sleepEventId
        )
        return PlanDTO(
            rows: [bed],
            dayStart: d(11, 7, 0),
            createdAt: createdAt,
            night: NightDTO(sleepEventId: sleepEventId, startedAt: nightStartedAt),
            nightKnown: true
        )
    }

    // MARK: 1. Stale daytime statusLine hidden in night mode

    /// Plan made at 14:00 with "Nap near 3:45", bedtime logged at 19:30, no new plan: at 19:45 in night mode,
    /// `statusDetail` is nil so Home shows only the night headline.
    func testStaleDaytimeStatusLineIsHiddenInNightMode() throws {
        Fmt.use24hOverride = false
        let now = d(11, 19, 45)
        let stalePlan = daytimePlan(createdAt: d(11, 14, 0))
        let bedtime = sleep("bed-sleep", start: d(11, 19, 30))
        let home = HomeModel.make(events: [bedtime], plan: stalePlan, now: now, calendar: cal)

        XCTAssertTrue(home.isNight)
        XCTAssertEqual(home.openSleep?.start, d(11, 19, 30))
        let headline = try XCTUnwrap(home.headline(now: now, calendar: cal, plan: stalePlan))
        XCTAssertEqual(headline, "Before 6:00\u{00A0}AM it's still night.")
        XCTAssertNil(
            HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: headline, home: home, plan: stalePlan, now: now),
            "daytime statusLine from 14:00 must be hidden once night began at 19:30"
        )

        // Same when the stale 14:00 plan carries yesterday's closed night.
        let closedYesterday = NightDTO(sleepEventId: "prev", startedAt: d(10, 19, 30), endedAt: d(11, 6, 50))
        let staleWithClosedNight = daytimePlan(createdAt: d(11, 14, 0), night: closedYesterday, nightKnown: true)
        let homeWithClosed = HomeModel.make(events: [bedtime], plan: staleWithClosedNight, now: now, calendar: cal)
        XCTAssertTrue(homeWithClosed.isNight)
        XCTAssertNil(
            HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: headline, home: homeWithClosed, plan: staleWithClosedNight, now: now),
            "yesterday's closed plan.night must not allow a stale daytime statusLine to show tonight"
        )
    }

    // MARK: 2. Newer plan (after or at exact nightStart) shows statusLine again

    /// Plan made at 19:32 after bedtime at 19:30: its statusLine shows in night mode.
    func testNightPlanCreatedAfterNightStartShowsStatusLine() throws {
        let now = d(11, 19, 45)
        let bedtime = sleep("bed-sleep", start: d(11, 19, 30))
        let freshPlan = nightPlan(createdAt: d(11, 19, 32), nightStartedAt: d(11, 19, 30))
        let home = HomeModel.make(events: [bedtime], plan: freshPlan, now: now, calendar: cal)
        let headline = try XCTUnwrap(home.headline(now: now, calendar: cal, plan: freshPlan))
        let nightLine = "Asleep at 7:30. Expect morning wake around 6:30."

        XCTAssertTrue(home.isNight)
        XCTAssertEqual(
            HomeModel.statusDetail(statusLine: nightLine, headline: headline, home: home, plan: freshPlan, now: now),
            nightLine
        )
    }

    /// Exact boundary: plan made at 19:30 (== nightStart) shows; 1 second earlier (19:29:59) is hidden.
    func testNightPlanCreatedAtExactNightStartBoundaryShowsStatusLine() throws {
        let now = d(11, 19, 45)
        let bedtime = sleep("bed-sleep", start: d(11, 19, 30))
        let line = "Down for the night at 7:30."

        let atBoundary = nightPlan(createdAt: d(11, 19, 30), nightStartedAt: d(11, 19, 30))
        let homeAt = HomeModel.make(events: [bedtime], plan: atBoundary, now: now, calendar: cal)
        let headlineAt = try XCTUnwrap(homeAt.headline(now: now, calendar: cal, plan: atBoundary))
        XCTAssertTrue(homeAt.isNight)
        XCTAssertEqual(
            HomeModel.statusDetail(statusLine: line, headline: headlineAt, home: homeAt, plan: atBoundary, now: now),
            line,
            "plan.createdAt == nightStart must show"
        )

        let justBefore = daytimePlan(createdAt: d(11, 19, 29, 59))
        let homeBefore = HomeModel.make(events: [bedtime], plan: justBefore, now: now, calendar: cal)
        let headlineBefore = try XCTUnwrap(homeBefore.headline(now: now, calendar: cal, plan: justBefore))
        XCTAssertTrue(homeBefore.isNight)
        XCTAssertNil(
            HomeModel.statusDetail(statusLine: line, headline: headlineBefore, home: homeBefore, plan: justBefore, now: now),
            "plan.createdAt 1 second before nightStart must be hidden"
        )
    }

    // MARK: 3. Day mode unchanged

    /// Same 14:00 plan in day mode (awake and during a daytime nap): statusLine shows unchanged.
    func testDayModeStatusLineIsUnchanged() throws {
        let plan1400 = daytimePlan(createdAt: d(11, 14, 0))
        let morningNap = sleep("n1", start: d(11, 9, 30), end: d(11, 10, 45))

        // Awake in day mode at 14:30.
        let awakeNow = d(11, 14, 30)
        let awakeHome = HomeModel.make(events: [morningNap], plan: plan1400, now: awakeNow, calendar: cal)
        let awakeHeadline = try XCTUnwrap(awakeHome.headline(now: awakeNow, calendar: cal, plan: plan1400))
        XCTAssertFalse(awakeHome.isNight)
        XCTAssertEqual(
            HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: awakeHeadline, home: awakeHome, plan: plan1400, now: awakeNow),
            "Nap near 3:45"
        )

        // Open daytime nap started at 15:45 (after plan.createdAt 14:00): still day mode, statusLine must remain visible.
        let napNow = d(11, 16, 0)
        let afternoonNap = sleep("n2", start: d(11, 15, 45))
        let napHome = HomeModel.make(events: [morningNap, afternoonNap], plan: plan1400, now: napNow, calendar: cal)
        let napHeadline = try XCTUnwrap(napHome.headline(now: napNow, calendar: cal, plan: plan1400))
        XCTAssertFalse(napHome.isNight)
        XCTAssertEqual(
            HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: napHeadline, home: napHome, plan: plan1400, now: napNow),
            "Nap near 3:45"
        )
    }

    // MARK: 4. Fallback to plan.night.startedAt when no open night sleep event is present

    /// Awake between night stretches (`openSleep == nil`): falls back to open `plan.night.startedAt`.
    func testFallbackToPlanNightStartedAtWhenAwakeBetweenNightStretches() throws {
        let now = d(11, 23, 15)
        let firstStretch = sleep("bed-sleep", start: d(11, 19, 30), end: d(11, 23, 0))
        let nightLine = "Keep lights dim and settle back down after feeding."

        // Night plan generated at 19:35 (>= plan.night.startedAt 19:30): shows while awake between stretches.
        let freshNightPlan = nightPlan(createdAt: d(11, 19, 35), nightStartedAt: d(11, 19, 30))
        let homeFresh = HomeModel.make(events: [firstStretch], plan: freshNightPlan, now: now, calendar: cal)
        let headlineFresh = try XCTUnwrap(homeFresh.headline(now: now, calendar: cal, plan: freshNightPlan))
        XCTAssertTrue(homeFresh.isNight)
        XCTAssertNil(homeFresh.openSleep)
        XCTAssertEqual(
            HomeModel.statusDetail(statusLine: nightLine, headline: headlineFresh, home: homeFresh, plan: freshNightPlan, now: now),
            nightLine
        )

        // Exact boundary on fallback (`plan.createdAt == plan.night.startedAt`): shows.
        let boundaryNightPlan = nightPlan(createdAt: d(11, 19, 30), nightStartedAt: d(11, 19, 30))
        let homeBoundary = HomeModel.make(events: [firstStretch], plan: boundaryNightPlan, now: now, calendar: cal)
        let headlineBoundary = try XCTUnwrap(homeBoundary.headline(now: now, calendar: cal, plan: boundaryNightPlan))
        XCTAssertTrue(homeBoundary.isNight)
        XCTAssertNil(homeBoundary.openSleep)
        XCTAssertEqual(
            HomeModel.statusDetail(statusLine: nightLine, headline: headlineBoundary, home: homeBoundary, plan: boundaryNightPlan, now: now),
            nightLine
        )

        // Plan predates `plan.night.startedAt` (14:00 < 19:30) with no open sleep: hidden.
        let predatingPlan = nightPlan(createdAt: d(11, 14, 0), nightStartedAt: d(11, 19, 30))
        let homePredating = HomeModel.make(events: [firstStretch], plan: predatingPlan, now: now, calendar: cal)
        let headlinePredating = try XCTUnwrap(homePredating.headline(now: now, calendar: cal, plan: predatingPlan))
        XCTAssertTrue(homePredating.isNight)
        XCTAssertNil(homePredating.openSleep)
        XCTAssertNil(
            HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: headlinePredating, home: homePredating, plan: predatingPlan, now: now)
        )

        // Offline waking between stretches with a 14:00 daytime plan carrying yesterday's closed night: hidden.
        let closedYesterday = NightDTO(sleepEventId: "prev", startedAt: d(10, 19, 30), endedAt: d(11, 6, 50))
        let staleOfflinePlan = daytimePlan(createdAt: d(11, 14, 0), night: closedYesterday, nightKnown: true)
        let homeOffline = HomeModel.make(events: [firstStretch], plan: staleOfflinePlan, now: now, calendar: cal)
        let headlineOffline = try XCTUnwrap(homeOffline.headline(now: now, calendar: cal, plan: staleOfflinePlan))
        XCTAssertTrue(homeOffline.isNight)
        XCTAssertNil(homeOffline.openSleep)
        XCTAssertNil(
            HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: headlineOffline, home: homeOffline, plan: staleOfflinePlan, now: now),
            "closed yesterday plan.night must not satisfy nightStart fallback"
        )
    }

    // MARK: 5. Additional night-mode edge cases

    /// In night mode with no plan cached, a lingering statusLine is hidden.
    func testNilPlanInNightModeHidesStatusLine() throws {
        let now = d(11, 20, 15)
        let bedtime = sleep("bed-sleep", start: d(11, 20, 0))
        let home = HomeModel.make(events: [bedtime], plan: nil, now: now, calendar: cal)
        let headline = try XCTUnwrap(home.headline(now: now, calendar: cal, plan: nil))

        XCTAssertTrue(home.isNight)
        XCTAssertNil(HomeModel.statusDetail(statusLine: "Nap near 3:45", headline: headline, home: home, plan: nil, now: now))
    }

    /// When `HomeModel.headlineLine` returns nil in night mode (e.g., still asleep past `nightCloseAt` with no wake gradient),
    /// `AppStore.headlineLine` must not fall back to a stale daytime `statusLine`.
    func testAppStoreHeadlineFallbackHidesStaleDaytimeStatusLineAtNight() throws {
        let now = d(12, 6, 10)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let mock = MockAPIClient(clock: { now }, seed: false)
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)

        let stalePlan = daytimePlan(createdAt: d(11, 14, 0))
        store.applyPlanUpdate(PlanUpdate(plan: stalePlan, statusLine: "Nap near 3:45"))
        let bedtime = sleep("bed-sleep", start: d(11, 19, 30))
        let staleHome = HomeModel.make(events: [bedtime], plan: stalePlan, now: now, calendar: cal)

        XCTAssertTrue(staleHome.isNight)
        XCTAssertNil(staleHome.headlineLine(now: now, calendar: cal, plan: stalePlan))
        XCTAssertNil(
            store.headlineLine(staleHome, now: now),
            "stale daytime statusLine must not leak as the headline fallback in night mode"
        )

        // Once a plan created at/after nightStart arrives, its statusLine can still serve as the headline fallback.
        let freshPlan = nightPlan(createdAt: d(11, 19, 35), nightStartedAt: d(11, 19, 30))
        store.applyPlanUpdate(PlanUpdate(plan: freshPlan, statusLine: "Morning window is open."))
        let freshHome = HomeModel.make(events: [bedtime], plan: freshPlan, now: now, calendar: cal)
        XCTAssertTrue(freshHome.isNight)
        XCTAssertNil(freshHome.headlineLine(now: now, calendar: cal, plan: freshPlan))
        XCTAssertEqual(store.headlineLine(freshHome, now: now)?.text, "Morning window is open.")
    }
}
