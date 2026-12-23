import XCTest
import SwiftData
@testable import Lull

/// The plan's dream feed is a predicted feed like the others: a ghost on the night ring (with a moon), the ring card with Log it, a Coming up
/// row, covered by a feed logged near it, due once its time passes. No prepare-bottle alert: it has its own dream feed alert.
@MainActor final class DreamFeedTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    /// The dream feed around 10:30 PM (10 – 11 pm, 110–130 ml); `nightFeed`: a feed around 2 am as well.
    func dreamRow(ml: VolumeRange? = VolumeRange(min: 110, max: 130)) -> PlanRow {
        var r = PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: t(22), likely: t(22, 30), latest: t(23), why: "A top-up so the long stretch holds.")
        r.method = "bottle"; r.volumeMl = ml
        return r
    }
    func plan(_ df: PlanRow? = nil, nightFeed: Bool = false) -> PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        var rows = [bed, df ?? dreamRow()]
        if nightFeed {
            var f = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: t(25, 30), likely: t(26), latest: t(26, 30))
            f.method = "bottle"; f.volumeMl = VolumeRange(min: 110, max: 130)
            rows.append(f)
        }
        return PlanDTO(rows: rows, dayStart: t(7, 5), createdAt: t(19))
    }
    /// Asleep since 7:05 PM, with 3 prior bottles in the last 7 days so predicted bottle volumes show (LUL-137).
    func night() -> [EventDTO] {
        [bottle("hb1", t(12, 0).addingTimeInterval(-3 * 86_400)),
         bottle("hb2", t(12, 0).addingTimeInterval(-2 * 86_400)),
         bottle("hb3", t(12, 0).addingTimeInterval(-86_400)),
         sleep("s1", t(8, 56), t(9, 50)), sleep("n1", t(19, 5), nil)]
    }
    func list(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil, dreamFeedOn: Bool = true) -> [FeedPrediction] {
        let p = p ?? plan()
        return FeedPrediction.list(plan: p, events: ev, home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), now: now, dreamFeedOn: dreamFeedOn)
    }

    // MARK: A predicted feed

    func testTheDreamFeedRowIsAPredictedFeed() throws {
        let ps = list(night(), now: t(21))
        let df = try XCTUnwrap(ps.first { $0.id == "df" })
        XCTAssertTrue(df.isDreamFeed)
        XCTAssertEqual(df.method, .bottle)
        XCTAssertEqual(df.amountMl, 120)
        XCTAssertEqual(df.at, t(22, 30))
        XCTAssertFalse(df.isDueNow)
        XCTAssertEqual(df.why, "A top-up so the long stretch holds.")
        XCTAssertFalse(list(night(), now: t(21), plan: plan(nightFeed: true)).first { $0.id == "feed-1" }!.isDreamFeed, "a feed row is not a dream feed")
    }

    // MARK: Coverage

    func testAFeedLoggedNearItsWindowCoversTheDreamFeed() {
        XCTAssertFalse(list(night() + [bottle("b", t(22, 20))], now: t(22, 25)).contains { $0.id == "df" }, "in its window")
        XCTAssertFalse(list(night() + [bottle("b", t(21, 15))], now: t(21, 20)).contains { $0.id == "df" }, "within the hour before it")
        XCTAssertTrue(list(night() + [bottle("b", t(20, 30))], now: t(20, 40)).contains { $0.id == "df" }, "more than an hour before: not it")
    }

    func testAFeedAtTheDreamFeedCoversItNotTheNightFeedAfterIt() {
        let ps = list(night() + [bottle("b", t(22, 25))], now: t(22, 40), plan: plan(nightFeed: true))
        XCTAssertEqual(ps.map(\.id), ["feed-1"], "the 10:25 bottle was the dream feed; the 2 am feed is still ahead")
    }

    func testPastItsTimeWithNothingLoggedTheDreamFeedIsDueNowAndAFeedSinceSupersedesIt() throws {
        let due = try XCTUnwrap(list(night(), now: t(22, 45)).first { $0.id == "df" })
        XCTAssertTrue(due.isDueNow)
        XCTAssertEqual(due.at, t(22, 45), "at now")
        XCTAssertFalse(list(night() + [bottle("b", t(21, 30))], now: t(22, 45)).contains { $0.id == "df" })
    }

    /// Past its window the dream feed stays in the list as "Dream feed now" until a feed is logged; the ring's centre and the headline do
    /// not nag about it.
    func testPastItsWindowTheDreamFeedStaysInTheListButTheRingDoesNotNag() throws {
        XCTAssertTrue(list(night(), now: t(23)).contains { $0.id == "df" && $0.isDueNow && !$0.isPastWindow }, "at the end of its window: due")
        // as the Live Activity (`LiveActivityProjection.feedEnd`): on the ring until an hour after it was due (10:30 PM + 1 h, LUL-64)
        let over = try XCTUnwrap(list(night(), now: t(23, 20)).first { $0.id == "df" })
        XCTAssertTrue(over.isOverdue); XCTAssertFalse(over.isPastWindow, "11:20 PM: still on the ring, overdue")
        XCTAssertEqual(centre(night(), now: t(23, 20)).label, "Dream feed overdue")
        XCTAssertTrue(ring(night(), now: t(23, 20)).predictedFeeds.contains { $0.id == "df" }, "its coral ghost")
        XCTAssertTrue(try XCTUnwrap(list(night(), now: t(23, 30)).first { $0.id == "df" }).isPastWindow, "11:30 PM: past its window")
        let late = try XCTUnwrap(list(night(), now: t(25)).first { $0.id == "df" }, "1 am, nothing logged: still listed")
        XCTAssertTrue(late.isDueNow); XCTAssertTrue(late.isPastWindow)
        XCTAssertTrue(list(night(), now: t(26)).contains { $0.id == "df" }, "2 am: still there until a feed is logged")
        XCTAssertFalse(list(night() + [bottle("b", t(26, 10))], now: t(26, 20)).contains { $0.id == "df" }, "a feed logged: gone")
        let c = centre(night(), now: t(25, 30))
        XCTAssertFalse(c.isDue); XCTAssertEqual(c.label, "Asleep for", "the centre does not nag")
        let h = HomeModel.make(events: night(), plan: plan(), now: t(25, 30), calendar: cal)
        let line = h.headlineLine(now: t(25, 30), calendar: cal, plan: plan(), feeds: list(night(), now: t(25, 30)))?.text ?? ""
        XCTAssertFalse(line.contains("now") || line.contains("overdue"), line)
        XCTAssertFalse(ring(night(), now: t(25, 30)).predictedFeeds.contains { $0.id == "df" }, "no ghost on the ring past its window")
    }

    func testTheLateDreamFeedGoesWhenSwitchedOffSkippedOrTheNightEnds() {
        XCTAssertFalse(list(night(), now: t(23, 30), dreamFeedOn: false).contains { $0.id == "df" }, "the switch off")
        let skip = EventDTO(type: EventKind.decision, start: t(22, 35), payload: ["choice": "skip", "promptId": "df:dream_feed", "category": "DREAM_FEED"])
        XCTAssertFalse(list(night() + [skip], now: t(23, 30)).contains { $0.id == "df" }, "skipped from its nudge")
        let lastNightsSkip = EventDTO(type: EventKind.decision, start: t(-2), payload: ["choice": "skip", "promptId": "df:dream_feed"])
        XCTAssertTrue(list(night() + [lastNightsSkip], now: t(23, 30)).contains { $0.id == "df" }, "a skip from the night before is not this one")
        // the morning: woke at 6:30 (the night's sleep ended), now 7:00 and awake
        let morning = [sleep("s1", t(8, 56), t(9, 50)), sleep("n1", t(19, 5), t(30, 30))]
        XCTAssertFalse(list(morning, now: t(31)).contains { $0.id == "df" }, "the night is over")
    }

    func testTheComingUpRowSaysWasDue() throws {
        let feeds = list(night(), now: t(23, 30))
        let up = try XCTUnwrap(TodayTimeline.sections(events: night(), plan: plan(), now: t(23, 30), calendar: cal, baby: BabyRef(name: "Theo", pronoun: .he),
                                                      feeds: feeds).first { $0.id == .comingUp })
        let row = try XCTUnwrap(up.entries.first { $0.id == "predicted-df" })
        XCTAssertEqual(row.title, "Dream feed overdue", "an hour late")
        XCTAssertTrue(row.detail.hasSuffix("was due 10:30 PM"), row.detail)
    }

    // MARK: The ring

    func ring(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> DayRingModel {
        let p = p ?? plan()
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        return DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }

    func testTheNightRingShowsTheDreamFeedsGhostInsideTheNight() throws {
        let m = ring(night(), now: t(21))
        XCTAssertTrue(m.isNight)
        let df = try XCTUnwrap(m.predictedFeeds.first { $0.id == "df" })
        let d = m.degrees(at: df.at)
        XCTAssertGreaterThan(d, m.degrees(at: m.start)); XCTAssertLessThan(d, m.degrees(at: m.end))
        let target = try XCTUnwrap(m.predictedTargets(layout: DayRingLayout(boxWidth: 360), calendar: cal).first)
        XCTAssertEqual(target.label, "Predicted dream feed, about 120 millilitres, most likely 10:30 PM")
    }

    /// TF31: a feed the plan puts just before the morning wake (~6:45 AM by the 6:50 sunrise) sits clear of the rising sun, above the water,
    /// and its tap target is where its ghost is drawn.
    func testANearSunriseFeedsGhostIsClampedClearOfTheRisingSun() throws {
        var dawn = PlanRow(id: "feed-dawn", kind: PlanKind.feed, earliest: t(30, 15), likely: t(30, 45), latest: t(31, 15))
        dawn.method = "bottle"; dawn.volumeMl = VolumeRange(min: 110, max: 130)
        var p = plan()
        p.rows.append(dawn)
        let m = ring(night(), now: t(26), plan: p)
        XCTAssertTrue(m.isNight)
        let f = try XCTUnwrap(m.predictedFeeds.first { $0.id == "feed-dawn" })
        let l = DayRingLayout(boxWidth: 360)
        let hi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - l.badgeEndClearance
        XCTAssertGreaterThan(m.degrees(at: f.at), hi, "its time is inside the sunrise's clearance")
        XCTAssertEqual(m.ghostDegrees(f, layout: l), hi, accuracy: 1e-9)
        let target = try XCTUnwrap(m.predictedTargets(layout: l, calendar: cal).first { $0.id == "predicted-feed-dawn" })
        XCTAssertEqual(target.degrees, hi, accuracy: 1e-9)
        XCTAssertLessThan(target.center.y + l.badgeRadius, l.horizonY, "the whole ghost is above the water")
    }

    func testADreamFeedsGhostHasTheMoonAFeedsHasNot() throws {
        let df = try XCTUnwrap(list(night(), now: t(21)).first { $0.id == "df" })
        let s = GhostStyle(df, now: t(21))
        XCTAssertTrue(s.moon); XCTAssertEqual(s.glyph, .bottle); XCTAssertFalse(s.prominent, "before its window: dashed")
        XCTAssertTrue(GhostStyle(df, now: t(22, 10)).prominent, "in its window: solid")
        let feed = try XCTUnwrap(list(night(), now: t(21), plan: plan(nightFeed: true)).first { $0.id == "feed-1" })
        XCTAssertFalse(GhostStyle(feed, now: t(21)).moon)
        var breast = df; breast.method = .breast
        XCTAssertEqual(GhostStyle(breast, now: t(21)).glyph, .drop)
        XCTAssertTrue(GhostStyle(breast, now: t(21)).moon)
    }

    // MARK: The card

    func testTheDreamFeedsCardSaysDreamFeedWhenHowMuchAndWhy() throws {
        let df = try XCTUnwrap(list(night(), now: t(22, 5)).first { $0.id == "df" })
        let c = PredictedFeedCard(prediction: df, now: t(22, 5), suggestedSide: nil, calendar: cal)
        XCTAssertEqual(c.kicker, "Dream feed")
        XCTAssertEqual(c.title, "Dream feed, in about 25 min")
        XCTAssertEqual(c.summary, "~10:30 PM for ~120 ml")
        XCTAssertEqual(c.why, "A top-up so the long stretch holds.")
        XCTAssertEqual(c.actions, ["Log it"])
        XCTAssertEqual(c.logLabel, "Log this dream feed")
        XCTAssertEqual(c.voiceOver, "Predicted dream feed, about 120 millilitres, most likely 10:30 PM")
        // Log it opens the Feeding card on Bottle with the amount
        let pre = FeedPrefill(prediction: df, now: t(22, 5), lastMilk: "formula", suggestedSide: nil)
        XCTAssertEqual(pre.kind, .bottle); XCTAssertEqual(pre.ml, 120)
    }

    func testAnOverdueDreamFeedsCardSaysNow() throws {
        let df = try XCTUnwrap(list(night(), now: t(22, 40)).first { $0.id == "df" })
        let c = PredictedFeedCard(prediction: df, now: t(22, 40), suggestedSide: nil, calendar: cal)
        XCTAssertEqual(c.kicker, "Dream feed now")
        XCTAssertEqual(c.title, "Dream feed, now")
        XCTAssertEqual(c.summary, "Now for ~120 ml · was due 10:30 PM")
        XCTAssertEqual(c.voiceOver, "Dream feed now, about 120 millilitres, predicted for 10:30 PM")
    }

    func testWithoutAVolumeTheCardGivesOnlyTheTime() throws {
        let df = try XCTUnwrap(list(night(), now: t(22, 5), plan: plan(dreamRow(ml: nil))).first { $0.id == "df" })
        XCTAssertEqual(PredictedFeedCard(prediction: df, now: t(22, 5), suggestedSide: nil, calendar: cal).summary, "~10:30 PM")
    }

    // MARK: Coming up

    func testComingUpListsTheDreamFeed() throws {
        let ev = night(), p = plan()
        let s = TodayTimeline.sections(events: ev, plan: p, now: t(21), calendar: cal, baby: .they, feeds: list(ev, now: t(21)))
        let up = try XCTUnwrap(s.first { $0.title == "Coming up" }).entries
        let row = try XCTUnwrap(up.first { $0.kind == .predicted })
        XCTAssertEqual(row.title, "Dream feed"); XCTAssertEqual(row.detail, "~10:30 PM · ~120 ml")
        XCTAssertEqual("\(row.title) \(row.detail)", "Dream feed ~10:30 PM · ~120 ml")
        XCTAssertEqual(row.spoken, "Dream feed, around 10:30 PM, about 120 ml")
        XCTAssertEqual(row.time, t(22, 30))
    }

    // MARK: The centre and the headline

    func centre(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> RingCentre {
        let p = p ?? plan()
        return RingCentre(home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), plan: p, now: now, calendar: cal, feeds: list(ev, now: now, plan: p))
    }

    func testTheCentreCountsDownToTheDreamFeedOnceNotWhenCoveredAndSaysDreamFeedNowWhenDue() {
        XCTAssertEqual(centre(night(), now: t(22, 10)).label, "Dream feed in")
        XCTAssertEqual(centre(night(), now: t(22, 10)).seconds.map { Int($0 / 60) }, 20)
        XCTAssertEqual(centre(night() + [bottle("b", t(22, 0))], now: t(22, 10)).label, "Asleep for", "fed: nothing to count down to")
        let due = centre(night(), now: t(22, 40))
        XCTAssertEqual(due.label, "Dream feed now"); XCTAssertTrue(due.isDue)
        let h = HomeModel.make(events: night(), plan: plan(), now: t(22, 40), calendar: cal)
        let line = h.headlineLine(now: t(22, 40), calendar: cal, plan: plan(), feeds: list(night(), now: t(22, 40)))
        XCTAssertEqual(line?.text, "Dream feed now · was due 10:30\u{00A0}PM · ~120 ml")
    }

    func testAwakeInTheNightTheDreamFeedCountsDownAsADreamFeed() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), sleep("n1", t(19, 5), t(21, 50))]
        XCTAssertEqual(centre(ev, now: t(22, 0)).label, "Dream feed in")
    }

    // MARK: One wording for the due dream feed

    func testADueDreamFeedSaysDreamFeedNowEverywhere() throws {
        let ev = night(), now = t(22, 40), fs = list(ev, now: now)
        XCTAssertEqual(centre(ev, now: now).label, "Dream feed now")
        let df = try XCTUnwrap(fs.first { $0.id == "df" })
        XCTAssertEqual(PredictedFeedCard(prediction: df, now: now, suggestedSide: nil, calendar: cal).kicker, "Dream feed now")
        let h = HomeModel.make(events: ev, plan: plan(), now: now, calendar: cal)
        XCTAssertTrue(h.headlineLine(now: now, calendar: cal, plan: plan(), feeds: fs)!.text.hasPrefix("Dream feed now"))
        let s = TodayTimeline.sections(events: ev, plan: plan(), now: now, calendar: cal, baby: .they, feeds: fs)
        let row = try XCTUnwrap(s.flatMap(\.entries).first { $0.kind == .predicted })
        XCTAssertEqual(row.title, "Dream feed now")
        XCTAssertEqual(row.detail, "~120 ml · was due 10:30 PM")
    }

    /// A Skip on its nudge clears it at once, inside its window too (as the Live Activity does), not only past its latest time.
    func testASkipInsideItsWindowClearsTheDreamFeedAtOnce() {
        let skip = EventDTO(type: EventKind.decision, start: t(22, 10), payload: FeedPrediction.skipDecision(rowID: "df"))
        XCTAssertTrue(list(night(), now: t(22, 15)).contains { $0.id == "df" })
        XCTAssertFalse(list(night() + [skip], now: t(22, 15)).contains { $0.id == "df" }, "skipped inside its window: gone")
        XCTAssertFalse(list(night() + [skip], now: t(22, 50)).contains { $0.id == "df" }, "and not back once due")
    }

    /// 15 minutes past its time it is overdue, in the same words everywhere: "Dream feed overdue".
    func testAnOverdueDreamFeedSaysDreamFeedOverdueEverywhere() throws {
        let ev = night(), fs = list(ev, now: t(22, 44))
        XCTAssertFalse(try XCTUnwrap(fs.first { $0.id == "df" }).isOverdue, "14 minutes late: due")
        let now = t(22, 50), over = list(ev, now: now)
        let df = try XCTUnwrap(over.first { $0.id == "df" })
        XCTAssertTrue(df.isOverdue); XCTAssertEqual(df.dueLabel, "Dream feed overdue")
        let c = centre(ev, now: now)
        XCTAssertEqual(c.label, "Dream feed overdue"); XCTAssertEqual(c.tone, .overdue)
        XCTAssertEqual(c.seconds, 20 * 60, "since 10:30")
        XCTAssertEqual(c.chip, "was due 10:30 · asleep 3h 45m")
        let card = PredictedFeedCard(prediction: df, now: now, suggestedSide: nil, calendar: cal)
        XCTAssertEqual(card.kicker, "Dream feed overdue")
        XCTAssertEqual(card.summary, "Was due 10:30 PM · ~120 ml")
        let h = HomeModel.make(events: ev, plan: plan(), now: now, calendar: cal)
        XCTAssertEqual(h.headlineLine(now: now, calendar: cal, plan: plan(), feeds: over)?.text, "Dream feed overdue · was due 10:30\u{00A0}PM · ~120 ml")
        let row = try XCTUnwrap(TodayTimeline.sections(events: ev, plan: plan(), now: now, calendar: cal, baby: .they, feeds: over).flatMap(\.entries)
            .first { $0.kind == .predicted })
        XCTAssertEqual(row.title, "Dream feed overdue")
        XCTAssertEqual(GhostStyle(df, now: now).tint, .overdue); XCTAssertTrue(GhostStyle(df, now: now).halo)
        XCTAssertEqual(GhostStyle(df, now: now).color(in: .night), RingPalette.night.overdue)
    }

    // MARK: The Dream feed switch

    func testWithTheSwitchOffAStaleDreamFeedRowShowsNowhere() throws {
        let ev = night(), p = plan(nightFeed: true)
        for now in [t(22, 10), t(22, 45)] {
            let fs = list(ev, now: now, plan: p, dreamFeedOn: false)
            XCTAssertFalse(fs.contains { $0.id == "df" }, "no ghost, card or Coming up row")
            let c = RingCentre(home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), plan: p, now: now, calendar: cal, feeds: fs)
            XCTAssertFalse(c.label.hasPrefix("Dream feed"), "no countdown or due state: \(c.label)")
            XCTAssertFalse(c.isDue)
            let s = TodayTimeline.sections(events: ev, plan: p, now: now, calendar: cal, baby: .they, feeds: fs)
            XCTAssertFalse(s.flatMap(\.entries).contains { $0.title.hasPrefix("Dream feed") })
        }
        XCTAssertTrue(list(ev, now: t(22, 10), plan: p, dreamFeedOn: false).contains { $0.id == "feed-1" }, "other feeds stay")
    }

    static var containers: [ModelContainer] = []

    func testTheStoreFollowsTheBabysDreamFeedSwitchAtOnce() async throws {
        let now = t(22, 10)
        let mock = MockAPIClient(clock: { now }, seed: false); mock.calendar = cal
        mock.usePlan(plan())
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        await s.refresh()
        var b = try XCTUnwrap(s.baby)
        b.dreamFeed = .open; s.setBabyFromEdit(b)
        XCTAssertTrue(s.feedPredictions.contains { $0.id == "df" }, "on: the plan's dream feed")
        XCTAssertEqual(s.dreamFeedIDs, ["df"])
        b.dreamFeed = .off; s.setBabyFromEdit(b)
        XCTAssertFalse(s.feedPredictions.contains { $0.id == "df" }, "off: gone at once, before any re-plan")
        XCTAssertEqual(s.dreamFeedIDs, [])
        b.dreamFeed = nil; s.setBabyFromEdit(b)
        XCTAssertFalse(s.feedPredictions.contains { $0.id == "df" }, "not set is off, as on the server")
    }

    // MARK: The dream feed's decision card on Home

    var clock: Date!
    /// A store at `now`: the plan with the dream feed, the switch on, asleep for the night since 7:05 PM.
    func dreamStore(at now: Date, switchOn: Bool = true) async throws -> AppStore {
        clock = t(19)
        let mock = MockAPIClient(clock: { self.clock }, seed: false); mock.calendar = cal
        mock.usePlan(plan())
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clock }, calendar: cal)
        await s.refresh()
        var b = try XCTUnwrap(s.baby)
        b.dreamFeed = switchOn ? .open : .off; s.setBabyFromEdit(b)
        s.log(EventKind.sleep, start: t(19, 5), payload: ["location": "crib"])
        s.setPlanForTesting(plan())
        clock = now
        return s
    }
    func dfDecisions(_ s: AppStore) -> [EventDTO] { s.events.filter { $0.type == EventKind.decision } }
    func serverDreamFeed(deadline: Date?) -> DecisionDTO {
        DecisionDTO(id: "df:dream_feed", text: "Theo's dream feed is due.",
                    actions: [DecisionAction(id: "FEEDING", label: "Feeding", choice: "feeding"),
                              DecisionAction(id: "SKIP", label: "Skip", choice: "skip")], deadline: deadline)
    }

    /// Clement's bug: past its latest time the card went and left "Dream feed overdue" on top alone.
    func testTheDreamFeedCardStaysWhileTheRingSaysDreamFeedNowOrOverdue() async throws {
        let s = try await dreamStore(at: t(22, 29))
        XCTAssertNil(s.homeDecision(now: t(22, 29)), "before its time")
        clock = t(22, 30)
        XCTAssertEqual(s.homeDecision(now: t(22, 30))?.id, "df:ideal_dream_feed", "Dream feed now")
        clock = t(23, 5)
        XCTAssertEqual(s.homeDecision(now: t(23, 5))?.id, "df:ideal_dream_feed", "Dream feed overdue: still there")
        clock = t(23, 29)
        XCTAssertEqual(s.homeDecision(now: t(23, 29))?.id, "df:ideal_dream_feed", "a minute before the end of the window")
        clock = t(23, 30)
        XCTAssertNil(s.homeDecision(now: t(23, 30)), "past the window: an hour after it was due (LUL-64)")
        XCTAssertEqual(centre(s.events, now: t(23, 30)).label, "Asleep for", "with the ring's Dream feed overdue")
    }

    func testFeedingOnTheCardOpensTheFeedSheetAndLogsTheDreamFeedsPromptOnSave() async throws {
        let s = try await dreamStore(at: t(22, 35))
        let d = try XCTUnwrap(s.homeDecision(now: t(22, 35)))
        let feeding = try XCTUnwrap(d.actions.first { $0.choice == "feeding" })
        XCTAssertEqual(s.choose(feeding, in: d), .feed)
        XCTAssertTrue(dfDecisions(s).isEmpty, "nothing logged yet")
        XCTAssertEqual(s.pendingDecision?.decisionId, "df:dream_feed")
        XCTAssertEqual(s.pendingDecision?.category, NudgeCategory.dreamFeed)
        s.cancelPendingDecision()
        XCTAssertEqual(s.homeDecision(now: t(22, 35))?.id, "df:ideal_dream_feed", "cancelled: the card stays")

        XCTAssertEqual(s.choose(feeding, in: d), .feed)
        clock = t(22, 36)
        s.log(EventKind.bottle, start: t(22, 36), end: t(22, 36), payload: ["takenMl": 120])
        clock = t(22, 37)
        let e = try XCTUnwrap(dfDecisions(s).last)
        XCTAssertEqual(e.text("choice"), "feeding")
        XCTAssertEqual(e.text("promptId"), "df:dream_feed")
        XCTAssertEqual(e.text("category"), "DREAM_FEED")
        XCTAssertNil(s.homeDecision(now: t(22, 37)))
        XCTAssertFalse(s.feedPredictions.contains { $0.id == "df" }, "and Dream feed now")
    }

    func testStartingABreastFeedFromTheCardClosesIt() async throws {
        let s = try await dreamStore(at: t(22, 35))
        let d = try XCTUnwrap(s.homeDecision(now: t(22, 35)))
        XCTAssertEqual(s.choose(try XCTUnwrap(d.actions.first { $0.choice == "feeding" }), in: d), .feed)
        s.log(EventKind.breast, start: t(22, 35))
        XCTAssertEqual(dfDecisions(s).last?.text("promptId"), "df:dream_feed")
        XCTAssertNil(s.homeDecision(now: t(22, 36)))
    }

    func testABottleLoggedElsewhereClosesTheLocalAndTheServersCard() async throws {
        let s = try await dreamStore(at: t(22, 40))
        XCTAssertEqual(s.homeDecision(now: t(22, 40))?.id, "df:ideal_dream_feed")
        s.setDecisionForTesting(serverDreamFeed(deadline: t(25)))
        XCTAssertEqual(s.homeDecision(now: t(22, 40))?.id, "df:dream_feed", "the server's card wins: never two")
        s.log(EventKind.bottle, start: t(22, 40), end: t(22, 40), payload: ["takenMl": 120])
        XCTAssertNil(s.decision, "the server's card is answered")
        XCTAssertNil(s.homeDecision(now: t(22, 41)))
    }

    func testSkipOnTheCardClearsTheDreamFeedEverywhere() async throws {
        let s = try await dreamStore(at: t(22, 50))
        let d = try XCTUnwrap(s.homeDecision(now: t(22, 50)))
        XCTAssertNil(s.choose(try XCTUnwrap(d.actions.first { $0.choice == "skip" }), in: d))
        let e = try XCTUnwrap(dfDecisions(s).last)
        XCTAssertEqual(e.text("choice"), "skip")
        XCTAssertEqual(e.text("promptId"), "df:dream_feed")
        XCTAssertEqual(e.text("category"), "DREAM_FEED")
        XCTAssertNil(s.homeDecision(now: t(22, 51)))
        XCTAssertFalse(s.feedPredictions.contains { $0.id == "df" })
        XCTAssertEqual(centre(s.events, now: t(22, 51)).label, "Asleep for")
        XCTAssertEqual(s.dreamFeedIDs, [], "the Live Activity and the nudge let go")
    }

    func testTheCardNeverLingersIntoTheMorningOrWithTheSwitchOff() async throws {
        let s = try await dreamStore(at: t(23, 10))
        XCTAssertNotNil(s.homeDecision(now: t(23, 10)))
        s.setDecisionForTesting(serverDreamFeed(deadline: t(25)))
        s.upForTheDay(at: t(23, 15))
        clock = t(23, 20)
        XCTAssertFalse(s.home.isNight)
        XCTAssertNil(s.homeDecision(now: t(23, 20)), "up for the day: neither card, though the window runs to 11:30 PM")

        let off = try await dreamStore(at: t(22, 40), switchOn: false)
        XCTAssertNil(off.homeDecision(now: t(22, 40)), "the switch off: no local card")
        off.setDecisionForTesting(serverDreamFeed(deadline: t(25)))
        XCTAssertNil(off.homeDecision(now: t(22, 40)), "nor the server's")
    }

    func testANightWakingKeepsTheCard() async throws {
        let s = try await dreamStore(at: t(22, 20))
        let open = try XCTUnwrap(s.home.openSleep)
        s.endOpen(open, at: t(22, 20))
        clock = t(22, 35)
        XCTAssertTrue(s.home.isNight); XCTAssertEqual(s.home.phase, .awake)
        XCTAssertEqual(s.homeDecision(now: t(22, 35))?.id, "df:ideal_dream_feed")
    }

    /// A bedtime sleep that ends before its morning window is a night waking, not the morning: the local shift moves nothing,
    /// so the dream feed stays at 10:30 PM (as the planner keeps it). A wake after the window still moves the later rows.
    func testANightWakingDoesNotShiftThePlan() {
        let p = plan(nightFeed: true)
        XCTAssertEqual(PlanShift.sleepEnded(plan: p, sleepStart: t(19, 5), at: t(22, 20), eventID: "n1"), p, "10:20 PM: a night waking")
        XCTAssertEqual(PlanShift.sleepEnded(plan: p, sleepStart: t(19, 5), at: t(28, 15), eventID: "n1"), p, "4:15 AM: still before the window")
        let late = PlanShift.sleepEnded(plan: p, sleepStart: t(19, 5), at: t(31, 20), eventID: "n1")
        XCTAssertEqual(late.rows.first { $0.id == "bed" }?.likely, t(19), "the bedtime row itself stays")
        XCTAssertEqual(late.rows.first { $0.id == "feed-1" }?.likely, t(26, 30), "7:20 AM, 30 min past should-wake: the later rows move")
    }

    func testAServerCardWithAShortDeadlineHandsOverToTheLocalOne() async throws {
        let s = try await dreamStore(at: t(22, 40))
        s.setDecisionForTesting(serverDreamFeed(deadline: t(23)))
        XCTAssertEqual(s.homeDecision(now: t(22, 40))?.id, "df:dream_feed")
        clock = t(23, 5)
        XCTAssertEqual(s.homeDecision(now: t(23, 5))?.id, "df:ideal_dream_feed", "seamless past the server's deadline")
        clock = t(23, 29)
        XCTAssertEqual(s.homeDecision(now: t(23, 29))?.id, "df:ideal_dream_feed")
        clock = t(23, 30)
        XCTAssertNil(s.homeDecision(now: t(23, 30)))
    }

    /// LUL-64: an older server still gives its dream-feed card a deadline 2 hours on; the app lets go of it an hour after the dream feed's
    /// time, with the ring.
    func testAnOldServersTwoHourDreamFeedDeadlineIsHiddenAtTheHour() async throws {
        let s = try await dreamStore(at: t(23, 20))
        let old = serverDreamFeed(deadline: t(24, 30))   // likely 10:30 PM + 2 h
        XCTAssertEqual(s.visibleDecision(old, now: t(23, 20))?.id, "df:dream_feed", "inside the hour: shown")
        clock = t(23, 31)
        XCTAssertNil(s.visibleDecision(old, now: t(23, 31)), "likely + 61 min: hidden though its deadline is 12:30 AM")
        s.setDecisionForTesting(old)
        XCTAssertNil(s.homeDecision(now: t(23, 31)))
    }

    func testAStaleServerDreamFeedCardIsHidden() async throws {
        let fed = try await dreamStore(at: t(22, 40))
        fed.log(EventKind.bottle, start: t(22, 38), end: t(22, 38), payload: ["takenMl": 120])
        fed.setDecisionForTesting(serverDreamFeed(deadline: t(25)))
        XCTAssertNil(fed.homeDecision(now: t(22, 40)), "fed already")

        let skipped = try await dreamStore(at: t(22, 40))
        skipped.skipDreamFeed(rowID: "df")
        skipped.setDecisionForTesting(serverDreamFeed(deadline: t(25)))
        XCTAssertNil(skipped.homeDecision(now: t(22, 40)), "skipped already")

        let feeding = try await dreamStore(at: t(22, 40))
        feeding.log(EventKind.breast, start: t(22, 39))
        feeding.setDecisionForTesting(serverDreamFeed(deadline: t(25)))
        XCTAssertNil(feeding.homeDecision(now: t(22, 40)), "a breast feed is running")
    }

    // MARK: The Dream feed window nudge

    func testTheDreamFeedNudgeGoesOnceAFeedCoversItOrTheSwitchIsOff() {
        let n = LocalNudges(); n.calendar = cal
        let p = plan()
        XCTAssertTrue(n.points(plan: p, events: [], now: t(21)).contains { $0.id == "df.dream" }, "not known: as before")
        XCTAssertTrue(n.points(plan: p, events: [], now: t(21), dreamFeeds: ["df"]).contains { $0.id == "df.dream" }, "still predicted")
        XCTAssertFalse(n.points(plan: p, events: [], now: t(21, 20), dreamFeeds: []).contains { $0.id == "df.dream" }, "covered or off: no nudge")
        let fed = night() + [bottle("b", t(21, 15))]
        let ids = Set(list(fed, now: t(21, 20)).filter(\.isDreamFeed).map(\.id))
        XCTAssertFalse(n.points(plan: p, events: fed, now: t(21, 20), dreamFeeds: ids).contains { $0.id == "df.dream" }, "fed at 9:15: no nudge")
    }

    /// Past its window, its Coming up row offers Skip: it writes the push's skip (the decision on <row>:dream_feed), and the row goes.
    func testALateDreamFeedRowOffersSkip() throws {
        let feeds = list(night(), now: t(23, 30))
        let up = try XCTUnwrap(TodayTimeline.sections(events: night(), plan: plan(), now: t(23, 30), calendar: cal, baby: BabyRef(name: "Theo", pronoun: .he),
                                                      feeds: feeds).first { $0.id == .comingUp })
        XCTAssertEqual(up.entries.first { $0.id == "predicted-df" }?.skipDreamFeedRowID, "df")
        let inWindow = try XCTUnwrap(TodayTimeline.sections(events: night(), plan: plan(), now: t(22, 40), calendar: cal, baby: BabyRef(name: "Theo", pronoun: .he),
                                                            feeds: list(night(), now: t(22, 40))).first { $0.id == .comingUp })
        XCTAssertNil(inWindow.entries.first { $0.id == "predicted-df" }?.skipDreamFeedRowID, "inside its window: its nudge has Skip")
        let skip = FeedPrediction.skipDecision(rowID: "df")
        XCTAssertEqual(skip["choice"], "skip"); XCTAssertEqual(skip["promptId"], "df:dream_feed"); XCTAssertEqual(skip["category"], "DREAM_FEED")
        let after = list(night() + [EventDTO(type: EventKind.decision, start: t(23, 31), payload: skip)], now: t(23, 32))
        XCTAssertFalse(after.contains { $0.id == "df" }, "skipped: gone")
    }
}
