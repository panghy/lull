import XCTest
@testable import Lull

/// LUL-100: one 12-hour time style on the phone: "2:35 PM" (a space, an uppercase suffix), through `Fmt.time`, on every surface. In
/// 24-hour mode every surface reads "14:35" (LUL-75). The compact Watch and widget "7:25a" stays.
@MainActor final class Lul100OneTimeStyleTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    private func each(_ expected12: String, _ expected24: String, file: StaticString = #filePath, line: UInt = #line, _ body: () -> String) {
        Fmt.use24hOverride = false
        XCTAssertEqual(body(), expected12, "12-hour", file: file, line: line)
        Fmt.use24hOverride = true
        XCTAssertEqual(body(), expected24, "24-hour", file: file, line: line)
    }

    private var plan: PlanDTO {
        let g = Gradient(cueFrom: t(14, 15), idealDown: t(14, 35), mustDownBy: t(14, 35))
        let nap = PlanRow(id: "n", kind: "nap", earliest: t(14, 35), likely: t(14, 35), latest: t(14, 35), gradient: g)
        let bed = PlanRow(id: "b", kind: "bedtime", earliest: t(14, 35), likely: t(14, 35), latest: t(14, 35))
        return PlanDTO(rows: [nap, bed], dayStart: t(7), createdAt: t(7))
    }
    private func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }

    func testTheStatusCardHeadline() {
        let g = Gradient(cueFrom: t(14, 15), idealDown: t(14, 35), mustDownBy: t(14, 35))
        let row = PlanRow(id: "n", kind: "nap", earliest: t(14, 35), likely: t(14, 35), latest: t(14, 35), gradient: g)
        let p = PlanDTO(rows: [row], dayStart: t(7), createdAt: t(7))
        let h = HomeModel.make(events: [sleep("s", t(11), t(12, 38))], plan: p, now: t(14, 20), calendar: cal)
        each("Put them down by 2:35\u{00A0}PM.", "Put them down by 14:35.") { h.headline(now: t(14, 20), calendar: cal, baby: .they) ?? "" }
        each("2:35\u{00A0}PM", "14:35") { Fmt.headlineClock(self.t(14, 35), calendar: self.cal) }
    }

    func testTheComingUpRow() {
        each("~2:35 PM", "~14:35") {
            let s = TodayTimeline.sections(events: [self.sleep("s", self.t(8), self.t(9))], plan: self.plan, now: self.t(13), calendar: self.cal, baby: .they)
            return (s.first?.entries.first?.detail ?? "").components(separatedBy: " for ")[0]
        }
    }

    func testTheEarlierTodayRow() {
        each("since 2:35 PM", "since 14:35") {
            let s = TodayTimeline.sections(events: [self.sleep("s", self.t(14, 35), nil)], plan: nil, now: self.t(14, 40), calendar: self.cal, baby: .they)
            return s.flatMap(\.entries).first(where: { $0.title == "Asleep" })?.detail ?? ""
        }
    }

    func testTheFeedPredictionRow() {
        var feed = PlanRow(id: "f", kind: PlanKind.feed, earliest: t(14, 25), likely: t(14, 35), latest: t(14, 55))
        feed.method = "breast"
        let p = PlanDTO(rows: [feed], dayStart: t(7), createdAt: t(7))
        let h = HomeModel.make(events: [], plan: p, now: t(13), calendar: cal)
        let list = FeedPrediction.list(plan: p, events: [], home: h, now: t(13))
        XCTAssertFalse(list.isEmpty)
        each("~2:35 PM", "~14:35") { PredictedFeedCard(prediction: list[0], now: self.t(13), suggestedSide: nil, calendar: self.cal).summary }
        each("~2:35 PM", "~14:35") {
            let s = TodayTimeline.sections(events: [], plan: p, now: self.t(13), calendar: self.cal, baby: .they, feeds: list)
            return s.first?.entries.first(where: { $0.kind == .predicted })?.detail ?? ""
        }
    }

    func testTheHistoryRow() {
        let nap = sleep("n", t(14, 35), t(15, 5))
        each("2:35 PM", "14:35") { HistoryRowText.time(nap, calendar: self.cal) }
        each("2:35 PM – 3:05 PM", "14:35 – 15:05") { HistoryRowText.detail(nap, baby: .they, calendar: self.cal).components(separatedBy: " · ")[0] }
        var open = nap; open.end = nil
        each("Asleep since 2:35 PM", "Asleep since 14:35") { HistoryRowText.ongoingTitle(open, calendar: self.cal) }
    }

    func testTheStatsRow() {
        each("2:35 PM", "14:35") { StatsBaby.clock(self.t(14, 35), calendar: self.cal) }
    }

    func testTheRingEndLabel() {
        each("~2:35 PM", "~14:35") {
            let m = DayRingModel.make(events: [], plan: self.plan, now: self.t(14, 10), calendar: self.cal,
                                      home: HomeModel.make(events: [], plan: self.plan, now: self.t(14, 10), calendar: self.cal), feedPaused: false, planIsStale: false)
            return m.endAnchor.text
        }
    }

    func testTheDecisionExpiry() {
        let t0 = t(8)
        let f = FamilyModel(api: MockAPIClient(clock: { t0 }), defaults: UserDefaults(suiteName: "lull.l100.\(UUID().uuidString)")!, clock: { t0 }, calendar: cal)
        each("Expires today at 2:35 PM", "Expires today at 14:35") { f.expiryText(self.t(14, 35)) }
    }

    func testTheDebugRowAndTheSpokenTimeFollowTheSameString() {
        each("2:35 PM", "14:35") { DebugCallText.time(self.t(14, 35), now: self.t(15), calendar: self.cal, locale: Locale(identifier: "en_US")) }
    }

    /// A non-US region: whatever `Fmt.time` gives is the truth, and every helper gives that.
    func testAnotherRegionsCalendarGivesTheSameStringFromEveryHelper() {
        var gb = cal; gb.locale = Locale(identifier: "en_GB")
        Fmt.use24hOverride = false
        let want = Fmt.time(t(14, 35), calendar: gb)
        XCTAssertEqual(want, "2:35 PM")
        // the time editor's readout read the locale's own style ("2:35 pm" in en_GB): it is the same string now
        XCTAssertEqual(TimeSelection(value: t(14, 35), now: t(15), calendar: gb, locale: Locale(identifier: "en_GB")).readout, want)
        XCTAssertEqual(Fmt.headlineClock(t(14, 35), calendar: gb), "2:35\u{00A0}PM", "the headline joins the suffix with a no-break space")
        XCTAssertEqual(Fmt.clockAmPm(t(14, 35), calendar: gb), want)
        XCTAssertEqual(StatsBaby.clock(t(14, 35), calendar: gb), want)
    }

    func testTheHelpersAreOneStringAtEveryHour() {
        each("12:05 AM", "00:05") { Fmt.clockAmPm(self.t(0, 5), calendar: self.cal) }
        each("12:00\u{00A0}PM", "12:00") { Fmt.headlineClock(self.t(12), calendar: self.cal) }
        for h in 0..<24 {
            XCTAssertEqual(Fmt.headlineClock(t(h, 35), calendar: cal).replacingOccurrences(of: "\u{00A0}", with: " "), Fmt.time(t(h, 35), calendar: cal))
            XCTAssertEqual(Fmt.clockAmPm(t(h, 35), calendar: cal), Fmt.time(t(h, 35), calendar: cal))
        }
    }
}

