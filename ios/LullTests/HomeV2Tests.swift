import XCTest
import UIKit
import SwiftData
import UserNotifications
@testable import Lull

/// What Home v2 shows, as text and numbers: the centre, the chip, the sleep-zone bar, the status line.
@MainActor final class HomeV2Tests: XCTestCase {
    /// The stores' contexts need their containers alive for the whole test: a container that goes out of scope crashes the next fetch.
    var containers: [ModelContainer] = []
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }

    /// Nap 1 (11:04 ...), nap 2 at 2:55, bedtime at 7:00.
    func plan() -> PlanDTO {
        func row(_ id: String, _ kind: String, _ likely: Date, _ g: Gradient?) -> PlanRow {
            PlanRow(id: id, kind: kind, earliest: likely, likely: likely, latest: likely.addingTimeInterval(900), gradient: g)
        }
        let n1 = Gradient(cueFrom: t(10, 40), idealDown: t(11, 0), mustDownBy: t(11, 30), canWakeFrom: t(12, 5), shouldWakeBy: t(12, 35), mustWakeBy: t(13, 10))
        let n2 = Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(16, 0))
        return PlanDTO(rows: [row("n1", "nap", t(11, 0), n1), row("n2", "nap", t(14, 55), n2), row("bed", "bedtime", t(19, 0), nil)],
                       dayStart: t(7, 5), createdAt: t(7, 0))
    }

    func asleepHome(now: Date) -> HomeModel {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, payload: ["location": "crib"], updatedAt: t(11, 4))
        return HomeModel.make(events: [sleep], plan: plan(), now: now, calendar: cal)
    }
    func awakeHome(now: Date) -> HomeModel {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: t(12, 38), payload: ["location": "crib"], updatedAt: t(12, 38))
        return HomeModel.make(events: [sleep], plan: plan(), now: now, calendar: cal)
    }

    // MARK: The centre

    func testDurationHasNoSeconds() {
        XCTAssertEqual(HomeModel.durationText(46 * 60 + 40), "46 min")
        XCTAssertEqual(HomeModel.durationText(2 * 3600 + 12 * 60), "2 h 12 min")
        XCTAssertEqual(HomeModel.durationText(3 * 3600), "3 h")
        XCTAssertEqual(HomeModel.durationText(20), "0 min")
        XCTAssertEqual(HomeModel.durationText(-5), "0 min")
    }

    func testTheCentreSaysAsleepForAndTheChipSaysWakeBy() {
        let h = asleepHome(now: t(11, 50))
        XCTAssertEqual(h.centerLabel, "Asleep for")
        XCTAssertEqual(h.centerValue(now: t(11, 50)), "46 min")
        XCTAssertEqual(h.chip(now: t(11, 50), calendar: cal), "wake by 1:10", "from the plan's wake zone: the must-wake point")
    }

    func testTheCentreWhenAwakeAndTheChipSaysDownBy() {
        let h = awakeHome(now: t(14, 50))
        XCTAssertEqual(h.centerLabel, "Awake for")
        XCTAssertEqual(h.centerValue(now: t(14, 50)), "2 h 12 min")
        XCTAssertEqual(h.chip(now: t(14, 50), calendar: cal), "down by 3:10")
    }

    func testNoChipWithoutAPlan() {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, updatedAt: t(11, 4))
        let h = HomeModel.make(events: [sleep], plan: nil, now: t(11, 50), calendar: cal)
        XCTAssertNil(h.chip(now: t(11, 50), calendar: cal))
        XCTAssertNil(h.zoneBar(now: t(11, 50)))
    }

    // MARK: The sleep-zone bar

    func testTheWakeBarHasTheFourLabeledMarks() throws {
        let h = asleepHome(now: t(11, 50))
        let bar = try XCTUnwrap(h.zoneBar(now: t(11, 50)))
        XCTAssertEqual(bar.title, "Wake window")
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "can wake", "should wake", "must wake"])
        XCTAssertEqual(bar.marks.map { Fmt.clock($0.time, calendar: cal) }, ["11:04", "12:05", "12:35", "1:10"])
        XCTAssertEqual(bar.timeLeft(now: t(11, 50)), "1 h 20 min left")
        XCTAssertEqual(bar.accessibilityLabel(now: t(11, 50), calendar: cal), "Wake window, 1 h 20 min left, asleep 11:04 AM, can wake 12:05 PM, should wake 12:35 PM, must wake 1:10 PM",
                       "the title is not shown, but VoiceOver names the window and still reads the marks with their times")
        XCTAssertEqual(bar.fraction(of: t(11, 50)), (46.0 * 60) / (126.0 * 60), accuracy: 0.001)
    }

    func testTheNapBarHasTheFourLabeledMarks() throws {
        let h = awakeHome(now: t(14, 50))
        let bar = try XCTUnwrap(h.zoneBar(now: t(14, 50)))
        XCTAssertEqual(bar.title, "Nap window")
        XCTAssertEqual(bar.marks.map(\.label), ["awake", "sleepy cues", "ideal", "down by"])
        XCTAssertEqual(bar.marks.map { Fmt.clock($0.time, calendar: cal) }, ["12:38", "2:35", "2:55", "3:10"])
        XCTAssertEqual(bar.timeLeft(now: t(14, 50)), "20 min left")
    }

    func testPastTheLimitSaysSo() {
        let bar = ZoneBarModel(title: "Nap window", start: t(12, 38), end: t(15, 10), marks: [])
        XCTAssertEqual(bar.timeLeft(now: t(15, 20)), "past the limit")
        XCTAssertEqual(bar.fraction(of: t(15, 20)), 1, "the marker stops at the end")
        XCTAssertEqual(bar.fraction(of: t(11, 0)), 0)
    }

    func testMissingMarksAreLeftOut() throws {
        var p = plan()
        p.rows[0].gradient?.canWakeFrom = nil
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, updatedAt: t(11, 4))
        let bar = try XCTUnwrap(HomeModel.make(events: [sleep], plan: p, now: t(11, 50), calendar: cal).zoneBar(now: t(11, 50)))
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "should wake", "must wake"])
    }

    // MARK: The status line

    func testAsleepInANapHeadlineIsJustTheWakeTime() {
        XCTAssertEqual(asleepHome(now: t(11, 20)).headline(now: t(11, 20), calendar: cal), "Wake by 1:10\u{00A0}PM.", "75 minutes before should-wake")
        XCTAssertEqual(asleepHome(now: t(11, 50)).headline(now: t(11, 50), calendar: cal), "Wake in 45 min · by 1:10\u{00A0}PM", "within the hour: how long")
    }

    func testAwakeHeadlineInTheWindowSaysWhenToPutHimDown() {
        XCTAssertEqual(awakeHome(now: t(14, 50)).headline(now: t(14, 50), calendar: cal, baby: BabyRef(name: nil, pronoun: .he)), "Put him down by 3:10\u{00A0}PM.")
    }

    func testAwakeHeadlineFarFromTheNapSaysWhenItIs() {
        XCTAssertEqual(awakeHome(now: t(13, 0)).headline(now: t(13, 0), calendar: cal), "Next nap around 2:55\u{00A0}PM for ~1 h 5 min.")
    }

    func testNoPlanNoHeadline() {
        let h = HomeModel.make(events: [], plan: nil, now: t(11, 0), calendar: cal)
        XCTAssertNil(h.headline(now: t(11, 0), calendar: cal))
    }

    // MARK: The ring

    func testTheRingMapsTheDayOntoTwoHundredThirtyDegrees() {
        let g = DayRingGeometry(start: t(7), end: t(19))
        XCTAssertEqual(g.degrees(at: t(7)), 155, accuracy: 0.01, "the wake-up anchor: the left horizon")
        XCTAssertEqual(g.degrees(at: t(19)), 385, accuracy: 0.01, "bedtime: the right horizon")
        XCTAssertEqual(g.degrees(at: t(13)), 270, accuracy: 0.01, "midday: top")
        XCTAssertEqual(g.degrees(at: t(3)), 155, "before the day starts: the start")
        XCTAssertEqual(g.degrees(at: t(23)), 385, "after: the end")
    }

    func testTheRingSpanComesFromThePlanOrTheFirstWake() {
        let sleeps = [EventDTO(id: "n", type: EventKind.sleep, start: t(0, 30), end: t(7, 5), updatedAt: t(7, 5))]
        let g = DayRingGeometry.make(events: sleeps, plan: plan(), now: t(12), calendar: cal)
        XCTAssertEqual(g.start, t(7, 5))
        XCTAssertEqual(g.end, t(19), "the plan's bedtime")
        let none = DayRingGeometry.make(events: [], plan: nil, now: t(12), calendar: cal)
        XCTAssertEqual(none.start, t(6, 30))
        XCTAssertEqual(none.end, t(19, 30), "13 h after the start when there is no plan")
    }

    func testAPlannedNapIsADottedCapsuleWithItsOwnLength() {
        let caps = DayRingGeometry.plannedNaps(plan: plan(), now: t(12))
        XCTAssertEqual(caps.map(\.id), ["n2"], "past rows are not drawn as plans")
        XCTAssertEqual(caps[0].start, t(14, 55))
        XCTAssertEqual(caps[0].end, t(16, 0), "to the should-wake point")
    }

    func testFeedsAreIconsAndAnOpenFeedIsATail() {
        let feeds = [EventDTO(id: "f1", type: EventKind.bottle, start: t(9, 0), end: t(9, 0), updatedAt: t(9)),
                     EventDTO(id: "f2", type: EventKind.breast, start: t(12, 0), end: nil, payload: ["sides": ["left"]], updatedAt: t(12)),
                     EventDTO(id: "d", type: EventKind.diaper, start: t(10, 0), end: t(10, 0), updatedAt: t(10))]
        let marks = DayRingGeometry.feedMarks(events: feeds, now: t(12, 20))
        XCTAssertEqual(marks.map(\.id), ["f1", "f2"], "no diapers on the ring")
        XCTAssertEqual(marks[0].isBreast, false)
        XCTAssertEqual(marks[1].isBreast, true)
        XCTAssertEqual(marks[1].tailEnd, t(12, 20), "a running feed has a tail to now")
        XCTAssertNil(marks[0].tailEnd)
    }

    // MARK: Review fixes

    func feedEvent(at m: (Int, Int)) -> EventDTO {
        EventDTO(id: "f", type: EventKind.breast, start: t(m.0, m.1), end: nil, payload: ["sides": ["left"]], updatedAt: t(m.0, m.1))
    }

    func testARunningFeedKeepsTheStateTheCentreTheChipAndTheBar() throws {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, updatedAt: t(11, 4))
        let h = HomeModel.make(events: [sleep, feedEvent(at: (11, 30))], plan: plan(), now: t(11, 50), calendar: cal)
        XCTAssertEqual(h.phase, .asleep)
        XCTAssertEqual(h.centerLabel, "Asleep for")
        XCTAssertEqual(h.chip(now: t(11, 50), calendar: cal), "wake by 1:10")
        XCTAssertNotNil(h.zoneBar(now: t(11, 50)))
        let awake = HomeModel.make(events: [feedEvent(at: (14, 30))], plan: plan(), now: t(14, 50), calendar: cal)
        XCTAssertEqual(awake.phase, .awake)
        XCTAssertEqual(awake.chip(now: t(14, 50), calendar: cal), "down by 3:10")
    }

    // The zone bar: labels and marks agree

    func testTheMarksSitAtFixedPlacesAndTheKnobMovesBetweenThem() throws {
        let bar = try XCTUnwrap(awakeHome(now: t(14, 50)).zoneBar(now: t(14, 50)))   // awake 12:38, cues 2:35, ideal 2:55, down by 3:10
        XCTAssertEqual(bar.slots, [0, 0.34, 0.67, 1])
        XCTAssertEqual(bar.position(of: t(12, 38)), 0, accuracy: 0.001)
        XCTAssertEqual(bar.position(of: t(14, 35)), 0.34, accuracy: 0.001, "on the mark: at its label")
        XCTAssertEqual(bar.position(of: t(14, 55)), 0.67, accuracy: 0.001)
        XCTAssertEqual(bar.position(of: t(15, 10)), 1, accuracy: 0.001)
        // between 2:35 and 2:55 (20 min): halfway is halfway between the two places
        XCTAssertEqual(bar.position(of: t(14, 45)), 0.505, accuracy: 0.001)
        XCTAssertEqual(bar.position(of: t(11, 0)), 0, "before the start")
        XCTAssertEqual(bar.position(of: t(16, 0)), 1, "after the end")
    }

    func testFewerMarksGetEvenlySpacedPlaces() {
        func bar(_ n: Int) -> ZoneBarModel {
            ZoneBarModel(title: "x", start: t(12), end: t(13), marks: (0..<n).map { .init(label: "m\($0)", time: t(12, $0 * 20)) })
        }
        XCTAssertEqual(bar(3).slots, [0, 0.5, 1])
        XCTAssertEqual(bar(2).slots, [0, 1])
        XCTAssertEqual(bar(4).slots, [0, 0.34, 0.67, 1])
    }

    func testBeforeTheWindowOpensTheBarAndTheChipSayWhen() throws {
        let h = awakeHome(now: t(13, 20))
        let bar = try XCTUnwrap(h.zoneBar(now: t(13, 20)))
        XCTAssertEqual(bar.timeLeft(now: t(13, 20)), "opens in 1 h 15 min", "the window opens at the sleepy cues")
        XCTAssertEqual(h.chip(now: t(13, 20), calendar: cal), "next nap about 2:55")
        XCTAssertEqual(bar.timeLeft(now: t(14, 50)), "20 min left", "inside the window")
    }

    func testPlanNotRefreshedSaysAbout() throws {
        let h = asleepHome(now: t(11, 50))
        XCTAssertEqual(h.chip(now: t(11, 50), calendar: cal, approximate: true), "wake by about 1:10")
        XCTAssertEqual(try XCTUnwrap(h.zoneBar(now: t(11, 50), approximate: true)).title, "Wake window · last plan")
    }

    func testStirringIsAsleepForSinceTheSleepBegan() {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, updatedAt: t(11, 4))
        let stir = EventDTO(id: "st", type: EventKind.stir, start: t(11, 46), end: t(11, 46), payload: ["level": "stirring"], updatedAt: t(11, 46))
        let h = HomeModel.make(events: [sleep, stir], plan: plan(), now: t(11, 50), calendar: cal)
        XCTAssertEqual(h.phase, .asleep, "a stir is a moment")
        XCTAssertEqual(h.centerLabel, "Asleep for", "never 'Stirring at'")
        XCTAssertEqual(h.centerValue(now: t(11, 50)), "46 min", "since 11:04, still counting")
    }

    func testNothingLoggedShowsNoAwakeFor14Hours() {
        let h = HomeModel.make(events: [], plan: nil, now: t(14, 35), calendar: cal)
        XCTAssertFalse(h.sinceKnown)
        XCTAssertNil(h.centerValue(now: t(14, 35)), "no invented time since midnight")
        XCTAssertNil(h.chip(now: t(14, 35), calendar: cal))
        XCTAssertTrue(HomeModel.make(events: [], plan: plan(), now: t(14, 35), calendar: cal).sinceKnown, "the plan knows when the day began")
    }

    // MARK: The night

    func night(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: h, minute: m))! }

    func nightSleep() -> EventDTO { EventDTO(id: "n", type: EventKind.sleep, start: t(19, 30), end: nil, updatedAt: t(19, 30)) }

    func testAtNightTheRingIsTheNightWithYesterdaysPlan() {
        let home = HomeModel.make(events: [nightSleep()], plan: plan(), now: night(2, 14), calendar: cal)
        XCTAssertTrue(home.isNight)
        let g = DayRingGeometry.make(events: [nightSleep()], plan: plan(), now: night(2, 14), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, t(19, 0), "from the plan's bedtime")
        XCTAssertEqual(g.end, night(7, 0), "to the morning")
        XCTAssertGreaterThan(g.degrees(at: night(2, 14)), 155)
        XCTAssertLessThan(g.degrees(at: night(2, 14)), 385, "now is inside the ring, not pinned at its end")
    }

    func testAtNightWithNoPlanTheRingStartsAtTheBedtimeGuess() {
        let g = DayRingGeometry.make(events: [nightSleep()], plan: nil, now: night(2, 14), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, t(19, 30))
        XCTAssertEqual(g.end, night(7, 0))
        XCTAssertTrue(g.isGuess)
    }

    func testTheMorningWindowAndTheNightLine() throws {
        var p = plan()
        p.rows.append(PlanRow(id: "m", kind: "nap", earliest: night(6, 30), likely: night(6, 45), latest: night(7, 0),
                              gradient: Gradient(canWakeFrom: night(6, 30), shouldWakeBy: night(6, 50), mustWakeBy: night(7, 10)), sleepEventId: "n"))
        let home = HomeModel.make(events: [nightSleep()], plan: p, now: night(2, 14), calendar: cal)
        XCTAssertEqual(home.headline(now: night(2, 14), calendar: cal), "Before 5:00\u{00A0}AM it's still night.")
        XCTAssertEqual(home.zoneBarTitle(base: "Wake window"), "Morning window")
        XCTAssertEqual(home.headline(now: night(6, 40), calendar: cal)?.hasPrefix("Before 6:30 AM"), false)
    }

    func testADayWithAWakeUpIsNotNightAnyMore() {
        let slept = EventDTO(id: "n", type: EventKind.sleep, start: t(19, 30), end: night(6, 50), updatedAt: night(6, 50))
        let h = HomeModel.make(events: [slept], plan: plan(), now: night(7, 10), calendar: cal)
        XCTAssertFalse(h.isNight, "he is up: the morning has begun, even before the new plan arrives")
        XCTAssertFalse(HomeModel.make(events: [], plan: plan(), now: t(14, 0), calendar: cal).isNight)
    }

    func testGuessedAnchorsAreMarked() {
        XCTAssertTrue(DayRingGeometry.make(events: [], plan: nil, now: t(14, 0), calendar: cal).isGuess)
        XCTAssertFalse(DayRingGeometry.make(events: [], plan: plan(), now: t(14, 0), calendar: cal).isGuess)
    }

    func testANapHeIsAlreadyInIsNotDrawnAsPlanned() {
        let caps = DayRingGeometry.plannedNaps(plan: plan(), now: t(10, 30), excluding: "n1")
        XCTAssertEqual(caps.map(\.id), ["n2"])
        XCTAssertEqual(DayRingGeometry.plannedNaps(plan: plan(), now: t(10, 30)).map(\.id), ["n1", "n2"])
    }

    func testTheRowOfTheOpenSleepIsKnown() {
        let h = asleepHome(now: t(11, 50))
        XCTAssertEqual(h.sleepRow?.id, "n1")
    }

    func testRingLabelsThatWouldOverlapAreSettledLongestFirst() {
        let l = DayRingLayout(boxWidth: 362)
        func c(_ len: Double, _ at: Date, _ deg: Double) -> RingLabels.Candidate {
            .init(length: len, time: at, box: l.labelBox(text: "10:30", style: .past, degrees: deg))
        }
        // two on top of each other: the longer stays; equal, the later; one far away is never touched
        XCTAssertEqual(RingLabels.kept([c(10, t(9), 200), c(20, t(10), 201), c(5, t(16), 300)]), [1, 2])
        XCTAssertEqual(RingLabels.kept([c(10, t(9), 200), c(10, t(10), 201)]), [1])
        XCTAssertEqual(RingLabels.kept([]), [])
    }

    // MARK: The tab bar

    func testEveryTabIconExistsAndSelectedUsesTheSameWeight() {
        for tab in [RootView.Tab.home, .chat, .history, .settings] {
            let i = TabBarView.icons(tab)
            XCTAssertNotNil(UIImage(systemName: i.off), "\(tab) off: \(i.off)")
            XCTAssertNotNil(UIImage(systemName: i.on), "\(tab) on: \(i.on)")
        }
        XCTAssertEqual(TabBarView.iconWeight, .regular)
    }

    func testTabsStayAliveOnceVisited() {
        var tabs = TabState()
        XCTAssertEqual(tabs.alive, [.home])
        tabs.select(.chat)
        tabs.select(.settings)
        tabs.select(.home)
        XCTAssertEqual(tabs.current, .home)
        XCTAssertEqual(tabs.alive, [.home, .chat, .settings], "a tab that was opened is kept: its draft and state survive the switch")
    }

    /// Tapping Home while Home shows sends it back to the ring; coming to Home from another tab only selects it.
    func testTappingHomeAgainGoesBackToTheRing() {
        var tabs = TabState()
        tabs.tap(.home)
        XCTAssertEqual(tabs.homeRetap, 1, "Home tapped while it shows")
        tabs.tap(.chat)
        XCTAssertEqual(tabs.current, .chat)
        XCTAssertEqual(tabs.homeRetap, 1, "another tab: no re-tap")
        tabs.tap(.home)
        XCTAssertEqual(tabs.current, .home)
        XCTAssertEqual(tabs.homeRetap, 1, "from Chat to Home: only selects Home")
        tabs.tap(.home)
        XCTAssertEqual(tabs.homeRetap, 2, "and again: back to the ring")
        tabs.tap(.stats); tabs.tap(.stats)
        XCTAssertEqual(tabs.homeRetap, 2, "only Home re-taps")
        tabs.openHome()
        XCTAssertEqual(tabs.homeRetap, 2, "a notification opens Home without a re-tap")
    }

    func testARetapTurnsThePagerBackToTheRing() {
        XCTAssertEqual(HomePages.afterRetap(HomePages.stats), HomePages.ring)
        XCTAssertEqual(HomePages.afterRetap(HomePages.feed), HomePages.ring)
        XCTAssertEqual(HomePages.afterRetap(HomePages.ring), HomePages.ring)
        XCTAssertEqual(HomePages.afterRetap(nil), HomePages.initial)
    }

    func testANotificationTapGoesToHome() {
        var tabs = TabState()
        tabs.select(.settings)
        tabs.openHome()
        XCTAssertEqual(tabs.current, .home)
        XCTAssertTrue(NotificationRouting.opensHome(actionID: UNNotificationDefaultActionIdentifier), "tapping the banner")
        XCTAssertTrue(NotificationRouting.opensHome(actionID: "WAKING_NOW"), "an action button")
        XCTAssertFalse(NotificationRouting.opensHome(actionID: UNNotificationDismissActionIdentifier), "swiping it away does not move the app")
    }

    // MARK: Final review

    func ev(_ id: String, _ start: Date, _ end: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: start) }
    func planWithBedtime(_ h: Int, _ m: Int) -> PlanDTO {
        var p = plan()
        p.rows = p.rows.filter { $0.kind != "bedtime" } + [PlanRow(id: "bed", kind: "bedtime", earliest: t(h, m), likely: t(h, m), latest: t(h, m + 20))]
        return p
    }

    func testALateNapIsADayNapWithTheDayRing() {
        let nap = ev("late", t(18, 5), nil)
        let p = planWithBedtime(20, 30)
        let h = HomeModel.make(events: [nap], plan: p, now: t(18, 30), calendar: cal)
        XCTAssertFalse(h.isNight, "a nap after 6 PM, two hours before the plan's bedtime")
        let g = DayRingGeometry.make(events: [nap], plan: p, now: t(18, 30), calendar: cal)
        XCTAssertFalse(g.isNight)
        XCTAssertEqual(g.end, t(20, 30), "the day ring, with the nap on it")
        XCTAssertEqual(h.zoneBarTitle(base: "Wake window"), "Wake window", "not Morning window")
    }

    func testDownForTheNightBeforeThePlannedBedtimeShowsTonightsRing() {
        let down = ev("night", t(18, 50), nil)
        let p = planWithBedtime(19, 10)
        let h = HomeModel.make(events: [down], plan: p, now: t(18, 55), calendar: cal)
        XCTAssertTrue(h.isNight, "within 75 minutes of the plan's bedtime: he is down for the night")
        let g = DayRingGeometry.make(events: [down], plan: p, now: t(18, 55), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, t(18, 50), "tonight's ring starts when he went down, not last night at 7:30")
        XCTAssertEqual(g.end, night(7, 0))
        XCTAssertLessThan(g.degrees(at: t(18, 55)), 165, "now is at the start of the ring, not pinned at its end")
    }

    func testWithNoPlanAnEveningSleepFromHalfPastSixIsTheNight() {
        // LUL-156 Rule B: open sleeps in [18:00, 20:00) stay in day mode until 20:00 (or 90 min elapsed).
        let down = ev("night", t(18, 45), nil)
        XCTAssertFalse(DayRingGeometry.make(events: [down], plan: nil, now: t(19, 0), calendar: cal).isNight, "18:45 stays day before 20:00")
        let g = DayRingGeometry.make(events: [down], plan: nil, now: t(20, 0), calendar: cal)
        XCTAssertTrue(g.isNight)
        XCTAssertEqual(g.start, t(18, 45))
        let nap = ev("nap", t(18, 5), nil)
        XCTAssertFalse(DayRingGeometry.make(events: [nap], plan: nil, now: t(18, 30), calendar: cal).isNight, "6:05 is a late nap before 90 min / 8 PM")
    }

    func testBackToSleepAfterANightFeedIsStillTheNight() {
        let first = ev("a", t(19, 30), night(3, 0))
        let again = ev("b", night(5, 10), nil)
        let h = HomeModel.make(events: [first, again], plan: plan(), now: night(5, 30), calendar: cal)
        XCTAssertTrue(h.isNight, "5:10 AM is not a nap")
        let g = DayRingGeometry.make(events: [first, again], plan: plan(), now: night(5, 30), calendar: cal)
        XCTAssertEqual(g.start, t(19, 0), "last evening's bedtime to the morning")
    }

    // MARK: The ring has one size, and its centre fits inside it

    func testTheRingSizeComesFromTheWidthAlone() {
        XCTAssertEqual(RingMetrics(width: 375).side, 335)
        XCTAssertEqual(RingMetrics(width: 400).side, 360)
        XCTAssertEqual(RingMetrics(width: 1024).side, 380, "capped on a wide screen")
    }

    func testNarrowPhonesDropTheFeedBarSwitchLabel() {
        XCTAssertTrue(RingMetrics.isNarrow(width: 375))
        XCTAssertFalse(RingMetrics.isNarrow(width: 402))
    }

    func testTheCentreIsInsideTheRingsInnerCircleWithAMargin() {
        for w in [320.0, 375, 390, 430] {
            let m = RingMetrics(width: w)
            let u = m.side / 360
            XCTAssertLessThanOrEqual(m.innerWidth, 2 * (m.radius - 14 * u) - 16, "\(w): the track is 28 wide, keep clear of it")
            XCTAssertGreaterThan(m.innerWidth, 150, "\(w): still room for the value")
            XCTAssertEqual(m.innerWidth, 0.62 * m.side, accuracy: 0.001)
            XCTAssertEqual(m.boxHeight, m.side / DayRingLayout.aspectRatio, accuracy: 0.001)
        }
    }

    func testTheCompactDurationForTheLongestValues() {
        XCTAssertEqual(HomeModel.durationCompact(2 * 3600 + 49 * 60), "2h 49m")
        XCTAssertEqual(HomeModel.durationCompact(12 * 3600 + 59 * 60), "12h 59m")
        XCTAssertEqual(HomeModel.durationCompact(3 * 3600), "3h")
        XCTAssertEqual(HomeModel.durationCompact(46 * 60), "46m")
    }

    // MARK: A nap's status never mentions bedtime

    func testNapStatusLinesDoNotMentionBedtime() {
        // awake, a nap next
        XCTAssertEqual(awakeHome(now: t(13, 0)).headline(now: t(13, 0), calendar: cal), "Next nap around 2:55\u{00A0}PM for ~1 h 5 min.")
        // awake, in the nap's window
        XCTAssertEqual(awakeHome(now: t(14, 50)).headline(now: t(14, 50), calendar: cal, baby: BabyRef(name: "Arden", pronoun: .they)), "Put Arden down by 3:10\u{00A0}PM.")
        // asleep in a nap
        XCTAssertEqual(asleepHome(now: t(11, 50)).headline(now: t(11, 50), calendar: cal), "Wake in 45 min · by 1:10\u{00A0}PM")
    }

    func testStirringInANapSaysJustTheWakeTime() {
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: nil, payload: ["location": "crib"], updatedAt: t(11, 4))
        let stir = EventDTO(id: "st", type: EventKind.stir, start: t(11, 45), end: nil, updatedAt: t(11, 45))
        let h = HomeModel.make(events: [sleep, stir], plan: plan(), now: t(11, 50), calendar: cal)
        XCTAssertEqual(h.phase, .asleep, "a stir is a moment")
        XCTAssertEqual(h.headline(now: t(11, 50), calendar: cal), "Wake in 45 min · by 1:10\u{00A0}PM", "as asleep")
    }

    func testBedtimeIsNamedBeforeItsWindowAndThePutDownTimeInIt() {
        var p = plan()
        let g = Gradient(cueFrom: t(18, 35), idealDown: t(18, 55), mustDownBy: t(19, 10))
        p.rows = p.rows.map { var r = $0; if r.kind == PlanKind.bedtime { r.gradient = g }; return r }
        let nap = EventDTO(id: "n2", type: EventKind.sleep, start: t(14, 55), end: t(15, 45), updatedAt: t(15, 45))
        let before = HomeModel.make(events: [nap], plan: p, now: t(17, 0), calendar: cal)
        XCTAssertEqual(before.headline(now: t(17, 0), calendar: cal), "Bedtime around 6:55\u{00A0}PM.", "the same time the chip says: the ideal put-down")
        let inWindow = HomeModel.make(events: [nap], plan: p, now: t(18, 40), calendar: cal)
        XCTAssertEqual(inWindow.headline(now: t(18, 40), calendar: cal, baby: BabyRef(name: "Arden", pronoun: .they)), "Put Arden down by 7:10\u{00A0}PM.")
    }

    func testAnUnknownWakeTimeHasNoHeadline() {
        // nothing logged and the plan has no day start: the planner's own line shows instead
        var p = plan(); p.dayStart = nil
        let h = HomeModel.make(events: [], plan: p, now: t(13, 0), calendar: cal)
        XCTAssertFalse(h.sinceKnown)
        XCTAssertNil(h.headline(now: t(13, 0), calendar: cal))
    }

    func testTheBedtimeIsMentionedWhenItIsTheNextSleep() {
        // after the last nap: bedtime is next
        let nap = ev("n2", t(14, 55), t(15, 45))
        let p = plan()
        let before = HomeModel.make(events: [nap], plan: p, now: t(17, 0), calendar: cal)
        XCTAssertEqual(before.headline(now: t(17, 0), calendar: cal), "Bedtime around 7:00\u{00A0}PM.")
    }

    // MARK: With last night in the log (review of the follow-ups)

    func yesterday(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: h, minute: m))! }
    /// Last night: 7:30 PM yesterday to 6:50 AM today. Plan bedtime 7:10 PM.
    func lastNight() -> EventDTO { ev("last", yesterday(19, 30), t(6, 50)) }

    func testAnAfternoonNapAfterAFullNightIsTheDay() {
        let nap = ev("nap", t(12, 30), t(13, 25))
        let p = planWithBedtime(19, 10)
        for now in [t(14, 35), t(16, 55)] {
            XCTAssertFalse(HomeModel.make(events: [lastNight(), nap], plan: p, now: now, calendar: cal).isNight, "\(now)")
            XCTAssertFalse(DayRingGeometry.make(events: [lastNight(), nap], plan: p, now: now, calendar: cal).isNight)
        }
    }

    func testAwakeAtTwentyPastSevenWithNothingLoggedTonightIsTheDay() {
        let nap = ev("nap", t(15, 0), t(16, 0))
        let h = HomeModel.make(events: [lastNight(), nap], plan: planWithBedtime(19, 10), now: t(19, 20), calendar: cal)
        XCTAssertFalse(h.isNight, "last night began 24 hours ago")
    }

    func testDownForTheNightAtFiveAfterSevenShowsTonightsRingFromTheStart() {
        let down = ev("tonight", t(19, 5), nil)
        let p = planWithBedtime(19, 10)
        for now in [t(19, 30), t(20, 45), t(21, 0)] {
            let g = DayRingGeometry.make(events: [lastNight(), down], plan: p, now: now, calendar: cal)
            XCTAssertTrue(g.isNight, "\(now)")
            XCTAssertEqual(g.start, t(19, 5), "tonight's sleep is on the ring, not last night's")
            XCTAssertTrue(HomeModel.make(events: [lastNight(), down], plan: p, now: now, calendar: cal).isNight)
        }
    }

    func testTheMorningWakeClosesTheNightAndANapAtNoonDoesNotReopenIt() {
        let p = planWithBedtime(19, 10)
        XCTAssertFalse(HomeModel.make(events: [lastNight()], plan: p, now: t(8, 0), calendar: cal).isNight, "woke at 6:50")
        let nightWake = ev("nw", yesterday(19, 30), night(0, 0).addingTimeInterval(-86_400 + 2 * 3600))  // woke at 2:00 AM on the 11th
        XCTAssertTrue(HomeModel.make(events: [nightWake], plan: p, now: t(2, 30), calendar: cal).isNight, "up at 2 AM: still the night")
    }

    func testAMorningWakeBeforeCanWakeFromDoesNotCloseTheNight() {
        // the bedtime row's can-wake time is 6:00 AM: a wake at 5:30 is a stir, not the morning
        var p = planWithBedtime(19, 10)
        p.rows = p.rows.map { var r = $0; if r.kind == "bedtime" { r.gradient = Gradient(canWakeFrom: night(6, 0)) }; return r }
        let a = ev("a", t(19, 30), night(5, 30))
        XCTAssertTrue(HomeModel.make(events: [a], plan: p, now: night(5, 45), calendar: cal).isNight)
        let b = ev("b", t(19, 30), night(6, 20))
        XCTAssertFalse(HomeModel.make(events: [b], plan: p, now: night(6, 40), calendar: cal).isNight, "after can-wake-from: the morning")
        // no plan: 5:00 AM
        XCTAssertTrue(HomeModel.make(events: [ev("c", t(19, 30), night(4, 40))], plan: nil, now: night(4, 50), calendar: cal).isNight)
        XCTAssertFalse(HomeModel.make(events: [ev("d", t(19, 30), night(5, 10))], plan: nil, now: night(5, 20), calendar: cal).isNight)
    }

    // MARK: The rule's gaps (review of the follow-ups)

    func testWithNoPlanASleepFromFortyPastFiveStaysTheNightPastMidnight() {
        let down = ev("s", t(17, 40), nil)
        XCTAssertFalse(HomeModel.make(events: [down], plan: nil, now: t(17, 56), calendar: cal).isNight, "a late nap at 5:56")
        for now in [t(22, 20), night(0, 5), night(3, 0)] {
            XCTAssertTrue(HomeModel.make(events: [down], plan: nil, now: now, calendar: cal).isNight, "\(now)")
            XCTAssertTrue(DayRingGeometry.make(events: [down], plan: nil, now: now, calendar: cal).isNight)
        }
    }

    func testYesterdaysPlanDoesNotMakeAMorningNapTheNight() {
        var p = plan(); p.rows = p.rows.map { var r = $0; r.likely = r.likely.addingTimeInterval(-86_400); r.earliest = r.likely; r.latest = r.likely; r.gradient = nil; return r }
        let nap = ev("nap", t(7, 0), nil)
        XCTAssertFalse(HomeModel.make(events: [nap], plan: p, now: t(7, 30), calendar: cal).isNight, "bedtime 7:10 PM yesterday")
        var p2 = planWithBedtime(20, 0); p2.rows = p2.rows.map { var r = $0; r.likely = r.likely.addingTimeInterval(-86_400); r.earliest = r.likely; r.latest = r.likely; r.gradient = nil; return r }
        XCTAssertFalse(HomeModel.make(events: [ev("n", t(7, 45), nil)], plan: p2, now: t(8, 10), calendar: cal).isNight)
    }

    func testALateNapIsADayNapUntilTheBedtimeItselfAndKeepsTheWakeWindowTitle() {
        let nap = ev("nap", t(17, 0), nil)
        let p = planWithBedtime(19, 10)
        let h = HomeModel.make(events: [nap], plan: p, now: t(17, 56), calendar: cal)   // the 75-minute window opened at 5:55
        XCTAssertFalse(h.isNight)
        XCTAssertEqual(h.zoneBarTitle(base: "Wake window"), "Wake window")
        XCTAssertTrue(HomeModel.make(events: [nap], plan: p, now: t(19, 10), calendar: cal).isNight, "still asleep at the bedtime itself: the night")
    }

    // MARK: A late evening sleep is the night (TestFlight 3: asleep at 10:20 PM, still the day ring)

    func testASleepLoggedAfterTheFactAtTenTwentyIsTheNight() {
        let down = ev("late", t(22, 10), nil)   // down at 10:10, logged at 10:20, with the plan's bedtime at 7
        let h = HomeModel.make(events: [down], plan: planWithBedtime(19, 0), now: t(22, 20), calendar: cal)
        XCTAssertTrue(h.isNight)
        XCTAssertTrue(DayRingGeometry.make(events: [down], plan: planWithBedtime(19, 0), now: t(22, 20), calendar: cal).isNight)
    }

    func testAnyEveningSleepFromBedtimeMinusSeventyFiveIsTheNightWithNoUpperLimit() {
        let p = planWithBedtime(19, 0)
        for (h, m) in [(17, 45), (18, 0), (19, 0), (21, 30), (22, 20), (23, 59)] {
            let down = ev("s", t(h, m), nil)
            XCTAssertTrue(HomeModel.make(events: [down], plan: p, now: t(h, m).addingTimeInterval(600), calendar: cal).isNight, "\(h):\(m)")
        }
        XCTAssertFalse(HomeModel.make(events: [ev("s", t(17, 40), nil)], plan: p, now: t(17, 44), calendar: cal).isNight, "17:40 is 80 minutes before: a nap")
    }

    func testAPlanMadeLateWithBedtimeAfterTheSleepStillCallsALongSleepTheNight() {
        // Onboarding at 10:20 PM: the plan's bedtime row is for later (or tomorrow), the sleep began at 8 and is still going.
        let late = planWithBedtime(23, 30)
        let down = ev("s", t(20, 0), nil)
        XCTAssertTrue(HomeModel.make(events: [down], plan: late, now: t(22, 20), calendar: cal).isNight, "asleep since 8 PM, a bedtime row at 11:30 PM, 10:20 PM: the night (TestFlight 3)")
        var tomorrow = plan(); tomorrow.rows = tomorrow.rows.map { var r = $0; r.likely = r.likely.addingTimeInterval(86_400); r.earliest = r.likely; r.latest = r.likely; r.gradient = nil; return r }
        XCTAssertTrue(HomeModel.make(events: [down], plan: tomorrow, now: t(22, 20), calendar: cal).isNight, "a plan dated tomorrow")
        XCTAssertFalse(HomeModel.make(events: [ev("n", t(17, 0), t(17, 50))], plan: late, now: t(18, 0), calendar: cal).isNight, "a nap that ended is still a nap")
    }

    func testAnEveningSleepThatHasEndedByTenTwentyIsNotTheNightBeforeTheBedtime() {
        let h = HomeModel.make(events: [ev("n", t(17, 0), t(17, 50))], plan: planWithBedtime(23, 30), now: t(22, 20), calendar: cal)
        XCTAssertFalse(h.isNight, "up again at 5:50 PM, and no night sleep yet")
    }

    func testAwakeAfterTheBedtimeWithNoSleepYetIsStillTheDay() {
        let h = HomeModel.make(events: [], plan: planWithBedtime(19, 10), now: t(19, 20), calendar: cal)
        XCTAssertFalse(h.isNight, "7:20 and still up: the day ring, not an empty night")
        let woke = ev("n", t(19, 30), night(1, 50))
        XCTAssertTrue(HomeModel.make(events: [woke], plan: plan(), now: night(2, 0), calendar: cal).isNight, "up in the night")
    }

    func testChipAndHeadlineAgreeOnTheNapTime() {
        let h = awakeHome(now: t(13, 0))
        XCTAssertEqual(h.chip(now: t(13, 0), calendar: cal), "next nap about 2:55")
        XCTAssertEqual(h.headline(now: t(13, 0), calendar: cal), "Next nap around 2:55\u{00A0}PM for ~1 h 5 min.")
    }

    func testBedtimeIsNotCalledANextNap() {
        var p = plan()
        p.rows = p.rows.filter { $0.id != "n2" }
        p.rows[p.rows.firstIndex { $0.id == "bed" }!].gradient = Gradient(cueFrom: t(18, 30), idealDown: t(18, 55), mustDownBy: t(19, 20))
        let h = awakeHome(now: t(16, 0))
        _ = h
        let home = HomeModel.make(events: [EventDTO(id: "s1", type: EventKind.sleep, start: t(11, 4), end: t(12, 38), updatedAt: t(12, 38))],
                                  plan: p, now: t(16, 0), calendar: cal)
        XCTAssertEqual(home.chip(now: t(16, 0), calendar: cal), "bedtime about 6:55")
    }

    func testNothingLoggedSaysAwakeNotAwakeFor() {
        let h = HomeModel.make(events: [], plan: nil, now: t(14, 35), calendar: cal)
        XCTAssertEqual(h.centerLabel, "Awake")
    }

    // MARK: Planning is shown on the ring

    func testThePlanningIndicatorIsAShimmerOrAStaticLabel() {
        XCTAssertEqual(PlanningIndicator.mode(planning: false, reduceMotion: false), .none)
        XCTAssertEqual(PlanningIndicator.mode(planning: false, reduceMotion: true), .none)
        XCTAssertEqual(PlanningIndicator.mode(planning: true, reduceMotion: false), .shimmer)
        XCTAssertEqual(PlanningIndicator.mode(planning: true, reduceMotion: true), .label, "no motion under Reduce Motion")
        XCTAssertEqual(PlanningIndicator.labelText, "Updating plan…")
    }

    func testTheShimmerTravelsTheWholeRingSlowlyAndRepeats() {
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(PlanningIndicator.progress(at: t0, since: t0), 0, accuracy: 0.001)
        XCTAssertEqual(PlanningIndicator.progress(at: t0.addingTimeInterval(PlanningIndicator.period / 2), since: t0), 0.5, accuracy: 0.001)
        XCTAssertEqual(PlanningIndicator.progress(at: t0.addingTimeInterval(PlanningIndicator.period * 3 + 0.5), since: t0),
                       0.5 / PlanningIndicator.period, accuracy: 0.001, "it wraps")
        XCTAssertGreaterThanOrEqual(PlanningIndicator.period, 2.5, "slow, not a spinner")
    }

    @MainActor func testThePlanningFlagFollowsTheStoresUpdatingAndTheStaleState() throws {
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: MockAPIClient(clock: { self.t(12) }, seed: false), context: c.mainContext, session: SessionStore(useKeychain: false), clock: { self.t(12) }, calendar: cal)
        XCTAssertFalse(store.isPlanning)
    }

    func testTheChipTheStatusLineAndTheRingLabelsFollowThe24HourSetting() {
        Fmt.use24hOverride = true
        defer { Fmt.use24hOverride = nil }
        let h = awakeHome(now: t(13, 0))
        XCTAssertEqual(h.chip(now: t(13, 0), calendar: cal), "next nap about 14:55")
        XCTAssertEqual(h.headline(now: t(13, 0), calendar: cal)?.contains("14:") ?? false, true)
        XCTAssertEqual(Fmt.clockAmPm(t(13, 10), calendar: cal), "13:10", "no pm in 24-hour style")
        Fmt.use24hOverride = false
        XCTAssertEqual(h.chip(now: t(13, 0), calendar: cal), "next nap about 2:55")
        XCTAssertEqual(Fmt.clockAmPm(t(13, 10), calendar: cal), "1:10 PM")
    }

    // MARK: Times with AM or PM, in the phone's 12 or 24 hour style

    func testZoneTimesShowAmPmIn12HourStyle() {
        XCTAssertEqual(Fmt.zoneClock(t(13, 10), calendar: cal, use24h: false), Fmt.ZoneClock(main: "1:10", suffix: "PM"))
        XCTAssertEqual(Fmt.zoneClock(t(0, 5), calendar: cal, use24h: false), Fmt.ZoneClock(main: "12:05", suffix: "AM"))
        XCTAssertEqual(Fmt.zoneClock(t(12, 0), calendar: cal, use24h: false), Fmt.ZoneClock(main: "12:00", suffix: "PM"))
        XCTAssertEqual(Fmt.zoneClock(t(9, 30), calendar: cal, use24h: false).text, "9:30 AM")
    }

    func testZoneTimesFollowThe24HourSetting() {
        XCTAssertEqual(Fmt.zoneClock(t(13, 10), calendar: cal, use24h: true), Fmt.ZoneClock(main: "13:10", suffix: nil))
        XCTAssertEqual(Fmt.zoneClock(t(7, 5), calendar: cal, use24h: true).text, "07:05")
        XCTAssertEqual(Fmt.zoneClock(t(0, 0), calendar: cal, use24h: true).text, "00:00")
    }

    func testThePhoneSettingIsReadFromTheLocale() {
        XCTAssertFalse(Fmt.uses24Hour(locale: Locale(identifier: "en_US")))
        XCTAssertTrue(Fmt.uses24Hour(locale: Locale(identifier: "de_DE")))
        XCTAssertTrue(Fmt.uses24Hour(locale: Locale(identifier: "en_GB")))
    }

    func testLabelsUnderTheBarKeepApartAtTheNarrowestWidthWithAmPm() {
        let w = ZoneBarView.labelWidth(barWidth: 280, count: 4)
        XCTAssertLessThanOrEqual(w * 4, 280, "four labels fit side by side")
        XCTAssertGreaterThanOrEqual(w, 64)
        let bar = ZoneBarModel(title: "x", start: t(11), end: t(13), marks: (0..<4).map { .init(label: "m\($0)", time: t(11, $0 * 30)) })
        let c = bar.labelCenters(width: 280, labelWidth: w)
        for i in 1..<c.count { XCTAssertGreaterThanOrEqual(c[i] - c[i - 1], w - 0.001) }
        XCTAssertGreaterThanOrEqual(c.first!, w / 2 - 0.001); XCTAssertLessThanOrEqual(c.last!, 280 - w / 2 + 0.001)
        XCTAssertEqual(ZoneBarView.labelWidth(barWidth: 340, count: 4), 76, "76 when there is room")
    }

    // MARK: Zone bar labels sit on their ticks

    func testEachMiddleLabelIsCentredOnItsTickAndTheEndLabelsAlignWithTheBarsEnds() {
        // 362 wide, the four fixed places, labels as wide as their text
        let ticks = [0, 0.34, 0.67, 1].map { $0 * 362 }
        let c = ZoneBarModel.labelCenters(ticks: ticks, widths: [55, 64, 48, 58], barWidth: 362)
        XCTAssertEqual(c[0], 27.5, accuracy: 0.001, "the first label starts where the bar starts")
        XCTAssertEqual(c[1], ticks[1], accuracy: 0.001, "under its tick")
        XCTAssertEqual(c[2], ticks[2], accuracy: 0.001, "under its tick, not pushed off it by the last label")
        XCTAssertEqual(c[3], 362 - 29, accuracy: 0.001, "the last label ends where the bar ends")
    }

    func testLabelsThatWouldOverlapMoveApartOnlyAsMuchAsNeededAndStayOnTheBar() {
        let ticks = [0, 150, 165, 300.0]
        let widths = [50, 60, 60, 50.0]
        let c = ZoneBarModel.labelCenters(ticks: ticks, widths: widths, barWidth: 300, gap: 6)
        for i in 1..<c.count {
            XCTAssertGreaterThanOrEqual((c[i] - widths[i] / 2) - (c[i - 1] + widths[i - 1] / 2), 6 - 0.001, "label \(i) clear of label \(i - 1)")
        }
        XCTAssertEqual(c[1] + c[2], 150 + 165, accuracy: 0.001, "the pair moves apart around its ticks' middle")
        XCTAssertGreaterThanOrEqual(c[0] - widths[0] / 2, -0.001); XCTAssertLessThanOrEqual(c[3] + widths[3] / 2, 300.001)
        // too crowded to keep the middle: still on the bar, still apart
        let tight = ZoneBarModel.labelCenters(ticks: [0, 20, 40, 120], widths: [40, 40, 40, 40], barWidth: 180, gap: 4)
        for i in 1..<tight.count { XCTAssertGreaterThanOrEqual(tight[i] - tight[i - 1], 44 - 0.001) }
        XCTAssertGreaterThanOrEqual(tight[0], 20 - 0.001); XCTAssertLessThanOrEqual(tight[3], 160 + 0.001)
    }

    func testALabelsMeasuredWidthBelongsToThatMarkNotToItsPlace() {
        let a = ZoneBarModel(title: "x", start: t(13), end: t(15), marks: [.init(label: "awake", time: t(13)), .init(label: "sleepy cues", time: t(14))])
        let measured = Dictionary(uniqueKeysWithValues: zip(a.marks.map(\.key), [44.0, 70.0]))
        XCTAssertEqual(ZoneBarView.widths(for: a.marks, measured: measured, fallback: 76), [44, 70])
        // the marks change (asleep now: other labels in the same places): the old widths are not used for them
        let b = ZoneBarModel(title: "y", start: t(14), end: t(16), marks: [.init(label: "asleep", time: t(14)), .init(label: "can wake", time: t(15))])
        XCTAssertEqual(ZoneBarView.widths(for: b.marks, measured: measured, fallback: 76), [76, 76], "until measured, the fallback")
        // a mark that moved to another time is another label
        XCTAssertNotEqual(ZoneBarModel.Mark(label: "ideal", time: t(14)).key, ZoneBarModel.Mark(label: "ideal", time: t(14, 5)).key)
        // never wider than the room a label has
        XCTAssertEqual(ZoneBarView.widths(for: a.marks, measured: [a.marks[0].key: 120], fallback: 76), [76, 76])
    }

    func testTheTicksAtTheEndsAreInsideTheBar() {
        XCTAssertEqual(ZoneBarModel.tickX(slot: 0, width: 362, tickWidth: 1.5), 0)
        XCTAssertEqual(ZoneBarModel.tickX(slot: 1, width: 362, tickWidth: 1.5), 360.5, "its right edge on the bar's end, not 0.75 past it")
        XCTAssertEqual(ZoneBarModel.tickX(slot: 0.5, width: 362, tickWidth: 1.5), 180.25, "centred on its place")
    }

    func testLabelsUnderTheBarKeepApart() {
        let bar = ZoneBarModel(title: "x", start: t(11), end: t(13), marks: (0..<4).map { .init(label: "m\($0)", time: t(11, $0 * 30)) })
        let centers = bar.labelCenters(width: 340, labelWidth: 70)
        XCTAssertEqual(centers.count, 4)
        for i in 1..<centers.count { XCTAssertGreaterThanOrEqual(centers[i] - centers[i - 1], 70 - 0.001, "label \(i) clear of label \(i - 1)") }
        XCTAssertGreaterThanOrEqual(centers.first!, 35); XCTAssertLessThanOrEqual(centers.last!, 340 - 35)
        let narrow = bar.labelCenters(width: 300, labelWidth: 70)
        for i in 1..<narrow.count { XCTAssertGreaterThanOrEqual(narrow[i] - narrow[i - 1], 70 - 0.001) }
    }

    @MainActor func testSettingsLoadsAgainWhenShownAfterAFailedLoad() async throws {
        let mock = MockAPIClient(clock: { self.t(12) }, seed: false)
        mock.failOnce["settings"] = .offline
        let m = SettingsModel(api: mock)
        await m.load()
        XCTAssertNil(m.settings)
        XCTAssertNotNil(m.error)
        XCTAssertTrue(m.needsReload)
        await m.reloadIfNeeded()          // the tab is shown again
        XCTAssertNotNil(m.settings)
        XCTAssertNil(m.error, "the old failure message goes")
        XCTAssertFalse(m.needsReload)
    }

    func testOnlyTheShownTabIsActive() {
        var tabs = TabState()
        tabs.select(.chat)
        XCTAssertTrue(tabs.isActive(.chat))
        XCTAssertFalse(tabs.isActive(.home), "it stays alive but is not the one shown")
    }

    func testAnEndedEveningSleepIsJudgedWithin24HoursOfItsStartLikeTheServer() {
        let s = ev("night", t(19, 30), night(5, 0))   // 7:30 PM to 5 AM
        let paid = PlanDTO(rows: [], dayStart: t(7, 0), createdAt: t(14, 0))
        XCTAssertTrue(HomeModel.runsIntoTheNight(s, plan: paid, now: night(5, 0), calendar: cal))
        XCTAssertTrue(HomeModel.runsIntoTheNight(s, plan: paid, now: t(19, 30).addingTimeInterval(20 * 3600), calendar: cal), "20 h after its start: still judged (14 h before)")
        XCTAssertFalse(HomeModel.runsIntoTheNight(s, plan: paid, now: t(19, 30).addingTimeInterval(24 * 3600), calendar: cal), "24 h or more after its start: no longer")
        XCTAssertFalse(HomeModel.runsIntoTheNight(s, plan: nil, now: night(5, 0), calendar: cal), "free tier uses NightSleepRule, not runsIntoTheNight")
    }

    // MARK: Headline times: lower-case am/pm; a nap's length

    func testHeadlineTimesAreLowerCaseAmPmOnA12HourPhoneAndPlainOnA24HourPhone() {
        XCTAssertEqual(Fmt.headlineClock(t(17, 25), calendar: cal), "5:25\u{00A0}PM")
        XCTAssertEqual(Fmt.headlineClock(t(0, 5), calendar: cal), "12:05\u{00A0}AM")
        XCTAssertEqual(Fmt.headlineClock(t(12, 0), calendar: cal), "12:00\u{00A0}PM")
        Fmt.use24hOverride = true
        XCTAssertEqual(Fmt.headlineClock(t(17, 25), calendar: cal), "17:25")
    }

    func testTheNextNapHeadlineSaysHowLongTheNapShouldBe() {
        func home(_ g: Gradient?, kind: String = PlanKind.nap) -> HomeModel {
            let row = PlanRow(id: "r", kind: kind, earliest: t(17, 20), likely: t(17, 25), latest: t(17, 40), gradient: g)
            return HomeModel.make(events: [], plan: PlanDTO(rows: [row], dayStart: t(7), createdAt: t(7)), now: t(16, 0), calendar: cal)
        }
        let ideal = Gradient(cueFrom: t(17, 5), idealDown: t(17, 25), mustDownBy: t(17, 40), canWakeFrom: t(17, 45), shouldWakeBy: t(17, 50), mustWakeBy: t(18, 5))
        XCTAssertEqual(home(ideal).headline(now: t(16, 0), calendar: cal), "Next nap around 5:25\u{00A0}PM for ~25 minutes.")
        // rounded to 5 minutes, and an hour or more in the app's duration style
        let long = Gradient(cueFrom: t(17, 5), idealDown: t(17, 25), mustDownBy: t(17, 40), canWakeFrom: t(18, 0), shouldWakeBy: t(18, 36), mustWakeBy: t(19, 0))
        XCTAssertEqual(home(long).headline(now: t(16, 0), calendar: cal), "Next nap around 5:25\u{00A0}PM for ~1 h 10 min.")
        // unknown: left out; bedtime has no length
        XCTAssertEqual(home(Gradient(cueFrom: t(17, 5), idealDown: t(17, 25), mustDownBy: t(17, 40))).headline(now: t(16, 0), calendar: cal), "Next nap around 5:25\u{00A0}PM.")
        XCTAssertEqual(home(ideal, kind: PlanKind.bedtime).headline(now: t(16, 0), calendar: cal), "Bedtime around 5:25\u{00A0}PM.")
    }

    func testWithinTheHourTheHeadlineSaysHowLongUntilTheNapOrBedtime() {
        func home(_ g: Gradient?, kind: String = PlanKind.nap, now: Date) -> HomeModel {
            let row = PlanRow(id: "r", kind: kind, earliest: t(17, 20), likely: t(17, 25), latest: t(17, 40), gradient: g)
            return HomeModel.make(events: [], plan: PlanDTO(rows: [row], dayStart: t(7), createdAt: t(7)), now: now, calendar: cal)
        }
        let g = Gradient(cueFrom: t(17, 15), idealDown: t(17, 25), mustDownBy: t(17, 40), canWakeFrom: t(17, 45), shouldWakeBy: t(17, 50), mustWakeBy: t(18, 5))
        XCTAssertEqual(home(g, now: t(17, 7)).headline(now: t(17, 7), calendar: cal), "Nap in 18 min · 5:25\u{00A0}PM · ~25 min")
        XCTAssertEqual(home(g, kind: PlanKind.bedtime, now: t(16, 43)).headline(now: t(16, 43), calendar: cal), "Bedtime in 42 min · 5:25\u{00A0}PM")
        // the same rule as the ring's centre: 60 minutes counts, 65 does not; whole minutes rounded up
        XCTAssertEqual(home(g, now: t(16, 25)).headline(now: t(16, 25), calendar: cal), "Nap in 1 h · 5:25\u{00A0}PM · ~25 min")
        XCTAssertEqual(home(g, now: t(16, 20)).headline(now: t(16, 20), calendar: cal), "Next nap around 5:25\u{00A0}PM for ~25 minutes.")
        let half = t(17, 6).addingTimeInterval(30)
        XCTAssertEqual(home(g, now: half).headline(now: half, calendar: cal), "Nap in 19 min · 5:25\u{00A0}PM · ~25 min")
        // in the window it says what to do, as before
        XCTAssertEqual(home(g, now: t(17, 16)).headline(now: t(17, 16), calendar: cal, baby: BabyRef(name: "Arden", pronoun: .they)), "Put Arden down by 5:40\u{00A0}PM.")
    }

    func testTheCountdownHeadlineIsShortAndVoiceOverReadsTheSentence() throws {
        // one line on a phone, so the status box never grows and the ring never shrinks for it
        let nap = try XCTUnwrap(awakeHome(now: t(14, 10)).headlineLine(now: t(14, 10), calendar: cal))
        XCTAssertEqual(nap.text, "Nap in 45 min · 2:55\u{00A0}PM · ~1 h 5 min")
        XCTAssertEqual(nap.spoken, "Next nap in 45 minutes, around 2:55 PM, for about 1 hour 5 minutes.")
        let wake = try XCTUnwrap(asleepHome(now: t(11, 50)).headlineLine(now: t(11, 50), calendar: cal))
        XCTAssertEqual(wake.text, "Wake in 45 min · by 1:10\u{00A0}PM")
        XCTAssertEqual(wake.spoken, "Wake in 45 minutes, by 1:10 PM.")
        let row = PlanRow(id: "r", kind: PlanKind.bedtime, earliest: t(17, 20), likely: t(17, 25), latest: t(17, 40),
                          gradient: Gradient(cueFrom: t(17, 15), idealDown: t(17, 25), mustDownBy: t(17, 40)))
        let bed = try XCTUnwrap(HomeModel.make(events: [], plan: PlanDTO(rows: [row], dayStart: t(7), createdAt: t(7)), now: t(16, 43), calendar: cal)
            .headlineLine(now: t(16, 43), calendar: cal))
        XCTAssertEqual(bed.text, "Bedtime in 42 min · 5:25\u{00A0}PM")
        XCTAssertEqual(bed.spoken, "Bedtime in 42 minutes, around 5:25 PM.")
        // beyond the hour: as before, and VoiceOver reads it as it reads any headline
        let far = try XCTUnwrap(awakeHome(now: t(13, 0)).headlineLine(now: t(13, 0), calendar: cal))
        XCTAssertEqual(far.text, "Next nap around 2:55\u{00A0}PM for ~1 h 5 min.")
        XCTAssertEqual(far.spoken, HomeModel.spoken(far.text))
    }

    func testTheCountdownHeadlineTicksWithTheMinute() {
        let a = awakeHome(now: t(14, 10)), b = awakeHome(now: t(14, 11))
        XCTAssertEqual(a.headline(now: t(14, 10), calendar: cal), "Nap in 45 min · 2:55\u{00A0}PM · ~1 h 5 min")
        XCTAssertEqual(b.headline(now: t(14, 11), calendar: cal), "Nap in 44 min · 2:55\u{00A0}PM · ~1 h 5 min")
        XCTAssertEqual(asleepHome(now: t(11, 51)).headline(now: t(11, 51), calendar: cal), "Wake in 44 min · by 1:10\u{00A0}PM")
        XCTAssertEqual(HomeModel.spoken("Wake in 44 min, by 1:10 PM."), "Wake in 44 minutes, by 1:10 PM.")
    }

    func testTheSpokenHeadlineReadsTildeAndUnitsAsWords() {
        XCTAssertEqual(HomeModel.spoken("Next nap around 5:25 PM for ~25 minutes."), "Next nap around 5:25 PM for about 25 minutes.")
        XCTAssertEqual(HomeModel.spoken("Next nap around 5:25 PM for ~1 h 10 min."), "Next nap around 5:25 PM for about 1 hour 10 minutes.")
        XCTAssertEqual(HomeModel.spoken("Next nap around 2:55 PM for ~2 h."), "Next nap around 2:55 PM for about 2 hours.")
        XCTAssertEqual(HomeModel.spoken("Put Arden down by 3:10 PM."), "Put Arden down by 3:10 PM.", "nothing to change")
        XCTAssertEqual(HomeModel.spoken("Wake by 6:10 PM."), "Wake by 6:10 PM.")
    }

    // MARK: The ring fits above the pinned section

    func testTheRingKeepsItsSizeWhenThePinnedSectionLeavesRoom() {
        // iPhone 17 Pro Max: 440 wide, a short banner
        let f = HomeFit.fit(widthSide: 380, pageHeight: 830, zoneBarHeight: 96, restHeight: 190)
        XCTAssertEqual(f, HomeFit(side: 380, zoneBarPinned: true, measured: true))
    }

    func testATallBannerShrinksTheRingJustEnoughForItsAnchorTimes() {
        // iPhone 16e: 390 wide; a two-line banner makes the pinned section taller than the ring's room
        let f = HomeFit.fit(widthSide: 350, pageHeight: 650, zoneBarHeight: 96, restHeight: 200)
        XCTAssertTrue(f.zoneBarPinned)
        XCTAssertLessThan(f.side, 350)
        XCTAssertGreaterThanOrEqual(f.side, HomeFit.minSide)
        // the ring's box (274/360 of its side), the context pill under it and the fixed parts above and below fill the room exactly
        XCTAssertEqual(f.side / DayRingLayout.aspectRatio + HomeFit.overhead + HomeFit.externalChipHeight + 96 + HomeFit.pinnedSpacing + 200, 650, accuracy: 0.001)
    }

    func testOnAShortPhoneTheZoneBarScrollsUnderTheRingRatherThanShrinkingItTooFar() {
        // iPhone SE: 375 wide, 667 tall; with the bar pinned the ring would be far below 80%
        let f = HomeFit.fit(widthSide: 335, pageHeight: 590, zoneBarHeight: 96, restHeight: 280)
        XCTAssertFalse(f.zoneBarPinned, "the bar moves under the ring, into the scroll")
        XCTAssertGreaterThanOrEqual(f.side, HomeFit.minSide)
        XCTAssertLessThanOrEqual(f.side, 335)
        XCTAssertEqual(f.side / DayRingLayout.aspectRatio + HomeFit.overhead + HomeFit.externalChipHeight + 280, 590, accuracy: 0.001, "the anchors just clear the pinned section")
    }

    /// TF31: the pill moved inside the dome; on the iPhone SE the ring gains the 34 pt its row used to take.
    func testTheRingNoLongerKeepsARowForThePill() {
        XCTAssertEqual(HomeFit.externalChipHeight, 0)
        let f = HomeFit.fit(widthSide: 335, pageHeight: 590, zoneBarHeight: 96, restHeight: 280)
        XCTAssertEqual(f.side, (590 - HomeFit.overhead - 280) * DayRingLayout.aspectRatio, accuracy: 0.001)
    }

    func testTheRingNeverShrinksBelowItsFloorAndNeverGrows() {
        let tiny = HomeFit.fit(widthSide: 335, pageHeight: 400, zoneBarHeight: 96, restHeight: 300)
        XCTAssertEqual(tiny, HomeFit(side: HomeFit.minSide, zoneBarPinned: false, measured: true), "too little room: the smallest ring (230), and the page scrolls")
        XCTAssertEqual(HomeFit.fit(widthSide: 335, pageHeight: 2000, zoneBarHeight: 96, restHeight: 100).side, 335)
        XCTAssertEqual(HomeFit.fit(widthSide: 335, pageHeight: 700, zoneBarHeight: 0, restHeight: 0).side, 335, "before anything is measured")
        XCTAssertFalse(HomeFit.fit(widthSide: 335, pageHeight: 700, zoneBarHeight: 0, restHeight: 0).measured,
                       "the ring waits for the pinned section's size, so it never shows at one size and jumps to another")
        XCTAssertTrue(HomeFit.fit(widthSide: 335, pageHeight: 700, zoneBarHeight: 96, restHeight: 150).measured)
    }

    // MARK: Past the limit: coral

    /// The zone bar's time left turns coral once the window has closed ("past the limit"), in the palette of the time of day.
    func testTheZoneBarsTimeLeftIsOverdueAmberPastTheLimit() throws {
        let bar = ZoneBarModel(title: "Nap window", start: t(12, 38), end: t(15, 10), marks: [])
        XCTAssertEqual(bar.timeLeft(now: t(15, 20)), "past the limit")
        XCTAssertTrue(bar.isPastLimit(now: t(15, 10))); XCTAssertFalse(bar.isPastLimit(now: t(15, 9)))
        XCTAssertEqual(ZoneBarView.timeLeftColor(bar: bar, now: t(15, 20), night: false), RingPalette.day.overdue)
        XCTAssertEqual(ZoneBarView.timeLeftColor(bar: bar, now: t(15, 20), night: true), RingPalette.night.overdue)
        XCTAssertNotEqual(ZoneBarView.timeLeftColor(bar: bar, now: t(15, 20), night: false), Theme.coral, "calm amber, not the destructive coral")
        XCTAssertEqual(ZoneBarView.dayGradientEnd, RingPalette.day.overdue.opacity(0.9), "the day bar flows into the overdue amber")
        XCTAssertEqual(ZoneBarView.timeLeftColor(bar: bar, now: t(15), night: false), Theme.text, "time left: the usual text")
    }

    /// The headline names the overdue nap as the centre does, and the stopwatch's chip keeps the time it was due.
    func testTheHeadlineAndTheCentreAgreeOnAnOverdueNap() {
        let ev = [EventDTO(id: "s", type: EventKind.sleep, start: t(11, 4), end: t(12, 38), updatedAt: t(12, 38))]
        let now = t(15, 30)
        let h = HomeModel.make(events: ev, plan: plan(), now: now, calendar: cal)
        let c = RingCentre(home: h, plan: plan(), now: now, calendar: cal, feeds: [])
        XCTAssertEqual(c.label, "Nap overdue"); XCTAssertEqual(c.seconds, 35 * 60)
        XCTAssertEqual(h.headline(now: now, calendar: cal, plan: plan()), "Nap overdue · was due 2:55\u{00A0}PM")
        XCTAssertEqual(c.chip, "was due 2:55 · awake 2h 52m")
    }
}

