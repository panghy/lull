import XCTest
@testable import Lull

/// LUL-49: a dream feed belongs to the night. During a 9:00 AM nap (or awake by day) the widgets and Home's ring centre never name, count
/// down to or call due tonight's 10:30 PM dream feed; the night sleep keeps "Dream feed ~10:30p", "Dream feed in" and "Dream feed now".
@MainActor final class Lul49DreamFeedNightOnlyTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    let theo = "9b1d2c3e-0000-4000-8000-0000000000b1"
    var info: BabyDTO { BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: [], dreamFeed: .open) }

    func sleep(_ id: String, _ s: Date, _ e: Date? = nil) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func dreamRow(at likely: Date? = nil) -> PlanRow {
        let l = likely ?? t(22, 30)
        return PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: l.addingTimeInterval(-1800), likely: l, latest: l.addingTimeInterval(1800))
    }
    /// Tonight's bedtime (7 PM) and a dream feed (10:30 PM by default); no daytime regular feed.
    func plan(dreamAt: Date? = nil) -> PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: [bed, dreamRow(at: dreamAt)], dayStart: t(7), createdAt: t(7))
    }
    /// A 9:00 AM nap, still going.
    var morningNap: [EventDTO] { [sleep("nap", t(9))] }
    /// Asleep for the night since 7:05 PM.
    var night: [EventDTO] { [sleep("nap", t(9), t(10)), sleep("n1", t(19, 5))] }

    func build(_ events: [EventDTO], plan p: PlanDTO? = nil, now: Date) -> WidgetBabySnapshot {
        WidgetSnapshotBuilder.baby(info: info, colorIndex: 2, events: events, plan: p ?? plan(), now: now, calendar: cal)
    }
    func disp(_ b: WidgetBabySnapshot, _ now: Date, updated: Date) -> WidgetDisplay { WidgetDisplay(baby: b, updatedAt: updated, now: now, calendar: cal) }
    func home(_ events: [EventDTO], plan p: PlanDTO, now: Date) -> HomeModel { HomeModel.make(events: events, plan: p, now: now, calendar: cal) }
    func centre(_ events: [EventDTO], plan p: PlanDTO? = nil, now: Date, knownFeeds: Bool = true) -> RingCentre {
        let p = p ?? plan(), h = home(events, plan: p, now: now)
        let feeds = knownFeeds ? FeedPrediction.list(plan: p, events: events, home: h, now: now) : nil
        return RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: feeds)
    }

    // MARK: 1. Widgets: 9:00 AM morning nap

    func testBuilderLeavesTonightsDreamFeedOutOfAMorningNap() {
        XCTAssertFalse(home(morningNap, plan: plan(), now: t(9, 30)).isNight, "fixture: the 9 AM nap is a daytime nap")
        for now in [t(9, 5), t(9, 30), t(10, 30)] {
            let b = build(morningNap, now: now)
            XCTAssertEqual(b.phase, "asleep")
            XCTAssertFalse(b.isNight)
            XCTAssertNil(b.nextFeedAt, "\(now)"); XCTAssertNil(b.nextFeedIsDream); XCTAssertNil(b.nextFeedLabel)
            XCTAssertNil(b.nextFeedWindowEndAt)
            let d = disp(b, now, updated: now)
            XCTAssertEqual(d.phaseLabel, "Asleep"); XCTAssertNil(d.nextFeedLine)
        }
    }

    func testBuilderLeavesTheDreamFeedOutWhileAwakeByDay() {
        let b = build([sleep("n0", t(19, 30).addingTimeInterval(-86400), t(6, 30))], now: t(12))
        XCTAssertFalse(b.isNight)
        XCTAssertNil(b.nextFeedLabel); XCTAssertNil(b.nextFeedIsDream)
        // a regular daytime feed still shows
        var p = plan(); p.rows.append(PlanRow(id: "f1", kind: PlanKind.feed, earliest: t(13, 30), likely: t(14), latest: t(14, 30)))
        XCTAssertEqual(build([sleep("n0", t(19, 30).addingTimeInterval(-86400), t(6, 30))], plan: p, now: t(12)).nextFeedLabel, "Next ~2:00p")
    }

    func testAStaleSnapshotWithADreamFeedByDayShowsACleanAsleep() {
        // a file written by an older build: a daytime nap with tonight's dream feed in it
        let b = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "asleep", isNight: false, startedAt: sec(t(9)),
                                   nextFeedLabel: "Dream feed ~10:30p", nextFeedAt: sec(t(22, 30)), nextFeedWindowEndAt: sec(t(23).addingTimeInterval(7200)), nextFeedIsDream: true)
        let d = disp(b, t(9, 30), updated: t(9, 5))
        XCTAssertEqual(d.kind, .asleep); XCTAssertEqual(d.phaseLabel, "Asleep"); XCTAssertEqual(d.symbol, "moon.zzz.fill")
        XCTAssertNil(d.nextFeedLine, "never \"Dream feed ~10:30p\" over a morning nap")
        // its time within the hour, or due: still no dream feed hero by day
        var soon = b; soon.nextFeedAt = sec(t(10)); soon.nextFeedWindowEndAt = sec(t(12))
        XCTAssertEqual(disp(soon, t(9, 30), updated: t(9, 5)).phaseLabel, "Asleep")
        XCTAssertEqual(disp(soon, t(10, 5), updated: t(9, 5)).phaseLabel, "Asleep")
        XCTAssertNil(disp(soon, t(10, 5), updated: t(9, 5)).nextFeedLine)
        // awake by day, too
        var awake = soon; awake.phase = "awake"
        XCTAssertFalse(disp(awake, t(9, 30), updated: t(9, 5)).phaseLabel.hasPrefix("Dream feed"))
        XCTAssertFalse(disp(awake, t(10, 5), updated: t(9, 5)).phaseLabel.hasPrefix("Dream feed"))
    }

    // MARK: 2. Widgets: the night sleep regression

    func testTheNightSleepStillShowsTheDreamFeedOnTheWidget() {
        let b = build(night, now: t(20))
        XCTAssertTrue(b.isNight)
        XCTAssertEqual(b.nextFeedLabel, "Dream feed ~10:30p"); XCTAssertEqual(b.nextFeedIsDream, true); XCTAssertEqual(b.nextFeedAt, sec(t(22, 30)))
        XCTAssertEqual(disp(b, t(20), updated: t(20)).nextFeedLine, "Dream feed ~10:30p")
        let soon = disp(b, t(21, 45), updated: t(20))
        XCTAssertEqual(soon.phaseLabel, "Dream feed in"); XCTAssertEqual(soon.clock, .countDown(to: t(22, 30)))
        XCTAssertEqual(disp(b, t(22, 30), updated: t(20)).phaseLabel, "Dream feed now")
        XCTAssertEqual(disp(build(night, now: t(21, 45)), t(21, 45), updated: t(21, 45)).phaseLabel, "Dream feed in")
        XCTAssertEqual(disp(build(night, now: t(22, 30)), t(22, 30), updated: t(22, 30)).phaseLabel, "Dream feed now")
    }

    // MARK: 3. Home's ring centre

    func testTheRingCentreNeverCountsDownToADreamFeedDuringADaytimeNap() {
        // a dream feed row at 9:45 AM (as a stale or odd plan could hold): a 9:00 AM nap is no night
        let odd = plan(dreamAt: t(9, 45))
        XCTAssertFalse(home(morningNap, plan: odd, now: t(9, 30)).isNight)
        for known in [true, false] {
            let soon = centre(morningNap, plan: odd, now: t(9, 30), knownFeeds: known)
            XCTAssertFalse(soon.label.hasPrefix("Dream feed"), "feeds known \(known): \(soon.label)")
            XCTAssertEqual(soon.label, "Asleep for")
            let due = centre(morningNap, plan: odd, now: t(9, 50), knownFeeds: known)
            XCTAssertFalse(due.label.hasPrefix("Dream feed"), "feeds known \(known): \(due.label)"); XCTAssertFalse(due.isDue)
        }
        XCTAssertFalse(RingCentre.events(home: home(morningNap, plan: odd, now: t(9, 30)), plan: odd, calendar: cal).contains { $0.dreamFeedRowID != nil })
    }

    func testTheRingCentreNeverCountsDownToADreamFeedWhileAwakeByDay() {
        let odd = plan(dreamAt: t(12, 30)), ev = [sleep("n0", t(19, 30).addingTimeInterval(-86400), t(6, 30))]
        XCTAssertFalse(centre(ev, plan: odd, now: t(12)).label.hasPrefix("Dream feed"))
        XCTAssertFalse(centre(ev, plan: odd, now: t(12, 35)).label.hasPrefix("Dream feed"))
    }

    func testTheRingCentreKeepsTheDreamFeedAtNight() {
        XCTAssertTrue(home(night, plan: plan(), now: t(21, 45)).isNight)
        for known in [true, false] {
            let soon = centre(night, now: t(21, 45), knownFeeds: known)
            XCTAssertEqual(soon.label, "Dream feed in", "feeds known \(known)"); XCTAssertEqual(soon.seconds, 45 * 60)
        }
        let due = centre(night, now: t(22, 30))
        XCTAssertEqual(due.label, "Dream feed now"); XCTAssertTrue(due.isDue)
        XCTAssertTrue(RingCentre.events(home: home(night, plan: plan(), now: t(21)), plan: plan(), calendar: cal).contains { $0.dreamFeedRowID == "df" })
    }

    // MARK: 4. PR #287 review: no timeline boundary, no active feed for a dream feed by day

    func testAStaleDreamFeedByDayAddsNoTimelineBoundaryAndNoActiveFeed() {
        let b = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "asleep", isNight: false, startedAt: sec(t(9)),
                                   nextFeedLabel: "Dream feed ~10:30a", nextFeedAt: sec(t(10, 30)), nextFeedWindowEndAt: sec(t(12)), nextFeedIsDream: true)
        let updated = t(9, 5)
        XCTAssertEqual(WidgetDisplay.boundaries(b, updatedAt: updated, now: t(9, 10)), [WidgetDisplay.staleDate(b, updatedAt: updated)], "only the stale date")
        XCTAssertNil(WidgetDisplay.activeFeed(b, now: t(10, 0)))
        XCTAssertNil(WidgetDisplay.activeFeed(b, now: t(10, 40)))
        // by night the same feed is a boundary and an active feed
        var night = b; night.isNight = true
        XCTAssertTrue(WidgetDisplay.boundaries(night, updatedAt: updated, now: t(9, 10)).contains(t(10, 30)))
        XCTAssertNotNil(WidgetDisplay.activeFeed(night, now: t(10, 0)))
    }

    func testTheHeadlineAndChipNeverNameADreamFeedByDay() {
        let odd = plan(dreamAt: t(12, 30)), ev = [sleep("n0", t(19, 30).addingTimeInterval(-86400), t(6, 30))]
        let h = home(ev, plan: odd, now: t(12)), fs = FeedPrediction.list(plan: odd, events: ev, home: h, now: t(12))
        XCTAssertFalse(h.isNight)
        let line = h.headlineLine(now: t(12), calendar: cal, plan: odd, feeds: fs)?.text ?? ""
        XCTAssertFalse(line.contains("Dream feed"), line)
        XCTAssertFalse(h.chip(now: t(12), calendar: cal, feeds: fs)?.contains("dream feed") ?? false)
    }
}