/// LUL-100 (with LUL-93): the local backup "Wake Milo by 4:00 PM" matches the server's push: `Fmt.time`, "16:00" on a 24-hour phone.
@MainActor final class Lul100WakeNudgeTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: h, minute: m))! }
    override func tearDown() { Fmt.use24hOverride = nil }

    func wakeTitle() -> String {
        let g = Gradient(cueFrom: t(15, 30), idealDown: t(16, 30), mustDownBy: t(17), shouldWakeBy: t(16, 0), mustWakeBy: t(16, 30))
        let plan = PlanDTO(rows: [PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(15, 30), likely: t(16, 30), latest: t(17), gradient: g)], dayStart: t(7), createdAt: t(7))
        let sleep = EventDTO(id: "s", type: EventKind.sleep, start: t(14, 30), end: nil, updatedAt: t(14, 30))
        let nudges = LocalNudges(center: PlannerFieldsTests.FakeCenter()); nudges.calendar = cal
        let pts = nudges.points(plan: plan, events: [sleep], now: t(6))
        return pts.first { $0.id == "n1.should" }?.title ?? "none"
    }

    func testTheWakeByNudgeUsesTheOneTimeStyle() {
        Fmt.use24hOverride = false
        XCTAssertEqual(wakeTitle(), "Wake them by 4:00 PM")
        Fmt.use24hOverride = true
        XCTAssertEqual(wakeTitle(), "Wake them by 16:00")
    }
}