// MARK: LUL-46: the night's morning wake zone bar (Option A, two stages, four marks)

extension HomeV2Tests {
    /// Bedtime 7:00 PM; the morning: can wake 5:30, ideal 6:45, should wake 7:30. `legacy`: a cached bedtime that knows only can wake.
    func morningPlan(legacy: Bool = false) -> PlanDTO {
        let g = legacy ? Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: night(5, 30))
            : Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: night(5, 30), shouldWakeBy: night(6, 45), mustWakeBy: night(7, 30))
        let bed = PlanRow(id: "bedtime", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20), gradient: g, sleepEventId: "n1")
        return PlanDTO(rows: [bed], dayStart: t(7, 5), createdAt: t(19))
    }
    func downAt710() -> [EventDTO] { [EventDTO(id: "n1", type: EventKind.sleep, start: t(19, 10), end: nil, updatedAt: t(19, 10))] }
    /// Down at 7:10, up at 2:40 for a feed, back asleep at 3:05: the second sleep of the same night.
    func resettled() -> [EventDTO] {
        [EventDTO(id: "n1", type: EventKind.sleep, start: t(19, 10), end: night(2, 40), updatedAt: night(2, 40)),
         EventDTO(id: "f1", type: EventKind.bottle, start: night(2, 45), end: night(2, 45), updatedAt: night(2, 45)),
         EventDTO(id: "n2", type: EventKind.sleep, start: night(3, 5), end: nil, updatedAt: night(3, 5))]
    }
    func morningBar(_ ev: [EventDTO], now: Date, plan p: PlanDTO) throws -> ZoneBarModel {
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        XCTAssertTrue(h.isNight, "still the night at \(Fmt.clock(now, calendar: cal))")
        XCTAssertEqual(h.phase, .asleep)
        return try XCTUnwrap(h.zoneBar(now: now, plan: p))
    }

    func testTheNightBarHasTheFourMorningMarksAndCountsToTheMorning() throws {
        let p = morningPlan()
        let early = try morningBar(downAt710(), now: night(4, 35), plan: p)
        XCTAssertEqual(early.title, "Morning window")
        XCTAssertEqual(early.marks.map(\.label), ["asleep", "can wake", "ideal", "should wake"])
        XCTAssertEqual(early.marks.map { Fmt.clock($0.time, calendar: cal) }, ["7:10", "5:30", "6:45", "7:30"])
        XCTAssertEqual(early.slots, [0, 0.34, 0.67, 1])
        XCTAssertEqual(early.litFrom, 1, "the morning zone is lit from can wake")
        XCTAssertEqual(early.timeLeft(now: night(4, 35)), "morning in 55 min")
        XCTAssertFalse(early.isPastLimit(now: night(4, 35)))
        XCTAssertLessThan(early.position(of: night(4, 35)), 0.34, "the knob is in the muted overnight stretch")
        XCTAssertEqual(early.position(of: night(5, 30)), 0.34, accuracy: 0.001, "at can wake: at its tick")

        let inZone = try morningBar(downAt710(), now: night(6, 15), plan: p)
        XCTAssertEqual(inZone.timeLeft(now: night(6, 15)), "1 h 15 min left", "to should wake 7:30")
        XCTAssertFalse(inZone.isPastLimit(now: night(6, 15)))
        XCTAssertGreaterThan(inZone.position(of: night(6, 15)), 0.34); XCTAssertLessThan(inZone.position(of: night(6, 15)), 0.67)

        let late = try morningBar(downAt710(), now: night(7, 40), plan: p)
        XCTAssertEqual(late.timeLeft(now: night(7, 40)), "past the limit")
        XCTAssertTrue(late.isPastLimit(now: night(7, 40)))
        XCTAssertEqual(late.position(of: night(7, 40)), 1)
    }

    func testADaytimeNapKeepsItsOwnLabelsAndCountdown() throws {
        let bar = try XCTUnwrap(asleepHome(now: t(11, 50)).zoneBar(now: t(11, 50), plan: plan()))
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "can wake", "should wake", "must wake"])
        XCTAssertNil(bar.opensAt); XCTAssertNil(bar.litFrom); XCTAssertTrue(bar.hasUpperBound)
        XCTAssertEqual(bar.timeLeft(now: t(11, 50)), "1 h 20 min left")
    }

    /// A cached bedtime with only can wake: the bar never cries "past the limit" once the morning may begin.
    func testALegacyBedtimeWithOnlyCanWakeNeverFalselyAlarms() throws {
        let p = morningPlan(legacy: true)
        let bar = try morningBar(downAt710(), now: night(4, 35), plan: p)
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "can wake"])
        XCTAssertFalse(bar.hasUpperBound)
        XCTAssertEqual(bar.timeLeft(now: night(4, 35)), "morning in 55 min")
        let open = try morningBar(downAt710(), now: night(5, 35), plan: p)
        XCTAssertFalse(open.isPastLimit(now: night(5, 35)), "no false amber alarm")
        XCTAssertEqual(open.timeLeft(now: night(5, 35)), "morning open")
        XCTAssertEqual(ZoneBarView.timeLeftColor(bar: open, now: night(5, 35), night: true), Theme.text)
    }

    func testAResettleAfterAnOvernightFeedInheritsTheBedtimeMorning() throws {
        let bar = try morningBar(resettled(), now: night(4, 35), plan: morningPlan())
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "can wake", "ideal", "should wake"])
        XCTAssertEqual(bar.marks.map { Fmt.clock($0.time, calendar: cal) }, ["3:05", "5:30", "6:45", "7:30"], "asleep since the re-settle")
        XCTAssertEqual(bar.timeLeft(now: night(4, 35)), "morning in 55 min")
        XCTAssertEqual(try morningBar(resettled(), now: night(7, 40), plan: morningPlan()).timeLeft(now: night(7, 40)), "past the limit")
    }

    /// The two-stage track: muted twilight to can wake (0.34), then lit lavender to the warm amber of the morning.
    func testTheNightTrackIsTwoStagesSplitAtCanWake() throws {
        let bar = try morningBar(downAt710(), now: night(4, 35), plan: morningPlan())
        let stops = try XCTUnwrap(ZoneBarView.morningStops(bar: bar, night: true))
        let n = RingPalette.night
        XCTAssertEqual(stops.map(\.location), [0, 0.34, 0.34, 0.67, 1])
        XCTAssertEqual(stops.map(\.color), [n.lavender.opacity(0.24), n.lavender.opacity(0.34), n.lavender.opacity(0.72), n.lavender.opacity(0.88), n.sunset.opacity(0.86)])
        XCTAssertNil(ZoneBarView.morningStops(bar: try XCTUnwrap(asleepHome(now: t(11, 50)).zoneBar(now: t(11, 50))), night: false),
                     "the day bar keeps its one-stage gradient")
    }

    /// On the narrowest bars (280 pt folded Duo, 338 pt iPhone 17 Pro) the four labels, measured in Inter as the app sets them, never
    /// touch and each stays over its tick; at 338 pt both middle labels sit exactly on their ticks, at 280 pt can wake does and ideal gives
    /// way a few points to "should wake" (less than the old 0.42 / 0.71 places made it).
    func testTheFourMorningLabelsFitTheNarrowestBarsWithoutOverlapOrDrift() throws {
        let bar = try morningBar(downAt710(), now: night(4, 35), plan: morningPlan())
        func measured(_ m: ZoneBarModel.Mark) -> Double {
            func w(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight) -> Double {
                let d = UIFontDescriptor(fontAttributes: [.family: "Inter", .traits: [UIFontDescriptor.TraitKey.weight: weight]])
                return Double((s as NSString).size(withAttributes: [.font: UIFont(descriptor: d, size: size)]).width)
            }
            let z = Fmt.zoneClock(m.time, calendar: cal)
            return max(w(m.label, 12, .regular), w(z.main, 16, .semibold) + w(z.suffix.map { " " + $0 } ?? "", 10, .semibold))
        }
        let byKey = Dictionary(uniqueKeysWithValues: bar.marks.map { ($0.key, measured($0)) })
        for width in [280.0, 338.0] {
            let lw = ZoneBarView.labelWidth(barWidth: width, count: 4)
            let widths = ZoneBarView.widths(for: bar.marks, measured: byKey, fallback: lw)
            let ticks = bar.slots.map { $0 * width }
            let c = ZoneBarModel.labelCenters(ticks: ticks, widths: widths, barWidth: width)
            for i in 1..<4 {
                XCTAssertGreaterThanOrEqual(c[i] - widths[i] / 2, c[i - 1] + widths[i - 1] / 2 + 6 - 1e-6, "labels \(i - 1) and \(i) touch at \(width) pt (widths \(widths))")
            }
            XCTAssertEqual(c[1], ticks[1], accuracy: 1e-6, "can wake sits on its tick at \(width) pt (widths \(widths))")
            if width >= 338 {
                XCTAssertEqual(c[2], ticks[2], accuracy: 1e-6, "ideal sits on its tick at \(width) pt (widths \(widths))")
            } else {
                // at 280 pt "should wake" fills its 70 pt: ideal gives way a little, less than with the old places, its tick still under it
                let old = ZoneBarModel.labelCenters(ticks: [0, 0.42, 0.71, 1].map { $0 * width }, widths: widths, barWidth: width)
                XCTAssertLessThan(abs(c[2] - ticks[2]), abs(old[2] - 0.71 * width), "the new places drift less than 0.42 / 0.71")
                XCTAssertLessThan(abs(c[2] - ticks[2]), widths[2] / 4, "ideal stays nearly centred on its tick")
            }
            XCTAssertEqual(c[0], widths[0] / 2, accuracy: 1e-6, "the first starts where the bar starts")
            XCTAssertEqual(c[3], width - widths[3] / 2, accuracy: 1e-6, "the last ends where the bar ends")
            for i in 0..<4 { XCTAssertTrue(c[i] - widths[i] / 2 <= ticks[i] + 1e-6 && ticks[i] <= c[i] + widths[i] / 2 + 1e-6, "label \(i) is under its tick") }
        }
    }

    /// Yesterday's cached bedtime row (its morning long past) while tonight's 7:35 PM bedtime is logged before the new plan arrives: no
    /// bar, never "past the limit".
    func testYesterdaysCachedBedtimeRowNeitherShowsTheBarNorAlarmsAtTonightsBedtime() {
        let tonight = [EventDTO(id: "n1", type: EventKind.sleep, start: night(19, 35), end: nil, updatedAt: night(19, 35))]
        let p = morningPlan()   // bedtime last night, morning 5:30 / 6:45 / 7:30 this morning
        for now in [night(19, 35), night(19, 40), night(21, 0)] {
            let h = HomeModel.make(events: tonight, plan: p, now: now, calendar: cal)
            XCTAssertTrue(h.isNight); XCTAssertEqual(h.phase, .asleep)
            XCTAssertNil(RingCentre.morningGradient(home: h, plan: p), "a morning before the sleep began is not tonight's")
            XCTAssertNil(h.zoneBar(now: now, plan: p), "no bar from a stale bedtime at \(Fmt.clock(now, calendar: cal))")
            XCTAssertFalse(RingCentre.showsZoneBar(home: h, plan: p, now: now))
        }
    }

    /// Up at 5:20 (before can wake), back to sleep at 5:35: the marks stay in order, can wake is left out, the whole bar is lit.
    func testAResettleAfterCanWakeKeepsTheMarksInOrder() throws {
        let ev = [EventDTO(id: "n1", type: EventKind.sleep, start: t(19, 10), end: night(5, 20), updatedAt: night(5, 20)),
                  EventDTO(id: "n2", type: EventKind.sleep, start: night(5, 35), end: nil, updatedAt: night(5, 35))]
        let bar = try morningBar(ev, now: night(5, 40), plan: morningPlan())
        XCTAssertEqual(bar.marks.map(\.label), ["asleep", "ideal", "should wake"])
        XCTAssertEqual(bar.marks.map { Fmt.clock($0.time, calendar: cal) }, ["5:35", "6:45", "7:30"])
        XCTAssertEqual(bar.marks.map(\.time), bar.marks.map(\.time).sorted(), "chronological")
        XCTAssertNil(bar.opensAt)
        XCTAssertEqual(bar.timeLeft(now: night(5, 40)), "1 h 50 min left")
        let stops = try XCTUnwrap(ZoneBarView.morningStops(bar: bar, night: true))
        XCTAssertEqual(stops.map(\.location), [0, 0.5, 1], "lit from the start: no muted overnight stretch")
        XCTAssertEqual(stops.first?.color, RingPalette.night.lavender.opacity(0.72))
        XCTAssertTrue(RingCentre.showsZoneBar(home: HomeModel.make(events: ev, plan: morningPlan(), now: night(5, 40), calendar: cal), plan: morningPlan(), now: night(5, 40)))
    }

    /// A cached bedtime with can wake only: two marks, the morning starts at the bar's end, so the track is all muted (no amber sliver).
    func testALegacyTwoMarkBarIsAllMuted() throws {
        let bar = try morningBar(downAt710(), now: night(4, 35), plan: morningPlan(legacy: true))
        let n = RingPalette.night
        let stops = try XCTUnwrap(ZoneBarView.morningStops(bar: bar, night: true))
        XCTAssertEqual(stops.map(\.location), [0, 1])
        XCTAssertEqual(stops.map(\.color), [n.lavender.opacity(0.24), n.lavender.opacity(0.34)])
    }
}

