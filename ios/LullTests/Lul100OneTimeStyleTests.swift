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
        each("Put them down by 2:35 PM.", "Put them down by 14:35.") { h.headline(now: t(14, 20), calendar: cal, baby: .they) ?? "" }
        each("2:35 PM", "14:35") { Fmt.headlineClock(self.t(14, 35), calendar: self.cal) }
    }

    func testTheComingUpRow() {
        each("~2:35 PM", "~14:35") {
            let s = TodayTimeline.sections(events: [self.sleep("s", self.t(8), self.t(9))], plan: self.plan, now: self.t(13), calendar: self.cal, baby: .they)
            return s.first?.entries.first?.detail ?? ""
        }
    }

    func testTheEarlierTodayRow() {
        each("since 2:35 PM", "since 14:35") {
            let s = TodayTimeline.sections(events: [self.sleep("s", self.t(14, 35), nil)], plan: nil, now: self.t(14, 40), calendar: self.cal, baby: .they)
            return s.flatMap(\.entries).first(where: { $0.title == "Asleep" })?.detail ?? ""
        }
    }

    func testTheFeedPredictionRow() {
        each("2:35 PM", "14:35") { Fmt.clockAmPm(self.t(14, 35), calendar: self.cal) }
        let bottle = EventDTO(id: "b", type: EventKind.feed, start: t(11, 40), end: nil, updatedAt: t(11, 40))
        let h = HomeModel.make(events: [bottle], plan: plan, now: t(12), calendar: cal)
        let p = FeedPrediction.list(plan: plan, events: [bottle], home: h, now: t(12))
        if let first = p.first {
            each("~" + Fmt.time(first.likely, calendar: cal), "~" + Fmt.time(first.likely, calendar: cal)) {
                PredictedFeedCard(prediction: first, now: self.t(12), suggestedSide: nil, calendar: self.cal).summary
            }
            Fmt.use24hOverride = false
            XCTAssertNil(PredictedFeedCard(prediction: first, now: t(12), suggestedSide: nil, calendar: cal).summary.range(of: #"\d [ap]m"#, options: .regularExpression), "no lower-case suffix")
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
        XCTAssertEqual(Fmt.headlineClock(t(14, 35), calendar: gb), want)
        XCTAssertEqual(Fmt.clockAmPm(t(14, 35), calendar: gb), want)
        XCTAssertEqual(StatsBaby.clock(t(14, 35), calendar: gb), want)
    }

    func testTheHelpersAreOneStringAtEveryHour() {
        each("12:05 AM", "00:05") { Fmt.clockAmPm(self.t(0, 5), calendar: self.cal) }
        each("12:00 PM", "12:00") { Fmt.headlineClock(self.t(12), calendar: self.cal) }
        for h in 0..<24 {
            XCTAssertEqual(Fmt.headlineClock(t(h, 35), calendar: cal), Fmt.time(t(h, 35), calendar: cal))
            XCTAssertEqual(Fmt.clockAmPm(t(h, 35), calendar: cal), Fmt.time(t(h, 35), calendar: cal))
        }
    }
}
