import XCTest
import SwiftUI
@testable import Lull

/// What is on the ring for the mock's sample day (7:05 AM to 7:00 PM).
@MainActor final class DayRingModelTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func feed(_ id: String, _ at: Date, open: Bool = false) -> EventDTO { EventDTO(id: id, type: open ? EventKind.breast : EventKind.bottle, start: at, end: open ? nil : at, updatedAt: at) }

    /// Nap 1 for the sleep that began at 11:04, nap 2 at 2:55, bedtime 7:00 PM.
    func plan(night: Bool = false) -> PlanDTO {
        let n1 = PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(11), likely: t(11, 4), latest: t(11, 30),
                         gradient: Gradient(cueFrom: t(10, 40), idealDown: t(11, 0), mustDownBy: t(11, 30), canWakeFrom: t(12, 5), shouldWakeBy: t(12, 35), mustWakeBy: t(13, 10)),
                         sleepEventId: "s2")
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 55), likely: t(14, 55), latest: t(15, 10),
                         gradient: Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        return PlanDTO(rows: [n1, n2, bed], dayStart: t(7, 5), createdAt: t(7, 0))
    }
    func events(open: Bool) -> [EventDTO] {
        [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), open ? nil : t(12, 38)), feed("f1", t(7, 40)), feed("f2", t(10, 20))]
    }
    func ring(now: Date, events ev: [EventDTO], plan p: PlanDTO? = nil, feedPaused: Bool = false, stale: Bool = false) -> DayRingModel {
        let p = p ?? plan()
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        return DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: feedPaused, planIsStale: stale)
    }

    func testAsleepShowsTheOpenSleepItsExpectedRestAndTheWakeWindow() {
        let m = ring(now: t(11, 50), events: events(open: true))
        XCTAssertFalse(m.isNight)
        XCTAssertEqual(m.sleeps.map(\.id), ["s1", "s2"]); XCTAssertNil(m.sleeps[1].end)
        XCTAssertEqual(m.openSleepExpectedEnd, t(12, 35), "should-wake")
        XCTAssertEqual(m.plannedNaps.map(\.id), ["n2"], "the nap he is in is drawn as the sleep, not as a plan")
        XCTAssertEqual(m.windows, [DayRingModel.Window(kind: .wake, opens: t(12, 5), turns: t(12, 35), closes: t(13, 10)),
                                   DayRingModel.Window(kind: .putDown, opens: t(14, 35), turns: t(14, 55), closes: t(15, 10))], "the wake window, and the next nap's put-down window")
        XCTAssertFalse(m.windowIsOpen, "a wake window does not turn the chip sand")
        XCTAssertEqual(m.labels.map(\.text), ["8:56", "11:04", "~2:55"])
        XCTAssertEqual(m.labels.map(\.style), [.past, .open, .planned])
        XCTAssertEqual(m.startAnchor.kind, .sun); XCTAssertEqual(m.endAnchor.kind, .sunset)
        XCTAssertEqual(m.feeds.map(\.id), ["f1", "f2"], "one mark for every feed")
    }

    func testAwakeInTheWindowShowsThePutDownWindow() {
        let m = ring(now: t(14, 50), events: events(open: false))
        XCTAssertNil(m.openSleepExpectedEnd)
        XCTAssertEqual(m.windows, [DayRingModel.Window(kind: .putDown, opens: t(14, 35), turns: t(14, 55), closes: t(15, 10))])
        XCTAssertTrue(m.windowIsOpen)
        XCTAssertEqual(m.plannedNaps.map(\.id), ["n2"])
        XCTAssertEqual(m.labels.map(\.text), ["8:56", "11:04", "~2:55"], "the ended sleep's start is a past label")
        XCTAssertEqual(m.labels.map(\.style), [.past, .past, .planned])
    }

    func testStirringLooksLikeAsleepOnTheRing() {
        var ev = events(open: true); ev.append(EventDTO(id: "st", type: EventKind.stir, start: t(11, 45), end: nil, updatedAt: t(11, 45)))
        let asleep = ring(now: t(11, 50), events: events(open: true)); var stirring = ring(now: t(11, 50), events: ev)
        XCTAssertEqual(stirring.stirs.map(\.id), ["st"], "the stir has its badge")
        stirring.stirs = []
        XCTAssertEqual(stirring, asleep, "and nothing else changes: still asleep")
    }

    func testAPastSleepNearTheRingsStartHasNoLabel() {
        // 7:30 is 25 minutes after the start: within 14 degrees (about 35 minutes) of it
        let ev = [sleep("a", t(7, 30), t(7, 50)), sleep("b", t(8, 56), t(9, 50))]
        let m = ring(now: t(10, 30), events: ev, plan: PlanDTO(rows: [], dayStart: t(7, 5), createdAt: t(7)))
        XCTAssertEqual(m.labels.map(\.text), ["8:56"])
    }

    /// LUL-105: the model keeps every label; which of two close ones is drawn is settled by their drawn size, the longer sleep first
    /// (these two are 30 minutes each: the later one).
    func testCloseLabelsAreSettledWhenDrawn() {
        let ev = [sleep("a", t(9, 0), t(9, 30)), sleep("b", t(9, 20), t(9, 50))]
        let m = ring(now: t(10, 30), events: ev, plan: PlanDTO(rows: [], dayStart: t(7, 5), createdAt: t(7)))
        XCTAssertEqual(m.labels.count, 2)
        XCTAssertEqual(m.placedLabels(layout: DayRingLayout(boxWidth: 362)).map(\.label.text), ["9:20"])
    }

    func testNightRunsFromBedtimeToTheMorningWithNoExpectedRestPill() {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                          gradient: Gradient(canWakeFrom: t(30, 0)), sleepEventId: "n1")
        let p = PlanDTO(rows: [bed], dayStart: t(7), createdAt: t(19, 0))
        let ev = [sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil), feed("nf", t(23, 52))]
        let now = t(26, 14)   // 2:14 AM the next day
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertTrue(m.isNight)
        XCTAssertEqual(m.startAnchor.kind, .sunset); XCTAssertEqual(m.endAnchor.kind, .sun)
        XCTAssertNil(m.openSleepExpectedEnd, "not drawn at night: it would cover the ring")
        XCTAssertEqual(m.sleeps.count, 2)
    }

    func testAGuessedEndIsAnEstimate() {
        var p = plan(); p.rows.removeAll { $0.kind == PlanKind.bedtime }
        let m = ring(now: t(11, 50), events: events(open: true), plan: p)
        XCTAssertTrue(m.endAnchor.isEstimate, "no bedtime in the plan: the end is a guess")
        XCTAssertFalse(m.startAnchor.isEstimate, "the plan's day start is the plan's")
    }

    func testARunningFeedIsKeptWithItsPausedFlagAndAStalePlanIsFlagged() {
        var ev = events(open: false); ev.append(feed("run", t(14, 38), open: true))
        let m = ring(now: t(14, 50), events: ev, feedPaused: true, stale: true)
        XCTAssertEqual(m.runningFeed, DayRingModel.RunningFeed(start: t(14, 38), isPaused: true))
        XCTAssertTrue(m.planIsStale)
        XCTAssertFalse(m.feeds.contains { $0.id == "run" }, "the running feed has no mark of its own")
        XCTAssertNil(ring(now: t(14, 50), events: events(open: false)).runningFeed)
    }

    func testAtNightTheMorningWindowComesFromTheBedtimeRowAndTheChipSaysMorningFrom() {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                          gradient: Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "n1")
        let p = PlanDTO(rows: [bed], dayStart: t(7), createdAt: t(19, 0))
        // the open sleep is a later one in the night: no row names it, the bedtime row's window is the night's
        let ev = [sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)]
        let now = t(26, 14)
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertEqual(m.windows, [DayRingModel.Window(kind: .wake, opens: t(30, 30), turns: t(30, 50), closes: t(31, 0))])
        XCTAssertEqual(h.chip(now: now, calendar: cal), "morning from 6:30")
        XCTAssertEqual(h.chip(now: now, calendar: cal, approximate: true), "morning from about 6:30")
    }

    func nightPlan() -> PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 0), latest: t(19, 20),
                          gradient: Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "n1")
        return PlanDTO(rows: [bed], dayStart: t(7), createdAt: t(19, 0))
    }

    func testAwakeInTheNightStillShowsTheMorningWindowAndTheChip() {
        let ev = [sleep("n1", t(19, 10), t(26, 0)), feed("nf", t(23, 52))]
        let now = t(27, 0)   // awake at 3:00 AM
        let h = HomeModel.make(events: ev, plan: nightPlan(), now: now, calendar: cal)
        XCTAssertEqual(h.phase, .awake)
        let m = DayRingModel.make(events: ev, plan: nightPlan(), now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertTrue(m.isNight)
        XCTAssertEqual(m.windows, [DayRingModel.Window(kind: .wake, opens: t(30, 30), turns: t(30, 50), closes: t(31, 0))])
        XCTAssertEqual(h.chip(now: now, calendar: cal), "morning from 6:30")
    }

    func testByNightAnOpenSleepJustAfterTheStartHasNoLabelButALaterOneDoes() {
        let early = [sleep("n1", t(19, 5), nil)]
        let m1 = DayRingModel.make(events: early, plan: nightPlan(), now: t(21, 0), calendar: cal,
                                   home: HomeModel.make(events: early, plan: nightPlan(), now: t(21, 0), calendar: cal), feedPaused: false, planIsStale: false)
        XCTAssertTrue(m1.isNight)
        XCTAssertFalse(m1.labels.contains { $0.style == .open }, "7:05 against a 7:00 start: dropped")
        let mid = [sleep("n1", t(19, 30), nil)]
        let m3 = DayRingModel.make(events: mid, plan: nightPlan(), now: t(21, 0), calendar: cal,
                                   home: HomeModel.make(events: mid, plan: nightPlan(), now: t(21, 0), calendar: cal), feedPaused: false, planIsStale: false)
        XCTAssertTrue(m3.labels.contains { $0.style == .open && $0.text == "7:30" }, "7:30 against a 7:00 start is kept (the drawing moves it)")
        let later = [sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)]
        let m2 = DayRingModel.make(events: later, plan: nightPlan(), now: t(26, 0), calendar: cal,
                                   home: HomeModel.make(events: later, plan: nightPlan(), now: t(26, 0), calendar: cal), feedPaused: false, planIsStale: false)
        XCTAssertTrue(m2.labels.contains { $0.style == .open })
    }

    func testAwakeInTheNightDoesNotShowTheNextMorningsNapWindow() {
        var p = nightPlan()
        p.rows.append(PlanRow(id: "nap", kind: PlanKind.nap, earliest: t(33), likely: t(33), latest: t(33, 20),
                              gradient: Gradient(cueFrom: t(32, 40), idealDown: t(33), mustDownBy: t(33, 20), canWakeFrom: t(33, 40), shouldWakeBy: t(34), mustWakeBy: t(34, 20))))
        let ev = [sleep("n1", t(19, 10), t(26, 0))]
        let now = t(27, 0)
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertEqual(m.windows.map(\.kind), [.wake], "a window that opens after the ring's end would clamp to a dot")
    }

    func testTheNightRingEndsAtTheMorningWindowsEndWhenThatIsAfterSeven() {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 0), latest: t(19, 20),
                          gradient: Gradient(canWakeFrom: t(31, 15), shouldWakeBy: t(31, 30), mustWakeBy: t(31, 45)), sleepEventId: "n1")
        let p = PlanDTO(rows: [bed], dayStart: t(7), createdAt: t(19, 0))
        let ev = [sleep("n1", t(19, 10), nil)]
        let now = t(23, 0)
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertEqual(m.end, t(31, 45), "not a fixed 7:00 AM")
        XCTAssertEqual(m.windows, [DayRingModel.Window(kind: .wake, opens: t(31, 15), turns: t(31, 30), closes: t(31, 45))])
        // a window that closes by seven keeps the ring's end at seven
        XCTAssertEqual(ring(now: now, events: ev, plan: nightPlan()).end, t(31, 0))
    }

    func testTheNightLabelRuleIsInMinutesWhateverTheRingsLength() {
        // a 14-hour night (7:00 PM to 9:00 AM): 4 degrees is more than 11 minutes, but 7:11 is past the 10-minute rule and keeps its label
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20),
                          gradient: Gradient(canWakeFrom: t(32, 30), shouldWakeBy: t(32, 50), mustWakeBy: t(33, 0)), sleepEventId: "n1")
        let p = PlanDTO(rows: [bed], dayStart: t(7), createdAt: t(19))
        func labels(_ start: Date) -> [DayRingModel.Label] {
            let ev = [sleep("n1", start, nil)]
            return DayRingModel.make(events: ev, plan: p, now: t(21), calendar: cal, home: HomeModel.make(events: ev, plan: p, now: t(21), calendar: cal),
                                     feedPaused: false, planIsStale: false).labels
        }
        XCTAssertEqual(ring(now: t(21), events: [sleep("n1", t(19, 11), nil)], plan: p).end, t(33))
        XCTAssertTrue(labels(t(19, 11)).contains { $0.style == .open && $0.text == "7:11" })
        XCTAssertFalse(labels(t(19, 9)).contains { $0.style == .open })
    }

    func testAPlannedNapIsAtItsIdealPutDownTimeOnTheRingAsOnTheChipAndCard() throws {
        // the planner expects 3:45 but the ideal put-down is 3:35: the pill, its label and VoiceOver say 3:35 like the chip and the card
        let n = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(15, 20), likely: t(15, 45), latest: t(16, 0),
                        gradient: Gradient(cueFrom: t(15, 20), idealDown: t(15, 35), mustDownBy: t(16, 0), canWakeFrom: t(16, 15), shouldWakeBy: t(17, 20)))
        let p = PlanDTO(rows: [n, PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
        let ev = [sleep("s1", t(12, 5), t(13, 25))]
        let m = ring(now: t(14, 10), events: ev, plan: p)
        XCTAssertEqual(m.plannedNaps.first?.start, t(15, 35))
        XCTAssertEqual(m.plannedNaps.first?.end, t(17, 20), "to should-wake, as before")
        XCTAssertTrue(m.labels.contains { $0.style == .planned && $0.text == "~3:35" }, "\(m.labels.map(\.text))")
        let h = HomeModel.make(events: ev, plan: p, now: t(14, 10), calendar: cal)
        XCTAssertEqual(h.chip(now: t(14, 10), calendar: cal), "next nap about 3:35")
        let target = try XCTUnwrap(m.targets(layout: DayRingLayout(boxWidth: 360), calendar: cal).first { $0.action == .planned(rowID: "n3") })
        XCTAssertEqual(target.label, "Planned nap about 3:35 PM")
        XCTAssertTrue(try XCTUnwrap(PlannedSleepCard(row: n, calendar: cal)).summary.hasPrefix("~3:35 PM"))
        // bedtime too: the ring ends, its badge says and VoiceOver reads the ideal put-down time
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 40), likely: t(19, 10), latest: t(19, 30),
                          gradient: Gradient(cueFrom: t(18, 40), idealDown: t(18, 50), mustDownBy: t(19, 30)))
        let m2 = ring(now: t(14, 10), events: ev, plan: PlanDTO(rows: [n, bed], dayStart: t(7, 5), createdAt: t(7)))
        XCTAssertEqual(m2.end, t(18, 50)); XCTAssertEqual(m2.endAnchor.text, "~6:50 PM")
        XCTAssertEqual(m2.targets(layout: DayRingLayout(boxWidth: 360), calendar: cal).last?.label, "Bedtime about 6:50 PM")
        // a row without a gradient keeps its likely time
        let plain = PlanRow(id: "n4", kind: PlanKind.nap, earliest: t(15, 30), likely: t(15, 45), latest: t(16))
        XCTAssertEqual(DayRingGeometry.plannedNaps(plan: PlanDTO(rows: [plain], createdAt: t(7)), now: t(14)).first?.start, t(15, 45))
    }

    func testAPlannedNapWhoseIdealTimeHasPassedStartsAtNowButKeepsItsTime() throws {
        // ideal 2:00, likely 2:20, now 2:10: the pill starts at the now dot, not behind it; its label and VoiceOver still say ~2:00
        let n = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(13, 50), likely: t(14, 20), latest: t(14, 40),
                        gradient: Gradient(cueFrom: t(13, 45), idealDown: t(14, 0), mustDownBy: t(14, 40), shouldWakeBy: t(15, 30)))
        let p = PlanDTO(rows: [n, PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
        let m = ring(now: t(14, 10), events: [sleep("s1", t(12, 5), t(13, 25))], plan: p)
        let pill = try XCTUnwrap(m.plannedNaps.first)
        XCTAssertEqual(pill.start, t(14, 10), "from now")
        XCTAssertEqual(pill.at, t(14, 0), "its time is still the ideal put-down time")
        XCTAssertEqual(pill.end, t(15, 30))
        XCTAssertTrue(m.labels.contains { $0.style == .planned && $0.text == "~2:00" }, "\(m.labels.map(\.text))")
        let target = try XCTUnwrap(m.targets(layout: DayRingLayout(boxWidth: 360), calendar: cal).first { $0.action == .planned(rowID: "n3") })
        XCTAssertEqual(target.label, "Planned nap about 2:00 PM")
        XCTAssertEqual(try XCTUnwrap(target.arc).lowerBound, m.degrees(at: t(14, 10)), accuracy: 1e-9)
    }

    // MARK: LUL-51: the predicted nap stays on the ring while the plan is redone after Asleep

    /// The morning before the nap starts: nap 1 at 9:00 (no should-wake yet: the planner sets it once the sleep starts), nap 2 at 1:00, nap 3 at 4:00.
    func replanPlan(nap1Wake: Date? = nil, nap1Sleep: String? = nil) -> PlanDTO {
        let n1 = PlanRow(id: "nap-1", kind: PlanKind.nap, earliest: t(8, 45), likely: t(9), latest: t(9, 30),
                         gradient: Gradient(cueFrom: t(8, 40), idealDown: t(9), mustDownBy: t(9, 30), shouldWakeBy: nap1Wake), sleepEventId: nap1Sleep)
        let n2 = PlanRow(id: "nap-2", kind: PlanKind.nap, earliest: t(12, 45), likely: t(13), latest: t(13, 20),
                         gradient: Gradient(cueFrom: t(12, 40), idealDown: t(13), mustDownBy: t(13, 20)))
        let n3 = PlanRow(id: "nap-3", kind: PlanKind.nap, earliest: t(15, 45), likely: t(16), latest: t(16, 20),
                         gradient: Gradient(cueFrom: t(15, 40), idealDown: t(16), mustDownBy: t(16, 20)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        return PlanDTO(rows: [n1, n2, n3, bed], dayStart: t(7), createdAt: t(7))
    }

    func testAnOnTimeNapBeforeTheReplanKeepsItsPredictedPillInPlace() {
        let ev = [sleep("open", t(9), nil)]
        let m = ring(now: t(9, 1), events: ev, plan: replanPlan())
        XCTAssertEqual(m.openSleepExpectedEnd, t(10, 5), "the planned span's end: the same pixels as the dotted pill before Asleep")
        XCTAssertEqual(m.plannedNaps.map(\.id), ["nap-2", "nap-3"], "nap 1 is drawn as the sleep, not twice; the later naps stay")
    }

    func testTheReplannedShouldWakeTakesOverTheMomentItArrives() {
        let ev = [sleep("open", t(9), nil)]
        let m = ring(now: t(9, 1), events: ev, plan: replanPlan(nap1Wake: t(10, 20), nap1Sleep: "open"))
        XCTAssertEqual(m.openSleepExpectedEnd, t(10, 20), "the server's should-wake")
        XCTAssertEqual(m.plannedNaps.map(\.id), ["nap-2", "nap-3"])
    }

    func testALateOrEarlyPutDownBeforeTheReplanProjectsThePlannedLengthFromItsStart() {
        let late = ring(now: t(9, 56), events: [sleep("open", t(9, 55), nil)], plan: replanPlan())
        XCTAssertEqual(late.openSleepExpectedEnd, t(11), "9:55 + 65 min")
        XCTAssertEqual(late.plannedNaps.map(\.id), ["nap-2", "nap-3"])
        let early = ring(now: t(8, 1), events: [sleep("open", t(8), nil)], plan: replanPlan())
        XCTAssertEqual(early.openSleepExpectedEnd, t(9, 5), "8:00 + 65 min")
        XCTAssertEqual(early.plannedNaps.map(\.id), ["nap-2", "nap-3"])
    }

    func testAPutDownNearTheSpansEndNeverLeavesASliver() throws {
        let row = try XCTUnwrap(replanPlan().rows.first)
        // 9:45 is within 45 min of 9:00, but the span ends at 10:05, only 20 min on: the planned length from 9:45 instead
        XCTAssertEqual(DayRingGeometry.openSleepExpectedEnd(open: sleep("open", t(9, 45), nil), row: row), t(10, 50))
        // a minute earlier the span still has more than 20 min: its end
        XCTAssertEqual(DayRingGeometry.openSleepExpectedEnd(open: sleep("open", t(9, 44), nil), row: row), t(10, 5))
        // 45 min before is still on time
        XCTAssertEqual(DayRingGeometry.openSleepExpectedEnd(open: sleep("open", t(8, 15), nil), row: row), t(10, 5))
        // far from the plan (2 h late): the planned length from the put-down
        XCTAssertEqual(DayRingGeometry.openSleepExpectedEnd(open: sleep("open", t(11), nil), row: row), t(12, 5))
    }

    func testNoExpectedEndForNightSleepOrWithoutARow() {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20),
                          gradient: Gradient(idealDown: t(19), shouldWakeBy: t(23)))
        XCTAssertNil(DayRingGeometry.openSleepExpectedEnd(open: sleep("open", t(19), nil), row: bed), "never for bedtime")
        XCTAssertNil(DayRingGeometry.openSleepExpectedEnd(open: sleep("open", t(9), nil), row: nil))
    }

    func testACompletedNapKeepsTheLaterPlannedNapsWhileTheReplanRuns() {
        let m = ring(now: t(10, 5), events: [sleep("done", t(9), t(10))], plan: replanPlan())
        XCTAssertNil(m.openSleepExpectedEnd)
        XCTAssertEqual(m.plannedNaps.map(\.id), ["nap-2", "nap-3"])
    }

    // MARK: Overdue: the coral overrun arc

    /// A put-down past its down-by: a coral arc from the down-by to now, and the put-down window stays on the ring (not the next sleep's).
    func testAnOverdueNapDrawsACoralOverrunAndKeepsItsWindow() {
        XCTAssertNil(ring(now: t(15, 0), events: events(open: false)).overrun, "Nap now: due, not overdue")
        let m = ring(now: t(15, 30), events: events(open: false))
        XCTAssertEqual(m.overrun, t(15, 10)...t(15, 30))
        XCTAssertEqual(m.windows, [DayRingModel.Window(kind: .putDown, opens: t(14, 35), turns: t(14, 55), closes: t(15, 10))], "its window, kept")
        XCTAssertNil(ring(now: t(17, 10), events: events(open: false)).overrun, "2 hours past its down-by: gone")
    }

    /// Asleep past the must-wake: a coral arc from it to now.
    func testASleepPastMustWakeDrawsACoralOverrun() {
        XCTAssertNil(ring(now: t(12, 50), events: events(open: true)).overrun)
        XCTAssertEqual(ring(now: t(13, 30), events: events(open: true)).overrun, t(13, 10)...t(13, 30))
    }

    /// Each palette has its own coral, never the sand of due or the mint of a feed.
    func testEachPaletteHasItsCoral() {
        for p in [RingPalette.day, .night, .light] {
            XCTAssertNotEqual(p.coral, p.sand); XCTAssertNotEqual(p.coral, p.mint)
        }
        XCTAssertNotEqual(RingPalette.night.coral, RingPalette.day.coral, "muted at night")
    }

    /// The overrun is kept on the ring: an overdue time at or after the ring's end draws nothing (never a coral dot on the end anchor),
    /// and one that runs past the end stops there.
    func testTheOverrunIsClampedToTheRing() throws {
        func night(canWake: Date, should: Date, must: Date) -> PlanDTO {
            PlanDTO(rows: [PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                                   gradient: Gradient(canWakeFrom: canWake, shouldWakeBy: should, mustWakeBy: must), sleepEventId: "ns")],
                    dayStart: t(7, 5), createdAt: t(19))
        }
        let ev = [sleep("ns", t(19, 10), nil)]
        let atEnd = ring(now: t(31, 20), events: ev, plan: night(canWake: t(30, 30), should: t(30, 50), must: t(31)))
        XCTAssertTrue(atEnd.isNight); XCTAssertEqual(atEnd.end, t(31))
        XCTAssertNil(atEnd.overrun, "must wake 7:00, the ring ends 7:00: nothing to draw")
        let across = ring(now: t(31, 10), events: ev, plan: night(canWake: t(30, 15), should: t(30, 30), must: t(30, 45)))
        XCTAssertEqual(across.end, t(31))
        XCTAssertEqual(across.overrun, t(30, 45)...t(31), "from must wake 6:45 to the ring's end, not to now")
    }

    // MARK: Overdue colours on the dome: the warm amber accent

    func testTheOverdueEyebrowStopwatchAndChipAreTheWarmAmberAccent() {
        for p in [RingPalette.day, .night, .light] {
            XCTAssertEqual(DayRingCenter.labelColor(.overdue, palette: p), p.overdue)
            XCTAssertEqual(DayRingCenter.labelColor(.due, palette: p), p.sand)
            XCTAssertEqual(DayRingCenter.labelColor(.normal, palette: p), p.text)
            XCTAssertNotEqual(DayRingCenter.labelColor(.overdue, palette: p), p.coral)
            XCTAssertEqual(DayRingCenter.timerColor(isOverdue: true, palette: p), p.overdue)
            XCTAssertEqual(DayRingCenter.timerColor(isOverdue: false, palette: p), p.text)
            XCTAssertEqual(DayRingChip.color(isOverdue: true, windowIsOpen: true, stale: true, palette: p), p.overdue, "overdue wins")
            XCTAssertEqual(DayRingChip.color(isOverdue: false, windowIsOpen: true, stale: false, palette: p), p.sand)
            XCTAssertEqual(DayRingChip.color(isOverdue: false, windowIsOpen: false, stale: true, palette: p), p.sand)
            XCTAssertEqual(DayRingChip.color(isOverdue: false, windowIsOpen: false, stale: false, palette: p), p.text)
        }
    }

    // MARK: Ghosts stay clear of the sun and the moon (TF31)

    func prediction(_ id: String, at: Date, due: Bool = false) -> FeedPrediction {
        FeedPrediction(id: id, method: .bottle, earliest: at.addingTimeInterval(-900), likely: at, latest: at.addingTimeInterval(900), isDueNow: due, at: at)
    }

    func testAGhostAtEitherEndIsClampedClearOfTheEndpointLikeTheBadges() {
        let l = DayRingLayout(boxWidth: 360)
        let lo = DayRingGeometry.startDegrees + l.badgeEndClearance, hi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - l.badgeEndClearance
        var m = ring(now: t(13, 20), events: events(open: false))
        // at the ring's end (bedtime by day; ~7:45 AM sunrise by night) and at its start
        XCTAssertEqual(m.ghostDegrees(prediction("end", at: m.end), layout: l), hi, accuracy: 1e-9)
        XCTAssertEqual(m.ghostDegrees(prediction("past", at: m.end.addingTimeInterval(600)), layout: l), hi, accuracy: 1e-9)
        XCTAssertEqual(m.ghostDegrees(prediction("start", at: m.start), layout: l), lo, accuracy: 1e-9)
        // the same as a logged badge at those times
        XCTAssertEqual(l.markers([DayRingLayout.MarkPoint(id: "x", degrees: m.degrees(at: m.end))]).first?.degrees ?? 0, hi, accuracy: 1e-9)
        // a ghost mid-ring is where its time is
        XCTAssertEqual(m.ghostDegrees(prediction("mid", at: t(15)), layout: l), m.degrees(at: t(15)), accuracy: 1e-9)
        // due now just before the end: pushed past now, but no further than the clearance
        m.now = m.end.addingTimeInterval(-120)
        let due = prediction("due", at: m.now, due: true)
        XCTAssertLessThanOrEqual(m.ghostDegrees(due, layout: l), hi + 1e-9)
        XCTAssertEqual(m.ghostDegrees(due, layout: l), hi, accuracy: 1e-9)
        // due mid-ring keeps its offset after now
        m.now = t(13, 20)
        XCTAssertEqual(m.ghostDegrees(prediction("due-mid", at: m.now, due: true), layout: l), m.degrees(at: m.now) + l.dueGhostOffsetDegrees, accuracy: 1e-9)
    }

    func testTheGhostsTapTargetFollowsItsClampedPlace() throws {
        let l = DayRingLayout(boxWidth: 360)
        var m = ring(now: t(13, 20), events: events(open: false))
        m.predictedFeeds = [prediction("end", at: m.end), prediction("start", at: m.start)]
        let targets = m.predictedTargets(layout: l, calendar: cal)
        XCTAssertEqual(targets.count, 2)
        for (target, f) in zip(targets, m.predictedFeeds) {
            let d = m.ghostDegrees(f, layout: l)
            XCTAssertEqual(target.degrees, d, accuracy: 1e-9)
            let c = l.point(.degrees(d), radius: l.radius)
            XCTAssertEqual(target.center.x, c.x, accuracy: 1e-9); XCTAssertEqual(target.center.y, c.y, accuracy: 1e-9)
            XCTAssertLessThan(target.center.y + l.badgeRadius, l.horizonY, "\(f.id): the whole ghost is above the water")
            XCTAssertEqual(DayRingModel.target(at: c, in: targets, layout: l)?.id, target.id, "\(f.id): tappable")
        }
    }

    // MARK: The centre's numerals: heavy again (TF31)

    func testTheCentreNumeralsAreHeavyAndTheirUnitsSemibold() {
        XCTAssertEqual(DayRingCenter.numeralWeight(increasedContrast: false), .heavy)
        XCTAssertEqual(DayRingCenter.numeralWeight(increasedContrast: true), .black)
        XCTAssertEqual(DayRingCenter.unitWeight(increasedContrast: false), .semibold)
        XCTAssertEqual(DayRingCenter.unitWeight(increasedContrast: true), .bold)
    }

    // MARK: Overdue in the dome: "Nap / overdue by / 45 min", kept inside the arc's chord (TF31 round 2)

    func testAnOverdueTitleSplitsIntoItsSubjectAndOverdueBy() {
        for (title, subject) in [("Dream feed overdue", "Dream feed"), ("Nap overdue", "Nap"), ("Bedtime overdue", "Bedtime"), ("Feed overdue", "Feed"),
                                 ("Nap Overdue", "Nap")] {
            let h = DayRingCenter.displayHeader(for: title)
            XCTAssertEqual(h.title, subject, title); XCTAssertEqual(h.subtitle, "overdue by", title)
        }
        // LUL-70 #9: "Must wake" is late too: its subject over "overdue by"
        let must = DayRingCenter.displayHeader(for: "Must wake")
        XCTAssertEqual(must.title, "Must wake"); XCTAssertEqual(must.subtitle, "overdue by")
        for title in ["Nap in", "Awake", "Feed now", "Dream feed now", "Wake in", "Overdue", "Must wake by"] {
            let h = DayRingCenter.displayHeader(for: title)
            XCTAssertEqual(h.title, title); XCTAssertNil(h.subtitle, title)
        }
    }

    func testTheEyebrowAndThePillStayInsideTheDomesChord() {
        for side in [230.0, 362, 760] {
            let w = CGFloat(side), l = DayRingLayout(boxWidth: w)
            XCTAssertEqual(DayRingCenter.eyebrowMaxWidth(side: w), 0.46 * w, accuracy: 1e-9)
            XCTAssertEqual(DayRingChip.maxWidth(side: w), 0.56 * w, accuracy: 1e-9)
            XCTAssertEqual(DayRingChip.fontSize(side: w), 0.035 * w, accuracy: 1e-9)
            XCTAssertEqual(DayRingChip.padding(layout: l).horizontal, 9 * l.u, accuracy: 1e-9)
            XCTAssertEqual(DayRingChip.padding(layout: l).vertical, 4.5 * l.u, accuracy: 1e-9)
            // the pill at the bottom of the centre block (about 205 u) fits the chord inside the track there, with room on each side
            let y = l.centerBlockPosition.y + 55 * l.u, inner = l.radius - l.trackWidth / 2
            let chord = 2 * sqrt(max(0, inner * inner - (y - l.center.y) * (y - l.center.y)))
            XCTAssertLessThan(DayRingChip.maxWidth(side: w) + 2 * 20 * l.u, chord, "\(side): 20 u clear of the track each side")
            // and the eyebrow near the top of the block (about 105 u)
            let ey = l.centerBlockPosition.y - 50 * l.u
            let echord = 2 * sqrt(max(0, inner * inner - (ey - l.center.y) * (ey - l.center.y)))
            XCTAssertLessThan(DayRingCenter.eyebrowMaxWidth(side: w) + 2 * 20 * l.u, echord, "\(side): the eyebrow")
        }
    }
}

// MARK: LUL-46: the night ring's morning wake arc comes from the bedtime row

extension DayRingModelTests {
    func testTheNightRingShowsTheBedtimeMorningWindowBeforeAndAfterAnOvernightFeed() {
        let g = Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(29, 30), shouldWakeBy: t(30, 45), mustWakeBy: t(31, 30))
        let p = PlanDTO(rows: [PlanRow(id: "bedtime", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20), gradient: g, sleepEventId: "n1")],
                        dayStart: t(7, 5), createdAt: t(19))
        let morning = DayRingModel.Window(kind: .wake, opens: t(29, 30), turns: t(30, 45), closes: t(31, 30))
        let before = ring(now: t(26), events: [sleep("n1", t(19, 10), nil)], plan: p)
        XCTAssertTrue(before.isNight)
        XCTAssertEqual(before.windows, [morning], "the first sleep of the night")
        let resettled = [sleep("n1", t(19, 10), t(26, 40)), feed("f1", t(26, 45)), sleep("n2", t(27, 5), nil)]
        let after = ring(now: t(28, 35), events: resettled, plan: p)
        XCTAssertTrue(after.isNight)
        XCTAssertEqual(after.windows, [morning], "the re-settle after the feed keeps the bedtime row's morning")
    }
}