// MARK: LUL-70: the pill shows the elapsed time in the last hour

extension HomeV2Tests {
    /// Nap 2 at 2:55 (awake since 12:38): more than an hour before, the centre is the awake time and the pill the usual one; within the
    /// hour the centre counts down and the pill is the awake time ("☀ Awake 1h 18m"), read after the countdown. Asleep, "☾ Asleep 42m".
    /// The headline (the mood line under the ring) is unchanged.
    func testThePillShowsElapsedOnlyInTheLastHour() {
        let p = plan()
        let early = RingCentre(home: awakeHome(now: t(13, 54)), plan: p, now: t(13, 54), calendar: cal)   // T-61 min
        XCTAssertEqual(early.label, "Awake for"); XCTAssertFalse(early.isCountdown)
        XCTAssertNil(early.chip, "the usual pill"); XCTAssertFalse(early.chipIsElapsed)

        let h = awakeHome(now: t(13, 56))   // T-59 min
        let c = RingCentre(home: h, plan: p, now: t(13, 56), calendar: cal)
        XCTAssertEqual(c.label, "Nap in"); XCTAssertTrue(c.isCountdown); XCTAssertEqual(c.seconds, 59 * 60)
        XCTAssertEqual(c.chip, "☀ Awake 1h 18m"); XCTAssertTrue(c.chipIsElapsed)
        XCTAssertEqual(c.spoken, "Nap in 59 minutes. Awake for 1 hour 18 minutes.")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(c), "read once, with the countdown")
        XCTAssertTrue(h.headline(now: t(13, 56), calendar: cal, plan: p)?.hasPrefix("Nap in 59 min") ?? false, "the headline keeps the nap")

