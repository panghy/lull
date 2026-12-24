import SwiftUI
import XCTest
@testable import Lull

/// LUL-138 (Option A) & LUL-165: past must-wake (both daytime naps and morning wake), the Live Activity clock counts up
/// from the must-wake time (not the sleep's start) with a `"late"` suffix on Lock Screen and Dynamic Island,
/// keeps `"Wake now"` + `"Was due <time>"`, and speaks `"Wake now, due now, was due at <time>."` in the first 60 s
/// and `"Wake now, <duration> late, was due at <time>."` from 60 s onward.
/// Home's `RingCentre.spoken` shares the `< 60 s` `"due now"` rule (LUL-165).
/// Before must-wake and when the plan has no must-wake time, everything stays unchanged.
@MainActor final class Lul138MustWakeLateTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul138MustWakeLateTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    func sleep(_ id: String, _ s: Date, _ e: Date? = nil) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s)
    }
    func ev(_ type: String, _ at: Date, _ p: [String: JSONValue] = [:]) -> EventDTO {
        EventDTO(type: type, start: at, end: at, payload: p, updatedAt: at)
    }
    func napRow(_ id: String = "n1", ideal: Date, must: Date?, should: Date? = nil, mustWake: Date? = nil,
                canWake: Date? = nil, kind: String = PlanKind.nap) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: ideal.addingTimeInterval(-600), likely: ideal,
                latest: ideal.addingTimeInterval(900),
                gradient: Gradient(cueFrom: ideal.addingTimeInterval(-900), idealDown: ideal, mustDownBy: must,
                                   canWakeFrom: canWake, shouldWakeBy: should, mustWakeBy: mustWake))
    }
    func project(_ rows: [PlanRow], _ events: [EventDTO], at now: Date, isNight: Bool = false,
                 nightStartedAt: Date? = nil) -> State? {
        LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: true,
            plan: PlanDTO(rows: rows, dayStart: t(7), createdAt: t(7)),
            events: events, now: now, isNight: isNight, nightStartedAt: nightStartedAt, calendar: cal
        ))
    }

    // MARK: 1. Nap past must-wake

    func testNapPastMustWakeCountsFromMustWakeWithLateSuffix() throws {
        let sleepStart = t(9, 20)
        let shouldWake = t(10, 36)
        let mustWake = t(10, 56)
        let row = napRow(ideal: t(9, 15), must: t(9, 30), should: shouldWake, mustWake: mustWake, canWake: t(10, 15))
        let nap = sleep("s1", sleepStart)

        let now6m = t(11, 2)
        let s = try XCTUnwrap(project([row], [nap], at: now6m))
        XCTAssertEqual(s.phaseKind, .napMustWake)
        XCTAssertEqual(s.target, .wakeNow)
        XCTAssertEqual(s.targetTimeAt, sec(mustWake))
        XCTAssertEqual(s.startedAt, sec(sleepStart))
        XCTAssertNil(s.isNight)
        XCTAssertNil(s.windowStartAt)
        XCTAssertNil(s.windowEndAt)

        let full = LullActivityPresentation(babyId: "b", style: .full, state: s, now: now6m, calendar: cal)
        XCTAssertEqual(full.phaseLabel, "Wake now")
        XCTAssertEqual(full.targetLabel, "Was due 10:56 AM")
        XCTAssertEqual(full.islandTargetLabel, "Was due 10:56 AM")
        XCTAssertEqual(full.tint, .overdue)
        XCTAssertEqual(full.clockColor, LullPalette.overdue)
        XCTAssertEqual(full.clock, .countUp(from: mustWake), "counts up from must-wake time, not sleep start")
        XCTAssertEqual(full.clockSuffix, "late")
        XCTAssertEqual(full.islandTimer, .countUp(from: mustWake))
        XCTAssertNil(full.elapsed, "status line stays 'Was due 10:56 AM' without prepending 'Asleep ...'")
        XCTAssertEqual(full.track, .solid)
        XCTAssertEqual(full.islandTrack, .halo)
        XCTAssertEqual(full.pills.map(\.title), ["Push 10 min", "Awake"])
        XCTAssertEqual(full.accessibilityLabel, "Theo, Wake now, 6 minutes late, was due at 10:56 AM.")

        // 1h 12m past must-wake
        let now1h12 = t(12, 8)
        let overHour = LullActivityPresentation(babyId: "b", style: .full, state: s, now: now1h12, calendar: cal)
        XCTAssertEqual(overHour.clock, .countUp(from: mustWake))
        XCTAssertEqual(overHour.clockSuffix, "late")
        XCTAssertEqual(overHour.accessibilityLabel, "Theo, Wake now, 1 hour 12 minutes late, was due at 10:56 AM.")

        // Compact style keeps compact target time but full VoiceOver
        let compact = LullActivityPresentation(babyId: "b", style: .compact, state: s, now: now6m, calendar: cal)
        XCTAssertEqual(compact.targetLabel, "Was due 10:56a")
        XCTAssertEqual(compact.clock, .countUp(from: mustWake))
        XCTAssertEqual(compact.clockSuffix, "late")
        XCTAssertEqual(compact.accessibilityLabel, full.accessibilityLabel)
    }

    // MARK: 2. Morning wake past must-wake

    func testMorningWakePastMustWakeCountsFromMorningMustWake() throws {
        let nightStart = t(19, 5, day: 11)
        let morningShould = t(6, 30, day: 12)
        let morningMust = t(7, 0, day: 12)
        let bed = napRow("bed", ideal: t(19, 0, day: 11), must: t(19, 15, day: 11),
                         should: morningShould, mustWake: morningMust, canWake: t(6, 0, day: 12),
                         kind: PlanKind.bedtime)
        let night = sleep("n1", nightStart)

        let now15m = t(7, 15, day: 12)
        let s = try XCTUnwrap(project([bed], [night], at: now15m, isNight: true, nightStartedAt: nightStart))
        XCTAssertEqual(s.phaseKind, .napMustWake)
        XCTAssertEqual(s.isNight, true)
        XCTAssertEqual(s.target, .wakeNow)
        XCTAssertEqual(s.targetTimeAt, sec(morningMust))
        XCTAssertEqual(s.startedAt, sec(nightStart))

        let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: now15m, calendar: cal)
        XCTAssertEqual(p.phaseLabel, "Wake now")
        XCTAssertEqual(p.targetLabel, "Was due 7:00 AM")
        XCTAssertEqual(p.islandTargetLabel, "Was due 7:00 AM")
        XCTAssertEqual(p.tint, .overdue)
        XCTAssertEqual(p.clock, .countUp(from: morningMust), "counts from morning must-wake, not 12h overnight start")
        XCTAssertEqual(p.clockSuffix, "late")
        XCTAssertEqual(p.islandTimer, .countUp(from: morningMust))
        XCTAssertNil(p.elapsed)
        XCTAssertEqual(p.track, .solid)
        XCTAssertTrue(p.pills[1].request.isNight, "Awake stays Up for the day")
        XCTAssertEqual(p.accessibilityLabel, "Theo, Wake now, 15 minutes late, was due at 7:00 AM.")

        // Multi-segment night (night waking + back to sleep): still anchors on bedtime row's morning must-wake
        let first = sleep("n1", nightStart, t(3, 0, day: 12))
        let second = sleep("n2", t(3, 10, day: 12))
        let segmented = try XCTUnwrap(project([bed], [first, second], at: now15m, isNight: true, nightStartedAt: nightStart))
        let segPres = LullActivityPresentation(babyId: "b", style: .full, state: segmented, now: now15m, calendar: cal)
        XCTAssertEqual(segPres.clock, .countUp(from: morningMust))
        XCTAssertEqual(segPres.clockSuffix, "late")
        XCTAssertEqual(segPres.targetLabel, "Was due 7:00 AM")
    }

    // MARK: 3. Before must-wake (unchanged)

    func testBeforeMustWakeIsUnchanged() throws {
        let sleepStart = t(9, 20)
        let shouldWake = t(10, 36)
        let mustWake = t(10, 56)
        let row = napRow(ideal: t(9, 15), must: t(9, 30), should: shouldWake, mustWake: mustWake, canWake: t(10, 15))
        let nap = sleep("s1", sleepStart)

        // Plain nap (before wake lead)
        let calmState = try XCTUnwrap(project([row], [nap], at: t(9, 25)))
        let calm = LullActivityPresentation(babyId: "b", style: .full, state: calmState, now: t(9, 25), calendar: cal)
        XCTAssertEqual(calmState.phaseKind, .nap)
        XCTAssertEqual(calm.clock, .countUp(from: sleepStart))
        XCTAssertNil(calm.clockSuffix)

        // Wake soon (before ideal wake)
        let soonState = try XCTUnwrap(project([row], [nap], at: t(10, 10)))
        let soon = LullActivityPresentation(babyId: "b", style: .full, state: soonState, now: t(10, 10), calendar: cal)
        XCTAssertEqual(soonState.phaseKind, .napWakeSoon)
        XCTAssertEqual(soon.clock, .countDown(to: shouldWake))
        XCTAssertNil(soon.clockSuffix)
        XCTAssertEqual(soon.elapsed, LullActivityPresentation.Elapsed(word: "Asleep", since: sleepStart))

        // Time to wake (between shouldWakeBy and mustWakeBy)
        let shouldState = try XCTUnwrap(project([row], [nap], at: t(10, 45)))
        let should = LullActivityPresentation(babyId: "b", style: .full, state: shouldState, now: t(10, 45), calendar: cal)
        XCTAssertEqual(shouldState.phaseKind, .napShouldWake)
        XCTAssertEqual(should.phaseLabel, "Time to wake")
        XCTAssertEqual(should.clock, .countDown(to: mustWake))
        XCTAssertNil(should.clockSuffix)
        XCTAssertEqual(should.targetLabel, "Wake by 10:56 AM")
        XCTAssertEqual(should.elapsed, LullActivityPresentation.Elapsed(word: "Asleep", since: sleepStart))
        XCTAssertEqual(should.accessibilityLabel, "Theo, Time to wake, 11 minutes left, wake by 10:56 AM, asleep for 1 hour 25 minutes")

        // Morning wake before morning must-wake
        let nightStart = t(19, 5, day: 11)
        let bed = napRow("bed", ideal: t(19, 0, day: 11), must: t(19, 15, day: 11),
                         should: t(6, 30, day: 12), mustWake: t(7, 0, day: 12), kind: PlanKind.bedtime)
        let night = sleep("n1", nightStart)
        let morningShouldState = try XCTUnwrap(project([bed], [night], at: t(6, 40, day: 12), isNight: true, nightStartedAt: nightStart))
        let morningShould = LullActivityPresentation(babyId: "b", style: .full, state: morningShouldState, now: t(6, 40, day: 12), calendar: cal)
        XCTAssertEqual(morningShouldState.phaseKind, .napShouldWake)
        XCTAssertEqual(morningShould.clock, .countDown(to: t(7, 0, day: 12)))
        XCTAssertNil(morningShould.clockSuffix)
        XCTAssertEqual(morningShould.targetLabel, "Wake by 7:00 AM")

        // Snoozed past must-wake stays a countdown to snooze end without "late"
        let snooze = ev(EventKind.decision, t(10, 57), ["choice": "ten_more", "sleepId": "s1"])
        let snoozedState = try XCTUnwrap(project([row], [nap, snooze], at: t(11, 2)))
        let snoozed = LullActivityPresentation(babyId: "b", style: .full, state: snoozedState, now: t(11, 2), calendar: cal)
        XCTAssertEqual(snoozedState.phaseKind, .nap)
        XCTAssertEqual(snoozed.clock, .countDown(to: t(11, 7)))
        XCTAssertNil(snoozed.clockSuffix)
    }

    // MARK: 4. No must-wake in plan (unchanged)

    func testNoMustWakeInPlanIsUnchanged() throws {
        let sleepStart = t(9, 20)
        let nap = sleep("s1", sleepStart)

        // Nap with shouldWakeBy only (no mustWakeBy)
        let shouldOnlyRow = napRow(ideal: t(9, 15), must: t(9, 30), should: t(10, 36), mustWake: nil)
        let shouldOnlyState = try XCTUnwrap(project([shouldOnlyRow], [nap], at: t(11, 2)))
        let shouldOnly = LullActivityPresentation(babyId: "b", style: .full, state: shouldOnlyState, now: t(11, 2), calendar: cal)
        XCTAssertEqual(shouldOnlyState.phaseKind, .napShouldWake)
        XCTAssertEqual(shouldOnly.phaseLabel, "Time to wake")
        XCTAssertEqual(shouldOnly.clock, .countUp(from: sleepStart))
        XCTAssertNil(shouldOnly.clockSuffix)
        XCTAssertEqual(shouldOnly.targetLabel, "Wake by 10:36 AM")

        // Nap with canWakeFrom only (open wake, no mustWakeBy)
        let openRow = napRow(ideal: t(9, 15), must: t(9, 30), canWake: t(10, 0))
        let openState = try XCTUnwrap(project([openRow], [nap], at: t(11, 2)))
        let open = LullActivityPresentation(babyId: "b", style: .full, state: openState, now: t(11, 2), calendar: cal)
        XCTAssertEqual(openState.phaseKind, .napWakeOpen)
        XCTAssertEqual(open.clock, .countUp(from: sleepStart))
        XCTAssertNil(open.clockSuffix)
        XCTAssertEqual(open.targetLabel, "Can wake anytime")

        // Nap with no plan row at all
        let noPlanState = try XCTUnwrap(project([], [nap], at: t(11, 2)))
        let noPlan = LullActivityPresentation(babyId: "b", style: .full, state: noPlanState, now: t(11, 2), calendar: cal)
        XCTAssertEqual(noPlanState.phaseKind, .nap)
        XCTAssertEqual(noPlan.clock, .countUp(from: sleepStart))
        XCTAssertNil(noPlan.clockSuffix)

        // Morning wake with shouldWakeBy only (no mustWakeBy)
        let nightStart = t(19, 5, day: 11)
        let bedNoMust = napRow("bed", ideal: t(19, 0, day: 11), must: t(19, 15, day: 11),
                               should: t(6, 30, day: 12), mustWake: nil, kind: PlanKind.bedtime)
        let morningNoMustState = try XCTUnwrap(project([bedNoMust], [sleep("n1", nightStart)], at: t(7, 15, day: 12),
                                                       isNight: true, nightStartedAt: nightStart))
        let morningNoMust = LullActivityPresentation(babyId: "b", style: .full, state: morningNoMustState,
                                                     now: t(7, 15, day: 12), calendar: cal)
        XCTAssertEqual(morningNoMustState.phaseKind, .napShouldWake)
        XCTAssertEqual(morningNoMust.clock, .countUp(from: nightStart))
        XCTAssertNil(morningNoMust.clockSuffix)
        XCTAssertEqual(morningNoMust.targetLabel, "Wake by 6:30 AM")

        // Defensive: napMustWake state missing targetTimeAt falls back to sleep start with no "late" suffix
        var noTarget = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .napMustWake)
        noTarget.startedAt = sec(sleepStart)
        noTarget.targetKind = LullActivityTargetKind.wakeNow.rawValue
        let fallback = LullActivityPresentation(babyId: "b", style: .full, state: noTarget, now: t(11, 2), calendar: cal)
        XCTAssertEqual(fallback.clock, .countUp(from: sleepStart))
        XCTAssertNil(fallback.clockSuffix)
        XCTAssertFalse(fallback.accessibilityLabel.contains("late"), fallback.accessibilityLabel)
    }

    // MARK: 5. VoiceOver label (< 60 s "due now", 6 min, singular, hour forms, 24h)

    func testVoiceOverLateFormsAndHourSingularVariants() {
        let mustWake = t(10, 56)
        var s = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .napMustWake)
        s.openEventId = "s1"
        s.planRowId = "nap-1"
        s.startedAt = sec(t(9, 20))
        s.targetKind = LullActivityTargetKind.wakeNow.rawValue
        s.targetTimeAt = sec(mustWake)

        let cases: [(offsetSeconds: Int, expectedPhrase: String)] = [
            (0, "Wake now, due now, was due at 10:56 AM."),
            (30, "Wake now, due now, was due at 10:56 AM."),
            (59, "Wake now, due now, was due at 10:56 AM."),
            (60, "Wake now, 1 minute late, was due at 10:56 AM."),
            (90, "Wake now, 1 minute late, was due at 10:56 AM."),
            (360, "Wake now, 6 minutes late, was due at 10:56 AM."),
            (405, "Wake now, 6 minutes late, was due at 10:56 AM."),
            (3600, "Wake now, 1 hour late, was due at 10:56 AM."),
            (3660, "Wake now, 1 hour 1 minute late, was due at 10:56 AM."),
            (4320, "Wake now, 1 hour 12 minutes late, was due at 10:56 AM."),
            (7200, "Wake now, 2 hours late, was due at 10:56 AM."),
            (7260, "Wake now, 2 hours 1 minute late, was due at 10:56 AM."),
        ]

        for (offset, expected) in cases {
            let now = mustWake.addingTimeInterval(Double(offset))
            let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: now, calendar: cal)
            XCTAssertEqual(p.accessibilityLabel, "Theo, \(expected)", "\(offset)s")
            XCTAssertFalse(p.accessibilityLabel.contains("0 minutes late"), "\(offset)s")
            XCTAssertFalse(p.accessibilityLabel.contains("under a minute"), "\(offset)s")
            XCTAssertFalse(p.accessibilityLabel.contains("less than a minute"), "\(offset)s")
            let nameless = LullActivityPresentation.spoken(
                name: nil, phaseLabel: p.phaseLabel, clock: p.clock, target: p.targetLabel,
                undo: nil, phase: .napMustWake, state: s, now: now, calendar: cal
            )
            XCTAssertEqual(nameless, expected, "nameless \(offset)s")
            // Never reads raw timer digits like "6:00"
            XCTAssertNil(p.accessibilityLabel.range(of: #"\b\d+:\d\d:\d\d\b|\b\d+:\d\d\b(?! ?[AP]M)"#, options: .regularExpression),
                         "\(offset)s: no timer digits in \(p.accessibilityLabel)")
        }

        // 24-hour clock format
        Fmt.use24hOverride = true
        let p24 = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(11, 2), calendar: cal)
        XCTAssertEqual(p24.targetLabel, "Was due 10:56")
        XCTAssertEqual(p24.accessibilityLabel, "Theo, Wake now, 6 minutes late, was due at 10:56.")
    }

    // MARK: 6. Lock Screen + Dynamic Island (compact & expanded) wiring

    func testLockScreenAndDynamicIslandWireLateClockSuffix() throws {
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let widgets = try source("LullWidgets/LullWidgets.swift")

        XCTAssertTrue(views.contains("suffix: p.clockSuffix"), "Lock Screen and compact Island wire clockSuffix")
        XCTAssertTrue(widgets.contains("suffix: p.undo == nil ? p.clockSuffix : nil"),
                      "Expanded Dynamic Island trailing wires clockSuffix")
        XCTAssertGreaterThanOrEqual(LullActivityClockText.lateCountUpSpan, LiveActivityProjection.activeStale)
        XCTAssertGreaterThanOrEqual(LullActivityClockText.lateCountUpSpan, LiveActivityProjection.morningOverrun)
        XCTAssertLessThan(LullActivityClockText.lateCountUpSpan, 10 * 3600)

        let now = Date()
        var s = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .napMustWake)
        s.openEventId = "s1"
        s.planRowId = "nap-1"
        s.startedAt = sec(now.addingTimeInterval(-96 * 60))
        s.targetKind = LullActivityTargetKind.wakeNow.rawValue
        s.targetTimeAt = sec(now.addingTimeInterval(-6 * 60))
        let p6 = LullActivityPresentation(babyId: "b", style: .full, state: s, now: now, calendar: cal)

        let lockSize = UIHostingController(rootView: AnyView(LullLockScreenCard(p: p6).frame(width: 370)))
            .sizeThatFits(in: CGSize(width: 370, height: 2000))
        XCTAssertGreaterThan(lockSize.height, 0)

        let compactWidth = UIHostingController(rootView: AnyView(LullIslandCompactTrailing(p: p6)))
            .sizeThatFits(in: CGSize(width: 2000, height: 200)).width
        let shortPin = UIHostingController(rootView: AnyView(Text(LullIslandTimerText.shortPlaceholder)
            .font(LullIslandTimerText.font).monospacedDigit().lineLimit(1)))
            .sizeThatFits(in: CGSize(width: 2000, height: 200)).width
        XCTAssertGreaterThan(compactWidth, shortPin, "late compact trailing includes the 'late' suffix")
        XCTAssertLessThanOrEqual(compactWidth, 80, "late compact trailing stays compact for scaling inside the Island slot")
    }

    // MARK: 7. LUL-165 Home RingCentre parity (< 60 s speaks "due now")

    func testHomeRingCentreOverdueSpeaksDueNowUnderSixtySeconds() {
        let sleepStart = t(9, 20)
        let shouldWake = t(10, 36)
        let mustWake = t(10, 56)
        let row = napRow(ideal: t(9, 15), must: t(9, 30), should: shouldWake, mustWake: mustWake, canWake: t(10, 15))
        let plan = PlanDTO(rows: [row], dayStart: t(7), createdAt: t(7))
        let events = [sleep("s1", sleepStart)]

        // 0 s and 45 s past must-wake -> "Must wake, due now, ..." (never "0 minutes late")
        for s in [0, 45, 59] {
            let now = t(10, 56, s)
            let h = HomeModel.make(events: events, plan: plan, now: now, calendar: cal)
            let c = RingCentre(home: h, plan: plan, now: now, calendar: cal, feeds: [])
            XCTAssertEqual(c.label, "Must wake", "\(s)s")
            XCTAssertEqual(c.tone, .overdue, "\(s)s")
            XCTAssertEqual(c.seconds, 0, "\(s)s")
            XCTAssertEqual(c.spoken, "Must wake, due now, was due 10:56, asleep for 1 hour 36 minutes", "\(s)s")
            XCTAssertFalse(c.spoken.contains("0 minutes late"), "\(s)s: \(c.spoken)")
        }

        // >= 60 s past must-wake -> keeps "<duration> late"
        let now6m = t(11, 2)
        let h6 = HomeModel.make(events: events, plan: plan, now: now6m, calendar: cal)
        let c6 = RingCentre(home: h6, plan: plan, now: now6m, calendar: cal, feeds: [])
        XCTAssertEqual(c6.spoken, "Must wake, 6 minutes late, was due 10:56, asleep for 1 hour 42 minutes")
    }
}
