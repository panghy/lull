import XCTest
import SwiftData
@testable import Lull

/// LUL-136 + LUL-137 (iOS/Lock Screen): breast start-side alternation (with 24 h cutoff),
/// nursing time-only + start side across Coming up, Home next-feed line, and Lock Screen Live Activity,
/// bottle rounding (nearest 5 ml / 0.5 oz), 3-bottles-in-7-days suppression, feedingTypes guards,
/// and VoiceOver start-side phrasing.
@MainActor final class Lul136Lul137FeedDisplayTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = t(10, 0)
        Fmt.use24hOverride = false
    }

    override func tearDown() async throws {
        Fmt.use24hOverride = nil
    }

    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }

    func makeStore(now: Date? = nil, baby: BabyDTO? = nil, plan: PlanDTO? = nil) async throws -> (AppStore, MockAPIClient) {
        if let now { clockNow = now }
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        if let baby { mock.baby = baby }
        if let plan { mock.usePlan(plan) }
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.lul136.\(UUID().uuidString)")!)
        if baby != nil || plan != nil {
            await store.refresh()
        }
        return (store, mock)
    }

    func breastFeed(_ id: String, start: Date, end: Date?, sides: [String], deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: id, type: EventKind.breast, start: start, end: end,
                         payload: ["sides": .array(sides.map { .string($0) })], updatedAt: end ?? start)
        e.deletedAt = deleted
        return e
    }

    func bottle(_ id: String, at start: Date, ml: Double = 115, deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: id, type: EventKind.bottle, start: start, end: start,
                         payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"], updatedAt: start)
        e.deletedAt = deleted
        return e
    }

    func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, payload: ["location": "crib"], updatedAt: end ?? start)
    }

    func feedRow(_ id: String, likely: Date, method: String?, ml: VolumeRange? = nil, dueNow: Bool? = nil) -> PlanRow {
        var r = PlanRow(id: id, kind: PlanKind.feed, earliest: likely.addingTimeInterval(-15 * 60), likely: likely,
                        latest: likely.addingTimeInterval(15 * 60))
        r.method = method
        r.volumeMl = ml
        r.dueNow = dueNow
        return r
    }

    func threeRecentBottles(before now: Date) -> [EventDTO] {
        [
            bottle("hist-b1", at: now.addingTimeInterval(-3 * 86_400)),
            bottle("hist-b2", at: now.addingTimeInterval(-2 * 86_400)),
            bottle("hist-b3", at: now.addingTimeInterval(-1 * 86_400)),
        ]
    }

    // MARK: 1. Start-side alternation + 24 h cutoff (LUL-136)

    func testStartSideAlternatesByStartingSideAllFourCases() async throws {
        // Case 1: no finished breast feed -> nil
        let (store, _) = try await makeStore(now: t(10, 0))
        XCTAssertNil(store.suggestedSide)

        // Case 2: Left -> Right -> suggest Right (opposite of starting side Left)
        store.startFeed(side: "left", at: t(8, 0))
        store.switchFeedSide(to: "right")
        store.finishFeed(at: t(8, 20))
        XCTAssertEqual(store.suggestedSide, "right", "Left->Right started on left, so next feed starts on right")

        // Case 3: Left only -> suggest Right
        store.startFeed(side: "left", at: t(8, 40))
        store.finishFeed(at: t(8, 55))
        XCTAssertEqual(store.suggestedSide, "right", "Left only started on left, so next feed starts on right")

        // Case 4: Right -> Left -> suggest Left (opposite of starting side Right)
        store.startFeed(side: "right", at: t(9, 10))
        store.switchFeedSide(to: "left")
        store.finishFeed(at: t(9, 30))
        XCTAssertEqual(store.suggestedSide, "left", "Right->Left started on right, so next feed starts on left")

        // Open breast feed must NOT override the last finished feed
        store.startFeed(side: "left", at: t(9, 50))
        XCTAssertEqual(store.suggestedSide, "left", "open feed is not finished, keep last finished start-side flip")

        // Non-current baby via BabyScopedActions.suggestedSide(ofBaby:)
        let (multi, _) = try await makeStore(now: t(10, 0))
        let b1 = BabyDTO(id: "b-cur", name: "Nora", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        let b2 = BabyDTO(id: "b-sib", name: "Milo", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
        multi.applyBabies([b1, b2])
        _ = multi.log(EventKind.breast, start: t(8, 0), end: t(8, 20), payload: ["sides": ["left", "right"]], forBaby: b2.id)
        XCTAssertEqual(multi.suggestedSide(ofBaby: b2.id), "right", "non-current baby flips starting side (left -> right)")
    }

    func testStartSideHas24HourRecencyCutoff() async throws {
        // Finished exactly 24 h ago -> still suggested
        let (store, _) = try await makeStore(now: t(10, 0, day: 11))
        store.startFeed(side: "left", at: t(9, 40, day: 10))
        store.switchFeedSide(to: "right")
        store.finishFeed(at: t(10, 0, day: 10))
        XCTAssertEqual(store.suggestedSide, "right", "exactly 24 h ago is within cutoff")

        // 1 second past 24 h -> nil
        clockNow = t(10, 0, day: 11).addingTimeInterval(1)
        XCTAssertNil(store.suggestedSide, "older than 24 h returns nil")

        // Non-current baby older than 24 h falls back to default "left"
        let (multi, _) = try await makeStore(now: t(10, 0, day: 11).addingTimeInterval(1))
        let b1 = BabyDTO(id: "b-cur", name: "Nora", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        let b2 = BabyDTO(id: "b-sib", name: "Milo", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
        multi.applyBabies([b1, b2])
        _ = multi.log(EventKind.breast, start: t(9, 40, day: 10), end: t(10, 0, day: 10), payload: ["sides": ["left"]], forBaby: b2.id)
        XCTAssertEqual(multi.suggestedSide(ofBaby: b2.id), "left", "older than 24 h drops suggestion and falls back to left")
    }

    // MARK: 2. Coming up (TodayTimeline) — nursing & bottle formats (LUL-136 + LUL-137)

    func testComingUpNursingShowsTimeAndStartSideAndNeverVolume() throws {
        let now = t(10, 0)
        // Even if server erroneously sends a volumeMl on a breast row, nursing must NEVER show ml/oz.
        let row = feedRow("f-nurse", likely: t(10, 30), method: "breast", ml: VolumeRange(min: 110, max: 130))
        let plan = PlanDTO(rows: [row], dayStart: t(7, 0), createdAt: t(7, 0))
        let events = [sleep("s1", t(7, 30), t(8, 30)),
                      breastFeed("br1", start: t(8, 0), end: t(8, 20), sides: ["left", "right"])]
        let home = HomeModel.make(events: events, plan: plan, now: now, calendar: cal)
        let feeds = FeedPrediction.list(plan: plan, events: events, home: home, now: now)
        let pred = try XCTUnwrap(feeds.first)
        XCTAssertNil(pred.amountMl, "nursing prediction must never carry a volume")

        let sections = TodayTimeline.sections(events: events, plan: plan, now: now, calendar: cal, baby: .they, feeds: feeds)
        let entry = try XCTUnwrap(sections.first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-nurse" })
        XCTAssertEqual(entry.title, "Feed")
        XCTAssertEqual(entry.detail, "~10:30 AM · start right")
        XCTAssertEqual("\(entry.title) \(entry.detail)", "Feed ~10:30 AM · start right")
        XCTAssertFalse(entry.detail.contains("ml")); XCTAssertFalse(entry.detail.contains("oz"))
        XCTAssertFalse(entry.detail.contains("Breast milk")); XCTAssertFalse(entry.detail.contains("Formula"))
        XCTAssertTrue(entry.spoken?.contains("Start on the right side.") == true, entry.spoken ?? "nil")

        // Due now nursing: "Feed now · start right"
        let dueNow = t(10, 35)
        let dueHome = HomeModel.make(events: events, plan: plan, now: dueNow, calendar: cal)
        let dueFeeds = FeedPrediction.list(plan: plan, events: events, home: dueHome, now: dueNow)
        let dueSections = TodayTimeline.sections(events: events, plan: plan, now: dueNow, calendar: cal, baby: .they, feeds: dueFeeds)
        let dueEntry = try XCTUnwrap(dueSections.first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-nurse" })
        XCTAssertEqual(dueEntry.title, "Feed now · start right")
        XCTAssertTrue(dueEntry.spoken?.contains("Start on the right side.") == true, dueEntry.spoken ?? "nil")

        // Stale breast feed (> 24 h): omit "· start ..."
        let staleEvents = [sleep("s1", t(7, 30), t(8, 30)),
                           breastFeed("br-old", start: t(8, 0, day: 10), end: t(9, 59, day: 10), sides: ["left", "right"])]
        let staleFeeds = FeedPrediction.list(plan: plan, events: staleEvents, home: home, now: now)
        let staleSections = TodayTimeline.sections(events: staleEvents, plan: plan, now: now, calendar: cal, baby: .they, feeds: staleFeeds)
        let staleEntry = try XCTUnwrap(staleSections.first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-nurse" })
        XCTAssertEqual(staleEntry.title, "Feed")
        XCTAssertEqual(staleEntry.detail, "~10:30 AM")
        XCTAssertFalse(staleEntry.spoken?.contains("Start on") == true, staleEntry.spoken ?? "nil")
    }

    func testComingUpBottleRoundingAndThreeBottlesInSevenDaysRule() throws {
        let now = t(10, 0)
        // Midpoint = 114.5 ml -> nearest 5 ml = 115 ml; nearest 0.5 oz = 4 oz (118 ml)
        let row = feedRow("f-bot", likely: t(10, 30), method: "bottle", ml: VolumeRange(min: 112, max: 117))
        let plan = PlanDTO(rows: [row], dayStart: t(7, 0), createdAt: t(7, 0))
        let recentBreast = breastFeed("br1", start: t(8, 0), end: t(8, 20), sides: ["left"])

        // < 3 live bottles in last 7 days (0, 2, 2 + deleted, 2 + 8d old) -> volume suppressed
        let cases: [[EventDTO]] = [
            [recentBreast],
            [recentBreast, bottle("b1", at: now.addingTimeInterval(-86_400)), bottle("b2", at: now.addingTimeInterval(-2 * 86_400))],
            [recentBreast, bottle("b1", at: now.addingTimeInterval(-86_400)), bottle("b2", at: now.addingTimeInterval(-2 * 86_400)),
             bottle("b3-del", at: now.addingTimeInterval(-3 * 86_400), deleted: now.addingTimeInterval(-100))],
            [recentBreast, bottle("b1", at: now.addingTimeInterval(-86_400)), bottle("b2", at: now.addingTimeInterval(-2 * 86_400)),
             bottle("b3-old", at: now.addingTimeInterval(-(7 * 86_400 + 1)))],
        ]
        for (idx, ev) in cases.enumerated() {
            let h = HomeModel.make(events: ev, plan: plan, now: now, calendar: cal)
            let feeds = FeedPrediction.list(plan: plan, events: ev, home: h, now: now)
            XCTAssertNil(feeds.first?.amountMl, "case \(idx): < 3 live bottles in 7d suppresses volume")
            let up = TodayTimeline.sections(events: ev, plan: plan, now: now, calendar: cal, baby: .they, feeds: feeds)
                .first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-bot" }
            XCTAssertEqual(up?.title, "Bottle", "case \(idx)")
            XCTAssertEqual(up?.detail, "~10:30 AM", "case \(idx): no volume and never start side on bottle")
            if let pred = feeds.first {
                let ghostVO = PredictedFeedCard(prediction: pred, now: now, suggestedSide: nil, calendar: cal).voiceOver
                XCTAssertEqual(ghostVO, "Predicted bottle, most likely 10:30 AM", "case \(idx): ring ghost omits amount when < 3 bottles in 7d")
            }
        }

        // >= 3 live bottles in [now - 7d, now]: ml -> "Bottle ~10:30 AM · ~115 ml"
        let fullEvents = [recentBreast] + threeRecentBottles(before: now)
        let h = HomeModel.make(events: fullEvents, plan: plan, now: now, calendar: cal)
        let mlFeeds = FeedPrediction.list(plan: plan, events: fullEvents, home: h, now: now, unit: .ml)
        XCTAssertEqual(mlFeeds.first?.amountMl, 115)
        let mlEntry = try XCTUnwrap(TodayTimeline.sections(events: fullEvents, plan: plan, now: now, calendar: cal, baby: .they, feeds: mlFeeds, unit: .ml)
            .first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-bot" })
        XCTAssertEqual(mlEntry.title, "Bottle")
        XCTAssertEqual(mlEntry.detail, "~10:30 AM · ~115 ml")
        let mlGhostVO = PredictedFeedCard(prediction: try XCTUnwrap(mlFeeds.first), now: now, suggestedSide: nil, calendar: cal).voiceOver
        XCTAssertEqual(mlGhostVO, "Predicted bottle, about 115 millilitres, most likely 10:30 AM")
        XCTAssertFalse(mlEntry.detail.contains("start")); XCTAssertFalse(mlEntry.detail.contains("Formula")); XCTAssertFalse(mlEntry.detail.contains("Breast milk"))

        // oz -> "Bottle ~10:30 AM · ~4 oz"
        let ozFeeds = FeedPrediction.list(plan: plan, events: fullEvents, home: h, now: now, unit: .oz)
        let ozEntry = try XCTUnwrap(TodayTimeline.sections(events: fullEvents, plan: plan, now: now, calendar: cal, baby: .they, feeds: ozFeeds, unit: .oz)
            .first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-bot" })
        XCTAssertEqual(ozEntry.title, "Bottle")
        XCTAssertEqual(ozEntry.detail, "~10:30 AM · ~4 oz")
        XCTAssertFalse(ozEntry.detail.contains("start")); XCTAssertFalse(ozEntry.detail.contains("Formula")); XCTAssertFalse(ozEntry.detail.contains("Breast milk"))
    }

    // MARK: 3. Home next-feed line (LUL-136 + LUL-137)

    func testHomeNextFeedLineNursingAndBottleFormats() throws {
        let now = t(10, 0)
        // Nursing with Left->Right 2 h ago -> "Feed ~10:30 AM · start right"
        let nurseRow = feedRow("f-nurse", likely: t(10, 30), method: "breast")
        let nursePlan = PlanDTO(rows: [nurseRow], dayStart: t(7, 0), createdAt: t(7, 0))
        let nurseEvents = [sleep("s1", t(7, 30), t(8, 30)),
                           breastFeed("br1", start: t(8, 0), end: t(8, 20), sides: ["left", "right"])]
        let nurseHome = HomeModel.make(events: nurseEvents, plan: nursePlan, now: now, calendar: cal)
        let nurseFeeds = FeedPrediction.list(plan: nursePlan, events: nurseEvents, home: nurseHome, now: now)
        let nurseLine = try XCTUnwrap(nurseHome.headlineLine(now: now, calendar: cal, plan: nursePlan, feeds: nurseFeeds))
        XCTAssertEqual(nurseLine.text, "Feed ~10:30\u{00A0}AM · start right")
        XCTAssertTrue(nurseLine.spoken.contains("Start on the right side."), nurseLine.spoken)

        // Nursing without side -> "Feed ~10:30 AM"
        let noSideEvents = [sleep("s1", t(7, 30), t(8, 30))]
        let noSideFeeds = FeedPrediction.list(plan: nursePlan, events: noSideEvents, home: nurseHome, now: now)
        let noSideLine = try XCTUnwrap(nurseHome.headlineLine(now: now, calendar: cal, plan: nursePlan, feeds: noSideFeeds))
        XCTAssertEqual(noSideLine.text, "Feed ~10:30\u{00A0}AM")

        // Bottle with >= 3 bottles in 7d (ml and oz)
        let botRow = feedRow("f-bot", likely: t(10, 30), method: "bottle", ml: VolumeRange(min: 112, max: 117))
        let botPlan = PlanDTO(rows: [botRow], dayStart: t(7, 0), createdAt: t(7, 0))
        let botEvents = [sleep("s1", t(7, 30), t(8, 30))] + threeRecentBottles(before: now)
        let botHome = HomeModel.make(events: botEvents, plan: botPlan, now: now, calendar: cal)
        let mlLine = try XCTUnwrap(botHome.headlineLine(now: now, calendar: cal, plan: botPlan,
                                                        feeds: FeedPrediction.list(plan: botPlan, events: botEvents, home: botHome, now: now, unit: .ml)))
        XCTAssertEqual(mlLine.text, "Bottle ~10:30\u{00A0}AM · ~115 ml")
        let ozLine = try XCTUnwrap(botHome.headlineLine(now: now, calendar: cal, plan: botPlan,
                                                        feeds: FeedPrediction.list(plan: botPlan, events: botEvents, home: botHome, now: now, unit: .oz)))
        XCTAssertEqual(ozLine.text, "Bottle ~10:30\u{00A0}AM · ~4 oz")
        // < 3 bottles -> time only
        let noVolLine = try XCTUnwrap(botHome.headlineLine(now: now, calendar: cal, plan: botPlan,
                                                           feeds: FeedPrediction.list(plan: botPlan, events: noSideEvents, home: botHome, now: now, unit: .ml)))
        XCTAssertEqual(noVolLine.text, "Bottle ~10:30\u{00A0}AM")
    }

    // MARK: 4. Lock Screen Live Activity (LUL-136 + LUL-137)

    func testLockScreenNursingStartSideAndBottleFormat() throws {
        // Nursing due at 9:15 AM, with Left->Right breast feed finished 2 h ago
        let now = t(9, 20)
        let nurseRow = feedRow("f-nurse", likely: t(9, 15), method: "breast", ml: VolumeRange(min: 110, max: 130))
        let nursePlan = PlanDTO(rows: [nurseRow], dayStart: t(6, 0), createdAt: t(6, 0))
        let nurseEvents = [breastFeed("br1", start: t(7, 0), end: t(7, 20), sides: ["left", "right"])]
        let nurseState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: nursePlan, events: nurseEvents, now: now, isNight: false, nightStartedAt: nil
        )))
        XCTAssertNil(nurseState.feedAmountMl, "nursing Live Activity must never carry volume")
        let full = LullActivityPresentation(babyId: "b", style: .full, state: nurseState, now: now, calendar: cal)
        XCTAssertEqual(full.targetLabel, "Breast feed · due 9:15 AM · start right")
        XCTAssertTrue(full.accessibilityLabel.contains("Start on the right side."), full.accessibilityLabel)
        let compact = LullActivityPresentation(babyId: "b", style: .compact, state: nurseState, now: now, calendar: cal)
        XCTAssertEqual(compact.targetLabel, "Breast feed · due 9:15a", "compact style must NEVER show start side")
        XCTAssertFalse(compact.accessibilityLabel.contains("Start on"), compact.accessibilityLabel)

        // Bottle upcoming at 10:30 AM (now 10:10 AM)
        let botNow = t(10, 10)
        let botRow = feedRow("f-bot", likely: t(10, 30), method: "bottle", ml: VolumeRange(min: 112, max: 117))
        let botPlan = PlanDTO(rows: [botRow], dayStart: t(7, 0), createdAt: t(7, 0))

        // < 3 bottles -> no volume, never start side
        let noVolState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: botPlan, events: [breastFeed("br2", start: t(8, 0), end: t(8, 20), sides: ["left"])], now: botNow, isNight: false, nightStartedAt: nil
        )))
        XCTAssertNil(noVolState.feedAmountMl)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: noVolState, now: botNow, calendar: cal).targetLabel, "Bottle ~10:30 AM")

        // >= 3 bottles -> ml & oz formats
        let botEvents = [breastFeed("br2", start: t(8, 0), end: t(8, 20), sides: ["left"])] + threeRecentBottles(before: botNow)
        let mlState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: botPlan, events: botEvents, now: botNow, isNight: false, nightStartedAt: nil, volumeUnit: .ml
        )))
        XCTAssertEqual(mlState.feedAmountMl, 115)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: mlState, now: botNow, calendar: cal).targetLabel, "Bottle ~10:30 AM · ~115 ml")

        let ozState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: botPlan, events: botEvents, now: botNow, isNight: false, nightStartedAt: nil, volumeUnit: .oz
        )))
        XCTAssertEqual(ozState.feedAmountMl, 118)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: ozState, now: botNow, calendar: cal).targetLabel, "Bottle ~10:30 AM · ~4 oz")
    }

    // MARK: 5. Pre-LUL-137 method == nil + feedingTypes guards (LUL-136 + LUL-137)

    func testUnknownMethodRespectsFeedingTypesForStartSide() async throws {
        let now = t(10, 0)
        // Pre-LUL-137 plan row: method == nil, volumeMl == nil
        let unknownRow = feedRow("f-unk", likely: t(10, 30), method: nil, ml: nil)
        let plan = PlanDTO(rows: [unknownRow], dayStart: t(7, 0), createdAt: t(7, 0))

        // Breast baby: unknown method with no volume allows start side
        let breastBaby = BabyDTO(id: "b-br", name: "Nora", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        let (breastStore, _) = try await makeStore(now: now, baby: breastBaby, plan: plan)
        breastStore.startFeed(side: "left", at: t(8, 0))
        breastStore.switchFeedSide(to: "right")
        breastStore.finishFeed(at: t(8, 20))
        let breastUp = TodayTimeline.sections(events: breastStore.events, plan: breastStore.plan, now: now, calendar: cal, baby: breastStore.ref,
                                              feeds: breastStore.feedPredictions)
            .first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-unk" }
        XCTAssertEqual(breastUp?.detail, "~10:30 AM · start right", "breast baby with pre-LUL-137 volumeless row shows start side")

        // Formula-only & pumped-only babies: NEVER show start side even if a breast event exists
        for types in [["formula"], ["pumped"], ["formula", "pumped"]] {
            let baby = BabyDTO(id: "b-\(types.joined())", name: "Milo", birthDate: "2026-06-01", dueDate: nil, feedingTypes: types, pronoun: "he")
            let (store, _) = try await makeStore(now: now, baby: baby, plan: plan)
            store.startFeed(side: "left", at: t(8, 0))
            store.finishFeed(at: t(8, 20))
            let up = TodayTimeline.sections(events: store.events, plan: store.plan, now: now, calendar: cal, baby: store.ref,
                                            feeds: store.feedPredictions)
                .first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-f-unk" }
            XCTAssertEqual(up?.detail, "~10:30 AM", "\(types) baby must NEVER show start side")
            XCTAssertFalse(up?.spoken?.contains("Start on") == true, up?.spoken ?? "nil")
        }
    }

    // MARK: 6. Codable backward-compatibility, fallbacks & Dynamic Island exclusion (LUL-136 + LUL-137)

    func testContentStateSuggestedSideCodableCompatIslandExclusionAndFallbacks() throws {
        typealias State = LullActivityAttributes.ContentState
        // Legacy APNs / live-activities.json payload without `suggestedSide` decodes cleanly as nil
        let legacyJSON = #"{"schemaVersion":1,"babyName":"Theo","babyColorIndex":2,"showBabyName":true,"phase":"feed_due","feedMethod":"breast","targetKind":"feed_now","targetTimeAt":1797000000}"#
        let decodedLegacy = try JSONDecoder().decode(State.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decodedLegacy.suggestedSide)

        // Round-trip with suggestedSide set
        var withSide = decodedLegacy
        withSide.suggestedSide = "right"
        let roundTripped = try JSONDecoder().decode(State.self, from: JSONEncoder().encode(withSide))
        XCTAssertEqual(roundTripped.suggestedSide, "right")

        // keepingShownWindow keeps shown.windowStartAt and preserves local.suggestedSide
        var shown = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .feedUpcoming,
                          planRowId: "f1", feedMethod: "breast", windowStartAt: 1000, windowEndAt: 2800,
                          targetKind: .feedAt, targetTimeAt: 2800)
        var local = shown
        local.windowStartAt = 1005
        local.suggestedSide = "left"
        let merged = LiveActivityProjection.keepingShownWindow(local, shown: shown)
        XCTAssertEqual(merged.windowStartAt, 1000)
        XCTAssertEqual(merged.suggestedSide, "left")

        // Dynamic Island targetLabel NEVER shows start side; Lock Screen fallback drops side/volume while keeping time
        let nurseAt = t(9, 15)
        let nurseState = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .feedDue,
                               planRowId: "f-nurse", feedMethod: "breast", targetKind: .feedNow,
                               targetTimeAt: floor(nurseAt.timeIntervalSince1970), suggestedSide: "right")
        let nursePres = LullActivityPresentation(babyId: "b", style: .full, state: nurseState, now: t(9, 20), calendar: cal)
        XCTAssertEqual(nursePres.targetLabel, "Breast feed · due 9:15 AM · start right")
        XCTAssertEqual(nursePres.targetLabelFallback, "Breast feed · due 9:15 AM")
        XCTAssertEqual(nursePres.islandTargetLabel, "Breast feed · due 9:15 AM", "Dynamic Island must NEVER show start side")

        let botAt = t(10, 30)
        let botState = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .feedUpcoming,
                             planRowId: "f-bot", feedMethod: "bottle", feedAmountMl: 118, targetKind: .feedAt,
                             targetTimeAt: floor(botAt.timeIntervalSince1970), volumeUnit: "oz", suggestedSide: "right")
        let botPres = LullActivityPresentation(babyId: "b", style: .full, state: botState, now: t(10, 10), calendar: cal)
        XCTAssertEqual(botPres.targetLabel, "Bottle ~10:30 AM · ~4 oz", "bottles never show start side even if suggestedSide set")
        XCTAssertEqual(botPres.targetLabelFallback, "Bottle ~10:30 AM", "tight width drops volume, keeps time")
        XCTAssertFalse(botPres.accessibilityLabel.contains("Start on"), botPres.accessibilityLabel)

        // Home next-feed line compactText drops volume/side, keeps time
        let botRow = feedRow("f-bot", likely: t(10, 30), method: "bottle", ml: VolumeRange(min: 112, max: 117))
        let botPlan = PlanDTO(rows: [botRow], dayStart: t(7, 0), createdAt: t(7, 0))
        let botEv = [sleep("s1", t(7, 30), t(8, 30))] + threeRecentBottles(before: t(10, 0))
        let botHome = HomeModel.make(events: botEv, plan: botPlan, now: t(10, 0), calendar: cal)
        let botLine = try XCTUnwrap(botHome.headlineLine(now: t(10, 0), calendar: cal, plan: botPlan,
                                                         feeds: FeedPrediction.list(plan: botPlan, events: botEv, home: botHome, now: t(10, 0), unit: .ml)))
        XCTAssertEqual(botLine.text, "Bottle ~10:30\u{00A0}AM · ~115 ml")
        XCTAssertEqual(botLine.compactText, "Bottle ~10:30\u{00A0}AM")

        // LiveActivityProjection feedingTypes guard for formula-only baby on pre-LUL-137 unknown row
        let unkRow = feedRow("f-unk", likely: t(10, 30), method: nil, ml: nil)
        let unkPlan = PlanDTO(rows: [unkRow], dayStart: t(7, 0), createdAt: t(7, 0))
        let recentBreast = [breastFeed("br1", start: t(8, 0), end: t(8, 20), sides: ["left"])]
        let formulaProj = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Milo", colorIndex: 1, babyCount: 1, dreamFeedOn: false,
            plan: unkPlan, events: recentBreast, now: t(10, 10), isNight: false, nightStartedAt: nil, feedingTypes: ["formula"]
        )))
        XCTAssertNil(formulaProj.suggestedSide, "formula-only baby never gets suggestedSide")
        let breastProj = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Nora", colorIndex: 1, babyCount: 1, dreamFeedOn: false,
            plan: unkPlan, events: recentBreast, now: t(10, 10), isNight: false, nightStartedAt: nil, feedingTypes: ["breast"]
        )))
        XCTAssertEqual(breastProj.suggestedSide, "right", "breast baby with pre-LUL-137 volumeless row gets suggestedSide")

        // Dynamic Island presentation (includeSide: false) omits start side from both targetLabel and VoiceOver
        let islandPres = LullActivityPresentation(babyId: "b", style: .full, state: nurseState, now: t(9, 20), calendar: cal, includeSide: false)
        XCTAssertEqual(islandPres.targetLabel, "Breast feed · due 9:15 AM")
        XCTAssertFalse(islandPres.accessibilityLabel.contains("Start on"), islandPres.accessibilityLabel)

        // When targetTimeAt is nil (visual omits start side), VoiceOver also omits start side (1:1 match)
        var noTimeNurse = nurseState
        noTimeNurse.targetTimeAt = nil
        let noTimePres = LullActivityPresentation(babyId: "b", style: .full, state: noTimeNurse, now: t(9, 20), calendar: cal)
        XCTAssertEqual(noTimePres.targetLabel, "Breast feed")
        XCTAssertFalse(noTimePres.accessibilityLabel.contains("Start on"), noTimePres.accessibilityLabel)
    }

    func testDayRingModelForwardsFeedingTypesToPredictedFeeds() throws {
        let now = t(10, 0)
        let unkRow = feedRow("f-unk", likely: t(10, 30), method: nil, ml: nil)
        let plan = PlanDTO(rows: [unkRow], dayStart: t(7, 0), createdAt: t(7, 0))
        let events = [sleep("s1", t(7, 30), t(8, 30)),
                      breastFeed("br1", start: t(8, 0), end: t(8, 20), sides: ["left", "right"])]
        let home = HomeModel.make(events: events, plan: plan, now: now, calendar: cal)

        let breastRing = DayRingModel.make(events: events, plan: plan, now: now, calendar: cal, home: home,
                                           feedPaused: false, planIsStale: false, feedingTypes: ["breast"])
        XCTAssertEqual(breastRing.predictedFeeds.first?.suggestedSide, "right", "breast baby keeps start side on pre-LUL-137 row")

        for types in [["formula"], ["pumped"], ["formula", "pumped"]] {
            let ring = DayRingModel.make(events: events, plan: plan, now: now, calendar: cal, home: home,
                                         feedPaused: false, planIsStale: false, feedingTypes: types)
            XCTAssertNil(ring.predictedFeeds.first?.suggestedSide, "\(types) baby suppresses start side on DayRingModel")
        }
    }

    // MARK: 7. Lock Screen Option B + 1 rule candidate ordering (LUL-136 + LUL-137 r5)

    func testLockScreenTargetCandidatesOptionB() {
        typealias State = LullActivityAttributes.ContentState
        typealias Candidate = LullActivityPresentation.LockScreenTargetCandidate
        let awakeAt = floor(t(8, 21).timeIntervalSince1970)
        let targetAt = floor(t(10, 0).timeIntervalSince1970)
        let now = t(10, 0)

        func makeState(phase: LullActivityPhase, target: LullActivityTargetKind, method: String?, ml: Int? = nil, unit: String? = nil,
                       side: String? = nil, awake: Double? = awakeAt, asleep: Double? = nil, dream: Bool? = nil) -> State {
            var s = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: phase,
                          planRowId: "f1", isDreamFeed: dream, feedMethod: method, feedAmountMl: ml,
                          targetKind: target, targetTimeAt: targetAt,
                          asleepSinceAt: asleep, volumeUnit: unit, suggestedSide: side)
            s.awakeSinceAt = awake
            if phase == .nap { s.startedAt = floor(t(9, 0).timeIntervalSince1970) }
            return s
        }

        // 1. Nursing WITH start side + elapsed -> 4 candidates, Candidate 1 omits "Breast feed"
        let nurseUpcoming = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedUpcoming, target: .feedAt, method: "breast", side: "right"),
            now: t(9, 45), calendar: cal
        )
        XCTAssertEqual(nurseUpcoming.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "due 10:00 AM · start right"),
            Candidate(includeElapsed: true, label: "Breast feed · 10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Breast feed · 10:00 AM"),
        ])
        XCTAssertTrue(nurseUpcoming.accessibilityLabel.contains("Start on the right side."), "VoiceOver stays untouched")

        let nurseDue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "breast", side: "right"),
            now: now, calendar: cal
        )
        XCTAssertEqual(nurseDue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "due 10:00 AM · start right"),
            Candidate(includeElapsed: true, label: "Breast feed · due 10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Breast feed · due 10:00 AM"),
        ])

        let nurseOverdue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedOverdue, target: .feedNow, method: "breast", side: "left"),
            now: t(10, 20), calendar: cal
        )
        XCTAssertEqual(nurseOverdue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "was due 10:00 AM · start left"),
            Candidate(includeElapsed: true, label: "Breast feed · was due 10:00 AM"),
            Candidate(includeElapsed: true, label: "was due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Breast feed · was due 10:00 AM"),
        ])

        // 2. Bottle WITH volume + elapsed -> 4 candidates, Candidate 1 omits "Bottle"
        let bottleUpcoming = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedUpcoming, target: .feedAt, method: "bottle", ml: 120),
            now: t(9, 45), calendar: cal
        )
        XCTAssertEqual(bottleUpcoming.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "due 10:00 AM · ~120 ml"),
            Candidate(includeElapsed: true, label: "Bottle ~10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Bottle ~10:00 AM"),
        ])

        let bottleDue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "bottle", ml: 120),
            now: now, calendar: cal
        )
        XCTAssertEqual(bottleDue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "due 10:00 AM · ~120 ml"),
            Candidate(includeElapsed: true, label: "Bottle · due 10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Bottle · due 10:00 AM"),
        ])

        let bottleDueOz = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "bottle", ml: 118, unit: "oz"),
            now: now, calendar: cal
        )
        XCTAssertEqual(bottleDueOz.lockScreenTargetCandidates.first,
                       Candidate(includeElapsed: true, label: "due 10:00 AM · ~4 oz"))

        let bottleOverdue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedOverdue, target: .feedNow, method: "bottle", ml: 120),
            now: t(10, 20), calendar: cal
        )
        XCTAssertEqual(bottleOverdue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "was due 10:00 AM · ~120 ml"),
            Candidate(includeElapsed: true, label: "Bottle · was due 10:00 AM"),
            Candidate(includeElapsed: true, label: "was due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Bottle · was due 10:00 AM"),
        ])

        // 3. Nursing WITH NO side + elapsed -> 3 candidates, Candidate 1 keeps "Breast feed"
        let nurseNoSideUpcoming = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedUpcoming, target: .feedAt, method: "breast", side: nil),
            now: t(9, 45), calendar: cal
        )
        XCTAssertEqual(nurseNoSideUpcoming.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "Breast feed · 10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Breast feed · 10:00 AM"),
        ])

        let nurseNoSideDue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "breast", side: nil),
            now: now, calendar: cal
        )
        XCTAssertEqual(nurseNoSideDue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "Breast feed · due 10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Breast feed · due 10:00 AM"),
        ])

        let nurseNoSideOverdue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedOverdue, target: .feedNow, method: "breast", side: nil),
            now: t(10, 20), calendar: cal
        )
        XCTAssertEqual(nurseNoSideOverdue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "Breast feed · was due 10:00 AM"),
            Candidate(includeElapsed: true, label: "was due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Breast feed · was due 10:00 AM"),
        ])

        // 4. Bottle with < 3 bottles (feedAmountMl == nil) + elapsed -> 3 candidates, Candidate 1 keeps "Bottle"
        let bottleNoVolUpcoming = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedUpcoming, target: .feedAt, method: "bottle", ml: nil),
            now: t(9, 45), calendar: cal
        )
        XCTAssertEqual(bottleNoVolUpcoming.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "Bottle ~10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Bottle ~10:00 AM"),
        ])

        let bottleNoVolDue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "bottle", ml: nil),
            now: now, calendar: cal
        )
        XCTAssertEqual(bottleNoVolDue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "Bottle · due 10:00 AM"),
            Candidate(includeElapsed: true, label: "due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Bottle · due 10:00 AM"),
        ])

        let bottleNoVolOverdue = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedOverdue, target: .feedNow, method: "bottle", ml: nil),
            now: t(10, 20), calendar: cal
        )
        XCTAssertEqual(bottleNoVolOverdue.lockScreenTargetCandidates, [
            Candidate(includeElapsed: true, label: "Bottle · was due 10:00 AM"),
            Candidate(includeElapsed: true, label: "was due 10:00 AM"),
            Candidate(includeElapsed: false, label: "Bottle · was due 10:00 AM"),
        ])

        // 5. Asleep / dream feed (elapsed == nil) -> empty candidates; keeps full targetLabel + targetLabelFallback unchanged
        let dreamNoAwake = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "bottle", ml: 120, awake: nil, dream: true),
            now: now, calendar: cal
        )
        XCTAssertTrue(dreamNoAwake.lockScreenTargetCandidates.isEmpty)
        XCTAssertEqual(dreamNoAwake.targetLabel, "Dream feed · due 10:00 AM · ~120 ml")
        XCTAssertEqual(dreamNoAwake.targetLabelFallback, "Dream feed · due 10:00 AM")

        let dreamAsleep = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "bottle", ml: 120, awake: awakeAt, asleep: floor(t(9, 0).timeIntervalSince1970), dream: true),
            now: now, calendar: cal
        )
        XCTAssertTrue(dreamAsleep.lockScreenTargetCandidates.isEmpty)

        // 6. Non-feed phases (nap, bedtime) & .compact style & Dynamic Island (includeSide: false) remain untouched
        let napSoon = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .putDownSoon, target: .idealDown, method: nil),
            now: now, calendar: cal
        )
        XCTAssertTrue(napSoon.lockScreenTargetCandidates.isEmpty)
        XCTAssertEqual(napSoon.targetLabel, "Ideal 10:00 AM")

        let asleepNap = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .nap, target: .wakeIn, method: nil),
            now: now, calendar: cal
        )
        XCTAssertTrue(asleepNap.lockScreenTargetCandidates.isEmpty)

        let watchSmartStack = LullActivityPresentation(
            babyId: "b", style: .compact,
            state: makeState(phase: .feedDue, target: .feedNow, method: "breast", side: "right"),
            now: now, calendar: cal
        )
        XCTAssertTrue(watchSmartStack.lockScreenTargetCandidates.isEmpty)

        let island = LullActivityPresentation(
            babyId: "b", style: .full,
            state: makeState(phase: .feedDue, target: .feedNow, method: "breast", side: "right"),
            now: now, calendar: cal, includeSide: false
        )
        XCTAssertEqual(island.islandTargetLabel, "Breast feed · due 10:00 AM")
        XCTAssertFalse(island.accessibilityLabel.contains("Start on"), island.accessibilityLabel)
        XCTAssertFalse(island.lockScreenTargetCandidates.contains { $0.label.contains("start right") })
    }

    // MARK: 8. End-to-end LiveActivityManager.projectedState(forBaby:) (LUL-136 + LUL-137 r6)

    func testLiveActivityManagerProjectedStateEndToEnd() async throws {
        typealias Candidate = LullActivityPresentation.LockScreenTargetCandidate
        let now = t(10, 0)
        let wakeAt = t(8, 15)

        // 1. Nursing baby: finished morning sleep + finished left-start breast feed 100 min ago + due breast feed row
        let nurseBaby = BabyDTO(id: "b-nurse-e2e", name: "Nora", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        let nurseRow = feedRow("f-nurse-due", likely: now, method: "breast", ml: nil, dueNow: true)
        let nursePlan = PlanDTO(rows: [nurseRow], dayStart: t(7, 0), createdAt: now)
        let (nurseStore, nurseMock) = try await makeStore(now: now, baby: nurseBaby, plan: nursePlan)
        _ = nurseStore.logSleep(start: t(6, 45), end: wakeAt, location: "crib")
        _ = nurseStore.startFeed(side: "left", at: t(8, 20))
        _ = nurseStore.finishFeed(at: t(8, 35))
        await nurseStore.flush()

        let nurseManager = LiveActivityManager(
            store: nurseStore, api: nurseMock, host: FakeHost(),
            defaults: UserDefaults(suiteName: "lull.e2e.nurse.\(UUID().uuidString)")!
        )
        let nurseState = try XCTUnwrap(nurseManager.projectedState(forBaby: nurseBaby.id))
        XCTAssertEqual(nurseState.phaseKind, .feedDue)
        XCTAssertEqual(nurseState.awakeSinceAt, floor(wakeAt.timeIntervalSince1970), "awake feed prompt must carry awakeSinceAt")
        XCTAssertEqual(nurseState.suggestedSide, "right", "left-start breast feed 100 min ago alternates to start right")
        XCTAssertNil(nurseState.feedAmountMl, "nursing Live Activity must never carry volume")
        let nursePres = LullActivityPresentation(babyId: nurseBaby.id, style: .full, state: nurseState, now: now, calendar: cal)
        XCTAssertEqual(nursePres.lockScreenTargetCandidates.first,
                       Candidate(includeElapsed: true, label: "due 10:00 AM · start right"))

        // 2. Bottle baby: finished morning sleep + 3 logged bottles in last 7 d + due bottle row
        let bottleBaby = BabyDTO(id: "b-bottle-e2e", name: "Milo", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["formula"], pronoun: "he")
        let bottleRow = feedRow("f-bot-due", likely: now, method: "bottle", ml: VolumeRange(min: 118, max: 122), dueNow: true)
        let bottlePlan = PlanDTO(rows: [bottleRow], dayStart: t(7, 0), createdAt: now)
        let (bottleStore, bottleMock) = try await makeStore(now: now, baby: bottleBaby, plan: bottlePlan)
        _ = bottleStore.logSleep(start: t(6, 45), end: wakeAt, location: "crib")
        _ = bottleStore.logBottle(ml: 120, milk: "formula", offered: 120, at: t(8, 0, day: 10))
        _ = bottleStore.logBottle(ml: 120, milk: "formula", offered: 120, at: t(14, 0, day: 10))
        _ = bottleStore.logBottle(ml: 120, milk: "formula", offered: 120, at: t(20, 0, day: 10))
        await bottleStore.flush()

        let bottleManager = LiveActivityManager(
            store: bottleStore, api: bottleMock, host: FakeHost(),
            defaults: UserDefaults(suiteName: "lull.e2e.bottle.\(UUID().uuidString)")!
        )
        let bottleState = try XCTUnwrap(bottleManager.projectedState(forBaby: bottleBaby.id))
        XCTAssertEqual(bottleState.phaseKind, .feedDue)
        XCTAssertEqual(bottleState.awakeSinceAt, floor(wakeAt.timeIntervalSince1970), "awake bottle prompt must carry awakeSinceAt")
        XCTAssertEqual(bottleState.feedAmountMl, 120, "3 bottles in 7 d enables rounded 120 ml prediction")
        XCTAssertNil(bottleState.suggestedSide, "bottle Live Activity must never carry suggestedSide")
        let bottlePres = LullActivityPresentation(babyId: bottleBaby.id, style: .full, state: bottleState, now: now, calendar: cal)
        XCTAssertEqual(bottlePres.lockScreenTargetCandidates.first,
                       Candidate(includeElapsed: true, label: "due 10:00 AM · ~120 ml"))
    }
}