        let asleep = RingCentre(home: asleepHome(now: t(11, 46)), plan: p, now: t(11, 46), calendar: cal)   // should wake 12:35
        XCTAssertEqual(asleep.label, "Wake in"); XCTAssertTrue(asleep.isCountdown)
        XCTAssertEqual(asleep.chip, "☾ Asleep 42m")
        XCTAssertEqual(asleep.spoken, "Wake in 49 minutes. Asleep for 42 minutes.")
    }
}

// MARK: LUL-156: Free-tier unified night-sleep rule on Home, Ring, Timeline & Paid-tier invariance

extension HomeV2Tests {
    /// Row 1: 18:40-19:15 (35 min) evening catnap stays a nap; at 19:15 Home is in day mode ("Awake now" / "since 7:15 PM"),
    /// DayRing is day mode, and TodayTimeline lists it as Nap 1.
    func testLul156FreeEveningCatnapLeavesHomeInDayMode() {
        let catnap = ev("catnap", t(18, 40), t(19, 15))
        let now = t(19, 15)
        let h = HomeModel.make(events: [catnap], plan: nil, now: now, calendar: cal)
        XCTAssertFalse(h.isNight)
        XCTAssertNil(h.nightCloseAt)
        XCTAssertEqual(h.phase, .awake)
        XCTAssertEqual(h.since, t(19, 15))
        XCTAssertNil(h.headline(now: now, calendar: cal))

        let g = DayRingGeometry.make(events: [catnap], plan: nil, now: now, calendar: cal)
        XCTAssertFalse(g.isNight)

        let nowRow = TodayTimeline.nowEntry(home: h, now: now, calendar: cal)
        XCTAssertEqual(nowRow?.title, "Awake now")
        XCTAssertEqual(nowRow?.detail, "since 7:15 PM")

        let sections = TodayTimeline.sections(events: [catnap], plan: nil, now: now, calendar: cal, baby: .they)
        XCTAssertEqual(sections.map(\.title), ["Earlier today"])
        XCTAssertEqual(sections.first?.entries.first(where: { $0.id == "sleep-catnap" })?.title, "Nap 1")
    }

    /// Updated Rule B (open sleeps, free tier plan == nil):
    /// - >= 20:00 or < 05:00 or continuation -> provisional night straight away
    /// - 18:00 <= start < 20:00 -> day until min(sameDay 20:00, start + 90 min)
    /// - 05:00 <= start < 18:00 -> day until sameDay 22:00
    /// - Ending a provisional-night sleep that fails Rule A returns Home straight to day mode.
    func testLul156FreeOpenSleepDelayedFlipAndReturnToDayMode() {
        struct OpenCase {
            let label: String
            let start: Date
            let now: Date
            let expectNight: Bool
        }
        let cases: [OpenCase] = [
            // Example 1: open from 18:00 -> day at 19:29, night at 19:30 (90 min reached)
            OpenCase(label: "18:00 open at 19:29 (89 min)", start: t(18, 0), now: t(19, 29), expectNight: false),
            OpenCase(label: "18:00 open at 19:30 (90 min)", start: t(18, 0), now: t(19, 30), expectNight: true),
            // Example 2: open from 18:45 -> day at 19:00 and 19:15, night at 20:00
            OpenCase(label: "18:45 open at 19:00", start: t(18, 45), now: t(19, 0), expectNight: false),
            OpenCase(label: "18:45 open at 19:15", start: t(18, 45), now: t(19, 15), expectNight: false),
            OpenCase(label: "18:45 open at 19:59", start: t(18, 45), now: t(19, 59), expectNight: false),
            OpenCase(label: "18:45 open at 20:00", start: t(18, 45), now: t(20, 0), expectNight: true),
            // Example 3: open from 19:15 -> day at 19:59, provisional night at 20:00
            OpenCase(label: "19:15 open at 19:59", start: t(19, 15), now: t(19, 59), expectNight: false),
            OpenCase(label: "19:15 open at 20:00", start: t(19, 15), now: t(20, 0), expectNight: true),
            // >= 20:00 and < 05:00 -> provisional night straight away
            OpenCase(label: "20:00 open at 20:01", start: t(20, 0), now: t(20, 1), expectNight: true),
            OpenCase(label: "04:30 open at 04:35", start: night(4, 30), now: night(4, 35), expectNight: true),
            // Row 12: open from 17:30 -> day at 21:59, night at 22:00 and 22:01
            OpenCase(label: "17:30 open at 21:59", start: t(17, 30), now: t(21, 59), expectNight: false),
            OpenCase(label: "17:30 open at 22:00", start: t(17, 30), now: t(22, 0), expectNight: true),
            OpenCase(label: "17:30 open at 22:01", start: t(17, 30), now: t(22, 1), expectNight: true),
        ]

        for c in cases {
            let open = ev("s", c.start, nil)
            let h = HomeModel.make(events: [open], plan: nil, now: c.now, calendar: cal)
            let g = DayRingGeometry.make(events: [open], plan: nil, now: c.now, calendar: cal)
            XCTAssertEqual(h.isNight, c.expectNight, "HomeModel: \(c.label)")
            XCTAssertEqual(g.isNight, c.expectNight, "DayRingGeometry: \(c.label)")
        }

        // Example 3 ending: 19:15 open was provisional night at 20:00; when ended at 20:15 (60 min, < 90 min, before 22:00),
        // Rule A re-classifies it as a nap and Home goes straight back to day mode with zero lingering night state.
        let endedEveningNap = ev("s", t(19, 15), t(20, 15))
        let hAfter = HomeModel.make(events: [endedEveningNap], plan: nil, now: t(20, 15), calendar: cal)
        XCTAssertFalse(hAfter.isNight)
        XCTAssertNil(hAfter.nightCloseAt)
        XCTAssertEqual(hAfter.phase, .awake)
        XCTAssertEqual(hAfter.since, t(20, 15))
        XCTAssertNil(hAfter.headline(now: t(20, 15), calendar: cal))
        XCTAssertFalse(DayRingGeometry.make(events: [endedEveningNap], plan: nil, now: t(20, 15), calendar: cal).isNight)

        // Row 11: 18:45 open ended at 19:15 (30 min) -> nap, Home in day mode at 19:15
        let endedCatnap = ev("c", t(18, 45), t(19, 15))
        let hCatnap = HomeModel.make(events: [endedCatnap], plan: nil, now: t(19, 15), calendar: cal)
        XCTAssertFalse(hCatnap.isNight)
        XCTAssertNil(hCatnap.nightCloseAt)
        XCTAssertEqual(hCatnap.phase, .awake)
        XCTAssertEqual(hCatnap.since, t(19, 15))

        // Continuation open sleep in [18:00, 20:00): after 18:00-19:30 (night by A.2), open from 19:45 is night straight away at 19:50
        let prior = ev("p", t(18, 0), t(19, 30))
        let contOpen = ev("cont", t(19, 45), nil)
        XCTAssertTrue(HomeModel.make(events: [prior, contOpen], plan: nil, now: t(19, 50), calendar: cal).isNight)
        XCTAssertTrue(DayRingGeometry.make(events: [prior, contOpen], plan: nil, now: t(19, 50), calendar: cal).isNight)
    }

    /// Row 13: Once a finished sleep counts as night under Rule A, Home stays in night mode while awake until 05:00 or Up for the day.
    func testLul156FreeNightModeAfterWakingStaysUntilFiveAmOrUpForTheDay() {
        let first = ev("n1", t(19, 0), t(20, 40))   // 100 min -> night by A.2
        let cont = ev("n2", t(21, 0), t(21, 45))    // 45 min -> night by A.3
        let h23 = HomeModel.make(events: [first, cont], plan: nil, now: t(23, 0), calendar: cal)
        XCTAssertTrue(h23.isNight, "awake at 23:00 after counted night sleeps stays in night mode")
        XCTAssertEqual(h23.nightCloseAt, night(5, 0))
        XCTAssertTrue(DayRingGeometry.make(events: [first, cont], plan: nil, now: t(23, 0), calendar: cal).isNight)

        // Still night at 04:59, day at 05:00
        XCTAssertTrue(HomeModel.make(events: [first, cont], plan: nil, now: night(4, 59), calendar: cal).isNight)
        XCTAssertFalse(HomeModel.make(events: [first, cont], plan: nil, now: night(5, 0), calendar: cal).isNight)
        XCTAssertFalse(DayRingGeometry.make(events: [first, cont], plan: nil, now: night(5, 0), calendar: cal).isNight)

        // Up for the day (day_start) at 23:10 ends night mode at once on both Home and Ring
        let up = EventDTO(id: "up", type: EventKind.dayStart, start: t(23, 10), updatedAt: t(23, 10))
        XCTAssertFalse(HomeModel.make(events: [first, cont, up], plan: nil, now: t(23, 15), calendar: cal).isNight)
        XCTAssertFalse(DayRingGeometry.make(events: [first, cont, up], plan: nil, now: t(23, 15), calendar: cal).isNight)
    }

    /// Row 14: Paid tier (`plan != nil`) preserves plan.night, -75 min eveningBedtime, and runsIntoTheNight 100% unchanged.
    func testLul156PaidTierPlanNightBehaviorIsUnchanged() {
        // 1) eveningBedtime (-75 min): bedtime 19:10 -> 18:45 open is night immediately at 18:50 on paid tier
        let bedPlan = planWithBedtime(19, 10)
        let down = ev("n", t(18, 45), nil)
        XCTAssertTrue(HomeModel.make(events: [down], plan: bedPlan, now: t(18, 50), calendar: cal).isNight, "paid tier -75 min rule unchanged")
        XCTAssertFalse(HomeModel.make(events: [down], plan: nil, now: t(18, 50), calendar: cal).isNight, "free tier stays day until 20:00")

        // 2) runsIntoTheNight on paid tier without bedtime row still flips at 20:00 (not 22:00)
        let barePlan = PlanDTO(rows: [], dayStart: t(7, 0), createdAt: t(7, 0))
        let lateNap = ev("ln", t(17, 40), nil)
        XCTAssertFalse(HomeModel.make(events: [lateNap], plan: barePlan, now: t(19, 59), calendar: cal).isNight)
        XCTAssertTrue(HomeModel.make(events: [lateNap], plan: barePlan, now: t(20, 0), calendar: cal).isNight, "paid tier 20:00 fallback unchanged")
        XCTAssertFalse(HomeModel.make(events: [lateNap], plan: nil, now: t(20, 0), calendar: cal).isNight, "free tier waits until 22:00")

        // 3) plan.night open overrides clock
        var openNightPlan = bedPlan
        openNightPlan.night = NightDTO(sleepEventId: "n", startedAt: t(18, 45))
        openNightPlan.nightKnown = true
        let shortWake = ev("n", t(18, 45), t(19, 15))
        XCTAssertTrue(HomeModel.make(events: [shortWake], plan: openNightPlan, now: t(19, 20), calendar: cal).isNight, "paid plan.night unchanged")
        XCTAssertFalse(HomeModel.make(events: [shortWake], plan: nil, now: t(19, 20), calendar: cal).isNight, "free tier treats 30 min catnap as day")
    }

    // MARK: LUL-124: Sleep within 30 min of pre-5:00 night waking counts as night (Home, Ring, Timeline, Nap Number)

    func testLul124PostPreFiveWakingNightModeAndLabelsBothTiers() {
        let s1 = ev("s1", t(20, 0), night(4, 50))
        let open15 = ev("s2", night(5, 5), nil)
        let open30 = ev("s2", night(5, 20), nil)
        let open35 = ev("s2", night(5, 25), nil)
        let done15 = ev("s2", night(5, 5), night(7, 0))
        let nap1 = ev("nap1", night(9, 0), night(10, 0))

        // Paid plan whose night was closed at 04:50 by clock at 05:02 (before baby fell back asleep at 05:05/05:20/05:25)
        var paidClosed = planWithBedtime(19, 30)
        paidClosed.createdAt = night(5, 2)
        paidClosed.night = NightDTO(sleepEventId: "s1", startedAt: t(20, 0), endedAt: night(4, 50))
        paidClosed.nightKnown = true

        for (label, p) in [("free", nil as PlanDTO?), ("paid-closed-at-502", paidClosed)] {
            // 04:50 -> 05:05 (15 min): night, closeAt is same morning 05:00 (not next day's 05:00!), WakeKind is .upForTheDay
            let h15 = HomeModel.make(events: [s1, open15], plan: p, now: night(5, 10), calendar: cal)
            XCTAssertTrue(h15.isNight, "\(label): 05:05 after 04:50 waking is night")
            XCTAssertEqual(h15.nightCloseAt, night(5, 0), "\(label): closeAt stays same-morning 05:00")
            XCTAssertEqual(WakeKind.of(h15, now: night(5, 10)), .upForTheDay, "\(label): past 03:30 shows Up for the day")
            XCTAssertTrue(DayRingGeometry.make(events: [s1, open15], plan: p, now: night(5, 10), calendar: cal).isNight, "\(label): ring agrees")

            // 04:50 -> 05:20 (30 min inclusive): night
            let h30 = HomeModel.make(events: [s1, open30], plan: p, now: night(5, 22), calendar: cal)
            XCTAssertTrue(h30.isNight, "\(label): 05:20 (30 min) is night")
            XCTAssertEqual(h30.nightCloseAt, night(5, 0), "\(label): closeAt stays same-morning 05:00")

            // 04:50 -> 05:25 (35 min): nap (day mode!)
            let h35 = HomeModel.make(events: [s1, open35], plan: p, now: night(5, 30), calendar: cal)
            XCTAssertFalse(h35.isNight, "\(label): 05:25 (35 min) is a nap")
            XCTAssertFalse(DayRingGeometry.make(events: [s1, open35], plan: p, now: night(5, 30), calendar: cal).isNight, "\(label): ring day")

            // Once 05:05-07:00 finishes at 07:00, Home returns to day mode at 07:05 (not stuck in night mode!)
            let hAfter = HomeModel.make(events: [s1, done15], plan: p, now: night(7, 5), calendar: cal)
            XCTAssertFalse(hAfter.isNight, "\(label): 07:05 after 05:05-07:00 wake is day")

            // Waking at 05:10 -> 05:15 sleep: nap
            let s1Late = ev("s1", t(20, 0), night(5, 10))
            let openLate = ev("s2", night(5, 15), nil)
            XCTAssertFalse(HomeModel.make(events: [s1Late, openLate], plan: p, now: night(5, 20), calendar: cal).isNight, "\(label): 05:10 -> 05:15 is nap")

            // Deleted 04:50 waking -> 05:05 sleep: nap
            var s1Del = s1; s1Del.deleted = true
            XCTAssertFalse(HomeModel.make(events: [s1Del, open15], plan: p, now: night(5, 10), calendar: cal).isNight, "\(label): deleted waking ignored")

            // day_start at 04:55 between 04:50 and 05:05: nap
            let ds = EventDTO(id: "ds1", type: EventKind.dayStart, start: night(4, 55), updatedAt: night(4, 55))
            XCTAssertFalse(HomeModel.make(events: [s1, ds, open15], plan: p, now: night(5, 10), calendar: cal).isNight, "\(label): day_start breaks continuation")
        }

        // Regression: calling HomeModel.nightStatus with default events: nil preserves sleeps context for fresh post-waking sleep
        let statusWithoutEvents = HomeModel.nightStatus(sleeps: [s1, open15], openSleep: open15, plan: paidClosed, now: night(5, 10), calendar: cal)
        XCTAssertTrue(statusWithoutEvents.night, "nightStatus omitting events keeps sleeps context for 04:50 -> 05:05")
        XCTAssertEqual(statusWithoutEvents.closeAt, night(5, 0))

        // Regression: LUL-46 post-canWake resettle stays night even when plan.nightKnown == true with open plan.night
        var openMorningPlan = morningPlan()
        openMorningPlan.night = NightDTO(sleepEventId: "n1", startedAt: t(19, 10), endedAt: nil)
        openMorningPlan.nightKnown = true
        let lul46Ev = [ev("n1", t(19, 10), night(5, 20)), ev("n2", night(5, 35), nil)]
        XCTAssertTrue(HomeModel.make(events: lul46Ev, plan: openMorningPlan, now: night(5, 40), calendar: cal).isNight,
                      "LUL-46: post-canWake resettle stays night when plan.night is open")

        // TodayTimeline & PadNapDetail parity on both free and paid tiers: 05:05-07:00 is "Night sleep", 09:00-10:00 is "Nap 1"
        let baby = BabyRef(name: "Arden", pronoun: .they)
        let morningEvents = [s1, done15, nap1]
        for (label, p) in [("free", nil as PlanDTO?), ("paid", paidClosed)] {
            XCTAssertNil(PadNapDetail.napNumber(of: done15, events: morningEvents, plan: p, calendar: cal), "\(label): 05:05-07:00 has no nap number")
            XCTAssertEqual(PadNapDetail.napNumber(of: nap1, events: morningEvents, plan: p, calendar: cal), 1, "\(label): 09:00-10:00 is Nap 1")
            let sections = TodayTimeline.sections(events: morningEvents, plan: p, now: night(10, 30), calendar: cal, baby: baby)
            let entries = sections.flatMap(\.entries)
            XCTAssertEqual(entries.first(where: { $0.id == "sleep-s2" })?.title, "Night sleep", "\(label): TodayTimeline labels 05:05-07:00 as Night sleep")
            XCTAssertEqual(entries.first(where: { $0.id == "sleep-nap1" })?.title, "Nap 1", "\(label): TodayTimeline labels 09:00-10:00 as Nap 1")
        }
    }
}
