import XCTest
import SwiftData
@testable import Lull

/// Predicted feeds (plan rows of kind "feed"): ghosts on the ring, their card with Log it, "Feed now" when overdue, the centre's
/// "Feed in", and the day feed's "Coming up".
@MainActor final class FeedPredictionTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    /// Kept for the whole run: a store's write still on its way must not outlive its database (as in the other store tests).
    static var containers: [ModelContainer] = []
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    /// A bottle around 2:40 (2:25 – 2:55, 110–130 ml) and a breast feed around 4:15 (4:00 – 4:30); nap 3 at 2:55 is later than the bottle.
    func feedRow(_ id: String, _ e: Date, _ l: Date, _ la: Date, method: String?, ml: VolumeRange? = nil, dueNow: Bool? = nil, why: String? = nil,
                 dueAt: Date? = nil) -> PlanRow {
        var r = PlanRow(id: id, kind: PlanKind.feed, earliest: e, likely: l, latest: la, why: why)
        r.method = method; r.volumeMl = ml; r.dueNow = dueNow; r.dueAt = dueAt
        return r
    }
    func plan(feeds: [PlanRow]? = nil) -> PlanDTO {
        let nap = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(16, 40), likely: t(16, 55), latest: t(17, 10),
                          gradient: Gradient(cueFrom: t(16, 35), idealDown: t(16, 55), mustDownBy: t(17, 10), shouldWakeBy: t(17, 40)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        let f = feeds ?? [feedRow("feed-1", t(14, 25), t(14, 40), t(14, 55), method: "bottle", ml: VolumeRange(min: 110, max: 130), why: "About 3 h since the last bottle."),
                          feedRow("feed-2", t(16, 0), t(16, 15), t(16, 30), method: "breast")]
        return PlanDTO(rows: [nap, bed] + f, dayStart: t(7, 5), createdAt: t(7))
    }
    func stir(_ at: Date) -> EventDTO { EventDTO(id: "st", type: EventKind.stir, start: at, end: nil, payload: ["level": "stirring"], updatedAt: at) }
    func napped() -> [EventDTO] {
        // 3 live bottles in the last 7 days (2 prior days + today's 11:40) so bottle volume predictions are enabled (LUL-137)
        [bottle("b-2", t(11, 40).addingTimeInterval(-2 * 86_400)),
         bottle("b-1", t(11, 40).addingTimeInterval(-86_400)),
         sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(12, 38)), bottle("b0", t(11, 40))]
    }
    func predictions(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> [FeedPrediction] {
        let p = p ?? plan()
        return FeedPrediction.list(plan: p, events: ev, home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), now: now)
    }

    // MARK: Decoding

    func testAFeedRowDecodesItsMethodVolumeAndDueNow() throws {
        let json = #"{"id":"feed-1","kind":"feed","earliest":"2026-12-11T14:25:00Z","likely":"2026-12-11T14:40:00Z","latest":"2026-12-11T14:55:00Z","method":"bottle","volumeMl":{"min":110,"max":130},"dueNow":true,"why":"About 3 h since the last bottle.","confidence":"medium"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let r = try d.decode(PlanRow.self, from: Data(json.utf8))
        XCTAssertEqual(r.kind, PlanKind.feed); XCTAssertEqual(r.method, "bottle"); XCTAssertEqual(r.dueNow, true)
        XCTAssertEqual(r.volumeMl, VolumeRange(min: 110, max: 130)); XCTAssertFalse(r.isSleep)
        let odd = #"{"id":"f","kind":"feed","earliest":"2026-12-11T14:25:00Z","likely":"2026-12-11T14:40:00Z","latest":"2026-12-11T14:55:00Z","method":7,"dueNow":"yes"}"#
        let o = try d.decode(PlanRow.self, from: Data(odd.utf8))
        XCTAssertNil(o.method); XCTAssertNil(o.dueNow, "an odd field is dropped, not an error")
    }

    // MARK: Which predictions show

    func testUpcomingFeedsAreGhostsAtTheirLikelyTime() {
        let p = predictions(napped(), now: t(14, 15))
        XCTAssertEqual(p.map(\.id), ["feed-1", "feed-2"])
        XCTAssertEqual(p[0].at, t(14, 40)); XCTAssertFalse(p[0].isDueNow)
        XCTAssertFalse(p[0].isInWindow(now: t(14, 15)), "the window opens at 2:25")
        XCTAssertTrue(p[0].isInWindow(now: t(14, 30)))
        XCTAssertEqual(p[0].method, .bottle); XCTAssertEqual(p[1].method, .breast)
    }

    func testAFeedLoggedSinceTheWindowOpenedCoversThePrediction() {
        let p = predictions(napped() + [bottle("b1", t(14, 30))], now: t(14, 35))
        XCTAssertEqual(p.map(\.id), ["feed-2"], "the bottle at 2:30 is that feed")
    }

    func testAFeedLoggedBeforeTheWindowButAfterThePlanCoversTheNextPredictionOnly() {
        // the plan was made at 7:00; at 2:15 the parent logs a bottle early (Log it, or by hand): that is the 2:40 feed, not the 4:15 one
        let p = predictions(napped() + [bottle("early", t(14, 15))], now: t(14, 16))
        XCTAssertEqual(p.map(\.id), ["feed-2"])
        // a feed from before the plan was made covers nothing
        let older = plan(); var made = older; made.createdAt = t(12)
        XCTAssertEqual(predictions(napped(), now: t(14, 16), plan: made).map(\.id), ["feed-1", "feed-2"], "11:40 is before the plan")
    }

    // MARK: Which feed covers which prediction

    func testOneFeedAfterTheSecondOpensLeavesNoFeedNow() {
        // 2:40 bottle and 4:15 breast feed; a feed at 4:05 is the 4:15 one, and the 2:40 one is superseded, not "Feed now"
        let ev = napped() + [bottle("b1", t(16, 5))]
        XCTAssertEqual(predictions(ev, now: t(16, 10)).map(\.id), [])
        XCTAssertEqual(predictions(ev, now: t(16, 20)).map(\.id), [], "past 4:15 too: no Feed now right after a feed")
    }

    func testAFeedThePlannerAlreadyKnewDoesNotSupersedeItsDueFeed() {
        // the plan made at 2:00 knew the 1:40 bottle and still says a feed is due at 2:20: "Feed now"
        var p = plan(feeds: [feedRow("feed-1", t(14, 5), t(14, 20), t(14, 35), method: "bottle", dueNow: true)]); p.createdAt = t(14)
        let ev = napped() + [bottle("b1", t(13, 40))]
        XCTAssertEqual(predictions(ev, now: t(14, 25), plan: p).map(\.isDueNow), [true])
        // a feed after the plan was made does supersede it
        XCTAssertEqual(predictions(ev + [bottle("b2", t(14, 22))], now: t(14, 25), plan: p).map(\.id), [])
    }

    // MARK: What the plan knew: the write, not the feed's start

    func duePlan(logRev: Int? = nil) -> PlanDTO {
        var p = plan(feeds: [feedRow("feed-1", t(14, 5), t(14, 20), t(14, 35), method: "bottle", dueNow: true)]); p.createdAt = t(14); p.logRev = logRev
        return p
    }
    func written(_ id: String, start: Date, at write: Date) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: start, end: start, payload: ["takenMl": 120], updatedAt: write)
    }
    func list(_ ev: [EventDTO], now: Date, plan p: PlanDTO, knowledge k: FeedKnowledge = FeedKnowledge()) -> [FeedPrediction] {
        FeedPrediction.list(plan: p, events: ev, home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), now: now, knowledge: k)
    }

    func testABackdatedBottleWrittenAfterThePlanSupersedesItsDueFeed() {
        // the plan made at 2:00 has the 2:20 feed due; at 2:24 the parent logs a bottle given at 1:50
        let ev = napped() + [written("late-log", start: t(13, 50), at: t(14, 24))]
        XCTAssertEqual(list(ev, now: t(14, 25), plan: duePlan()).map(\.id), [], "no Feed now: the plan never saw that bottle")
        // the planner-knew case stays: a 1:40 bottle written at 1:41, before the plan
        XCTAssertEqual(list(napped() + [written("known", start: t(13, 40), at: t(13, 41))], now: t(14, 25), plan: duePlan()).map(\.isDueNow), [true])
    }

    func testAWriteNotYetOnTheServerIsNewToThePlanWhateverThePhonesClock() {
        // the phone's clock is behind: its 2:24 write is stamped 1:55, before the plan's 2:00
        let ev = napped() + [written("b", start: t(13, 50), at: t(13, 55))]
        XCTAssertEqual(list(ev, now: t(14, 25), plan: duePlan()).map(\.isDueNow), [true], "by the clocks alone it looks known")
        XCTAssertEqual(list(ev, now: t(14, 25), plan: duePlan(), knowledge: FeedKnowledge(unsynced: ["b"])).map(\.id), [], "still queued: new to the plan")
        // sent and answered with rev 12; the plan in force has seen up to 10
        XCTAssertEqual(list(ev, now: t(14, 25), plan: duePlan(logRev: 10), knowledge: FeedKnowledge(writeRevs: ["b": 12])).map(\.id), [], "the plan is older than the write")
        XCTAssertEqual(list(ev, now: t(14, 25), plan: duePlan(logRev: 12), knowledge: FeedKnowledge(writeRevs: ["b": 12])).map(\.isDueNow), [true],
                       "a plan that saw it and still says due")
    }

    func testTheStoreKnowsItsQueuedWritesAndTheRevisionsOfItsAnsweredOnes() throws {
        let mock = MockAPIClient(clock: { self.t(14, 25) }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t(14, 25) }, calendar: cal)
        s.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.feedknow.\(UUID().uuidString)")!)
        let e = s.logBottle(ml: 120, milk: "formula", offered: 120, at: t(13, 50))
        XCTAssertTrue(s.feedKnowledge.unsynced.contains(e.id), "logged, not sent yet")
        s.noteWrite(rev: 12, eventID: e.id)
        XCTAssertEqual(s.feedKnowledge.writeRevs[e.id], 12)
        s.wipeLocal()
        XCTAssertEqual(s.feedKnowledge.writeRevs, [:])
    }

    func testNoFeedNowRightAfterABottle() {
        // the 2:40 bottle given late, at 2:45: at 2:50 it is not "Feed now", and the 4:15 feed still shows
        XCTAssertEqual(predictions(napped() + [bottle("b1", t(14, 45))], now: t(14, 50)).map(\.id), ["feed-2"])
    }

    func testEachFeedGoesToTheNearestPrediction() {
        let rows = [feedRow("a", t(14, 25), t(14, 40), t(14, 55), method: "bottle"), feedRow("b", t(15, 0), t(15, 20), t(15, 40), method: "bottle")]
        // 2:30 is nearer 2:40 than 3:20: "a" is covered, "b" still shows
        XCTAssertEqual(predictions(napped() + [bottle("f", t(14, 30))], now: t(14, 31), plan: plan(feeds: rows)).map(\.id), ["b"])
        // a late 2:58 is still nearer 2:40 (18 min) than 3:20 (22 min): it does not take "b"
        XCTAssertEqual(predictions(napped() + [bottle("f", t(14, 58))], now: t(14, 59), plan: plan(feeds: rows)).map(\.id), ["b"])
        // a top-up 5 minutes later covers nothing more
        XCTAssertEqual(predictions(napped() + [bottle("f", t(14, 30)), bottle("g", t(14, 35))], now: t(14, 36), plan: plan(feeds: rows)).map(\.id), ["b"])
    }

    func testLogItIsRememberedForThatFeedOnlyNotARowWithTheSameIDLater() {
        let ev = napped() + [bottle("logged", t(12, 50))]   // Log it pressed early, at 12:50 (more than an hour before the window)
        let p = plan(), first = p.rows.first { $0.id == "feed-1" }!
        let logged = [FeedPrediction.loggedKey(first): "logged"]
        let h = HomeModel.make(events: ev, plan: p, now: t(13), calendar: cal)
        XCTAssertFalse(FeedPrediction.list(plan: p, events: ev, home: h, now: t(13), logged: logged).contains { $0.id == "feed-1" })
        // the next plan reuses "feed-1" for a later feed: it shows
        let later = plan(feeds: [feedRow("feed-1", t(17, 25), t(17, 40), t(17, 55), method: "bottle")])
        XCTAssertTrue(FeedPrediction.list(plan: later, events: ev, home: h, now: t(13), logged: logged).contains { $0.id == "feed-1" })
    }

    func testTheLoggedPredictionsAreClearedOnWipeAndOnABabySwitch() throws {
        let mock = MockAPIClient(clock: { self.t(14, 50) }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t(14, 50) }, calendar: cal)
        s.loggedPredictions = ["feed-1@1": "e1"]
        s.noteWrite(rev: 5, eventID: "e1")
        s.switchBaby(to: "another-baby")
        XCTAssertEqual(s.loggedPredictions, [:], "another baby's feeds")
        XCTAssertEqual(s.feedKnowledge.writeRevs, [:], "and its writes' revisions")
        s.loggedPredictions = ["feed-1@1": "e1"]
        s.wipeLocal()
        XCTAssertEqual(s.loggedPredictions, [:])
    }

    // MARK: Due now

    func testAnOverdueFeedIsDueNowEvenWithoutTheServersFlag() {
        let p = predictions(napped(), now: t(14, 50))
        XCTAssertTrue(p[0].isDueNow, "2:40 has passed with nothing logged since 2:25")
        XCTAssertEqual(p[0].at, t(14, 50), "shown at now")
        let flagged = predictions(napped(), now: t(14, 30), plan: plan(feeds: [feedRow("feed-1", t(14, 25), t(14, 30), t(14, 55), method: "bottle", dueNow: true)]))
        XCTAssertTrue(flagged[0].isDueNow, "the server's dueNow")
    }

    func testAsleepOrStirringAnOverdueFeedIsDueNowToo() {
        // night feeds: a feed that is due while the baby sleeps is still "Feed now"
        let ev = napped() + [sleep("s3", t(14, 20), nil)]
        let p = predictions(ev, now: t(14, 50))
        XCTAssertEqual(p.map(\.id), ["feed-1", "feed-2"])
        XCTAssertTrue(p[0].isDueNow); XCTAssertEqual(p[0].at, t(14, 50))
        XCTAssertTrue(predictions(ev + [stir(t(14, 45))], now: t(14, 50))[0].isDueNow, "stirring too")
    }

    // MARK: The card

    func testABottlesCardSaysWhenAndHowMuchAndWhyWithOneAction() {
        let p = predictions(napped(), now: t(14, 15))[0]
        let c = PredictedFeedCard(prediction: p, now: t(14, 15), suggestedSide: nil, calendar: cal)
        XCTAssertEqual(c.kicker, "Predicted feed")
        XCTAssertEqual(c.title, "Bottle, in about 25 min")
        XCTAssertEqual(c.summary, "~2:40 PM for ~120 ml", "the time and the amount: no window")
        XCTAssertEqual(c.why, "About 3 h since the last bottle.")
        XCTAssertEqual(c.actions, ["Log it"], "no Not now")
        XCTAssertEqual(c.logLabel, "Log this bottle", "it opens the Feeding card")
        XCTAssertEqual(c.voiceOver, "Predicted bottle, about 120 millilitres, most likely 2:40 PM")
    }

    func testABreastFeedsCardNamesTheSideToStartOnAndAnOverdueOneSaysNow() {
        let p = predictions(napped(), now: t(15, 0))[1]
        let c = PredictedFeedCard(prediction: p, now: t(15, 0), suggestedSide: "right", calendar: cal)
        XCTAssertEqual(c.title, "Breast feed, in about 1 h 15 min")
        XCTAssertEqual(c.summary, "~4:15 PM, start on the right side")
        XCTAssertEqual(PredictedFeedCard(prediction: p, now: t(15, 0), suggestedSide: nil, calendar: cal).summary, "~4:15 PM", "no side known: the time")
        let due = PredictedFeedCard(prediction: predictions(napped(), now: t(14, 50))[0], now: t(14, 50), suggestedSide: nil, calendar: cal)
        XCTAssertEqual(due.title, "Bottle, now")
        XCTAssertEqual(due.kicker, "Feed now")
        XCTAssertEqual(due.summary, "Now for ~120 ml · was due 2:40 PM")
        XCTAssertEqual(due.voiceOver, "Feed now: bottle, about 120 millilitres, predicted for 2:40 PM")
    }

    // MARK: Log it

    func testLogItUsesThePredictedTimeOrNowWhenThatIsStillAhead() {
        let p = predictions(napped(), now: t(14, 50))[0]
        XCTAssertEqual(p.logTime(now: t(14, 50)), t(14, 40), "the predicted time has passed: logged then")
        let early = predictions(napped(), now: t(14, 30))[0]
        XCTAssertEqual(early.logTime(now: t(14, 30)), t(14, 30), "still ahead: now")
        XCTAssertEqual(early.amountMl, 120, "the middle of 110–130, to 5 ml")
    }

    // MARK: Log it opens the Feeding card, prefilled

    func testLogItsPrefillForABottleIsTheAmountTheMilkAndTheTime() {
        let p = predictions(napped(), now: t(14, 30))[0]   // bottle at 2:40, 110–130 ml: ahead
        let f = FeedPrefill(prediction: p, now: t(14, 30), lastMilk: "breast milk", suggestedSide: "left")
        XCTAssertEqual(f.kind, .bottle)
        XCTAssertEqual(f.ml, 120, "offered and taken: the amount to offer")
        XCTAssertEqual(f.milk, "breast milk", "the milk used last")
        XCTAssertEqual(f.start, t(14, 30), "the predicted time is still ahead: now")
        XCTAssertNil(f.side)
        XCTAssertEqual(f.predictionKey, FeedPrediction.loggedKey(p))
        let late = predictions(napped(), now: t(14, 50))[0]
        XCTAssertEqual(FeedPrefill(prediction: late, now: t(14, 50), lastMilk: "formula", suggestedSide: nil).start, t(14, 40), "passed: logged at it")
    }

    func testLogItsPrefillForABreastFeedIsTheSideToStartOn() {
        let p = predictions(napped(), now: t(15, 0))[1]   // breast at 4:15
        let f = FeedPrefill(prediction: p, now: t(15, 0), lastMilk: "formula", suggestedSide: "right")
        XCTAssertEqual(f.kind, .breast)
        XCTAssertEqual(f.side, "right")
        XCTAssertNil(f.ml); XCTAssertNil(f.milk)
        XCTAssertEqual(f.start, t(15, 0), "a breast feed starts now")
    }

    func testLogItsPrefillForAnUnknownMethodKeepsTheCardsDefaultWithTheAmount() {
        let rows = [feedRow("feed-u", t(14, 25), t(14, 40), t(14, 55), method: nil, ml: VolumeRange(min: 90, max: 110)),
                    feedRow("feed-v", t(16), t(16, 15), t(16, 30), method: nil)]
        let ps = predictions(napped(), now: t(14, 30), plan: plan(feeds: rows))
        let withAmount = FeedPrefill(prediction: ps[0], now: t(14, 30), lastMilk: "formula", suggestedSide: nil)
        XCTAssertNil(withAmount.kind, "the card's default tab"); XCTAssertEqual(withAmount.ml, 100)
        let without = FeedPrefill(prediction: ps[1], now: t(14, 30), lastMilk: "formula", suggestedSide: nil)
        XCTAssertNil(without.kind); XCTAssertNil(without.ml)
        let overdue = predictions(napped(), now: t(14, 50), plan: plan(feeds: rows))[0]
        XCTAssertEqual(FeedPrefill(prediction: overdue, now: t(14, 50), lastMilk: "formula", suggestedSide: nil).start, t(14, 50),
                       "the default tab may be Breast, whose timer must not start in the past: now")
    }

    func testThePredictionIsLoggedOnlyWhenTheCardSaves() throws {
        let mock = MockAPIClient(clock: { self.t(14, 30) }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t(14, 30) }, calendar: cal)
        s.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.prefill.\(UUID().uuidString)")!)
        let p = predictions(napped(), now: t(14, 30))[0]
        let f = FeedPrefill(prediction: p, now: t(14, 30), lastMilk: s.prefs.lastMilk, suggestedSide: nil)
        // opening the card (making the prefill) logs nothing
        XCTAssertEqual(s.loggedPredictions, [:]); XCTAssertTrue(s.events.isEmpty)
        // Log feed: the bottle, and the prediction it was
        let e = s.logBottle(ml: f.ml ?? 0, milk: f.milk ?? "formula", offered: f.ml, at: f.start)
        s.notePredictionLogged(f, event: e)
        XCTAssertEqual(s.loggedPredictions[f.predictionKey], e.id)
        XCTAssertNil(s.notePredictionLogged(nil, event: e), "a card opened without a prediction records nothing")
    }

    func testLogItLogsTheBottleWithOfferedAndTakenAndTheLastMilk() throws {
        let mock = MockAPIClient(clock: { self.t(14, 50) }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t(14, 50) }, calendar: cal)
        let milkBefore = s.prefs.lastMilk, mlBefore = s.prefs.lastMl, kindBefore = s.prefs.feedKind
        defer { s.prefs.lastMilk = milkBefore; s.prefs.lastMl = mlBefore; s.prefs.feedKind = kindBefore }   // shared defaults: leave them as found
        s.prefs.lastMilk = "breast milk"
        let p = predictions(napped(), now: t(14, 50))[0]
        let e = try XCTUnwrap(s.logPredicted(p))
        XCTAssertEqual(e.type, EventKind.bottle)
        XCTAssertEqual(e.start, t(14, 40))
        XCTAssertEqual(e.payload["takenMl"]?.doubleValue, 120); XCTAssertEqual(e.payload["offeredMl"]?.doubleValue, 120)
        XCTAssertEqual(e.payload["milk"]?.stringValue, "breast_milk", "the milk used last")
        XCTAssertNotNil(s.visibleSaved(now: t(14, 50)), "Undo is there")
        let h = HomeModel.make(events: s.events, plan: plan(), now: t(14, 50), calendar: cal)
        XCTAssertFalse(FeedPrediction.list(plan: plan(), events: s.events, home: h, now: t(14, 50), logged: s.loggedPredictions).contains { $0.id == "feed-1" },
                       "its ghost is covered")
        // Undo (the bottle deleted): the ghost is back
        let without = s.events.filter { $0.id != e.id }
        XCTAssertTrue(FeedPrediction.list(plan: plan(), events: without, home: h, now: t(14, 50), logged: s.loggedPredictions).contains { $0.id == "feed-1" })
        XCTAssertNil(s.logPredicted(predictions(napped(), now: t(15, 0))[1]), "a breast feed is not logged blind: the feed sheet opens instead")
    }

    // MARK: The centre

    func testTheCentreSaysFeedInWhenNoNapIsCloseAndFeedNowWhenOverdue() {
        func centre(_ now: Date) -> RingCentre {
            let ev = napped(), p = plan()
            let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
            return RingCentre(home: h, plan: p, now: now, feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: now))
        }
        XCTAssertEqual(centre(t(14, 15)), RingCentre(label: "Feed in", seconds: 25 * 60, isCountdown: true))
        XCTAssertEqual(centre(t(14, 15)).spoken, "Feed in 25 minutes")
        XCTAssertEqual(centre(t(13, 30)).label, "Awake for", "more than an hour away")
        let due = centre(t(14, 50))
        XCTAssertEqual(due.label, "Feed now"); XCTAssertTrue(due.isDue); XCTAssertFalse(due.isCountdown)
        // LUL-70 #8: the number is the time since the last feed began (the 11:40 bottle), named; the pill is the awake time
        XCTAssertEqual(due.seconds, (3 * 60 + 10) * 60, "since the 11:40 bottle")
        XCTAssertEqual(due.elapsedLabel, "Since last feed"); XCTAssertTrue(due.showsElapsedWord)
        XCTAssertEqual(due.chip, "☀ Awake 2h 12m")
        XCTAssertEqual(due.spoken, "Feed now. 3 hours 10 minutes since last feed. Awake 2 hours 12 minutes.")
        // a feed due now is sooner than a nap 35 min away: nap 3 at 4:55, the breast feed at 4:15 (due at 4:20)
        XCTAssertEqual(centre(t(16, 20)).label, "Feed now")
    }

    // MARK: The centre: the soonest of the feed and the sleep

    /// Nap 3 at 4:55 (cue 4:35, down by 5:10), one feed at `feedAt`: the centre, the headline and the chip at `now`.
    func scene(feedAt: Date, now: Date, events: [EventDTO]? = nil, night: Bool = false) -> (centre: RingCentre, headline: String?, chip: String?) {
        let ev = events ?? napped()
        let p = plan(feeds: [feedRow("f", feedAt.addingTimeInterval(-15 * 60), feedAt, feedAt.addingTimeInterval(15 * 60), method: "bottle", ml: VolumeRange(min: 110, max: 130))])
        var h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        if night { h.isNight = true }
        let feeds = FeedPrediction.list(plan: p, events: ev, home: h, now: now)
        let c = RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: feeds)
        return (c, h.headline(now: now, calendar: cal, plan: p, feeds: feeds), c.chip ?? h.chip(now: now, calendar: cal, feeds: feeds))
    }

    func testAFeedSoonerThanTheNapIsTheCountdownAndTheHeadline() {
        let s = scene(feedAt: t(16, 25), now: t(16, 10))   // feed in 15, nap in 45
        XCTAssertEqual(s.centre.label, "Feed in"); XCTAssertEqual(s.centre.seconds, 15 * 60); XCTAssertTrue(s.centre.isCountdown)
        XCTAssertEqual(s.headline, "Bottle ~4:25\u{00A0}PM · ~120 ml", "the headline agrees with the centre")
        XCTAssertEqual(s.chip, "next nap about 4:55", "the chip under it keeps the nap in view")
    }

    func testANapSoonerThanTheFeedIsTheCountdown() {
        let s = scene(feedAt: t(17, 25), now: t(16, 40))   // nap in 15, feed in 45
        XCTAssertEqual(s.centre.label, "Nap in"); XCTAssertEqual(s.centre.seconds, 15 * 60)
        XCTAssertFalse(s.headline?.hasPrefix("Feed") ?? true, "the headline is about the nap (its window is open): \(s.headline ?? "nil")")
    }

    func testATieGoesToTheSleep() {
        let s = scene(feedAt: t(16, 55), now: t(16, 10))
        XCTAssertEqual(s.centre.label, "Nap in"); XCTAssertEqual(s.centre.seconds, 45 * 60)
    }

    func testAFeedDueNowBeatsANapCountdown() {
        let s = scene(feedAt: t(16, 15), now: t(16, 20))   // the feed was due at 4:15, the nap is 35 min away
        XCTAssertEqual(s.centre.label, "Feed now"); XCTAssertTrue(s.centre.isDue)
        XCTAssertEqual(s.headline, "Feed now · was due 4:15\u{00A0}PM · ~120 ml")
    }

    func testAnOverdueNapStillWins() {
        let due = scene(feedAt: t(16, 15), now: t(17, 0))   // the nap was due at 4:55; the feed too
        XCTAssertEqual(due.centre.label, "Nap now")
        XCTAssertTrue(due.headline?.hasPrefix("Nap now") ?? false, "the headline is the nap's too: \(due.headline ?? "nil")")
        XCTAssertEqual(scene(feedAt: t(17, 15), now: t(17, 0)).centre.label, "Nap now", "a feed in 15 min does not hide it")
    }

    func testBeyondTheHourTheChipNamesTheSoonerOfTheFeedAndTheNap() {
        XCTAssertEqual(scene(feedAt: t(15, 15), now: t(14, 0)).chip, "next feed about 3:15", "feed at 3:15, nap at 4:55")
        XCTAssertEqual(scene(feedAt: t(15, 15), now: t(14, 0)).centre.label, "Awake for")
        XCTAssertEqual(scene(feedAt: t(17, 30), now: t(14, 0)).chip, "next nap about 4:55", "nap at 4:55, feed at 5:30")
        // the nap's window is open (from the cue, 4:35): the chip is the window's, whatever the feed
        XCTAssertEqual(scene(feedAt: t(16, 50), now: t(16, 40)).chip, "down by 5:10")
        XCTAssertEqual(scene(feedAt: t(16, 50), now: t(16, 40)).centre.label, "Feed in", "the feed at 4:50 is sooner than the nap at 4:55")
    }

    /// A daytime nap with its wake within the hour: the wake comes first, even before a feed that is due or sooner (the parent is not asked
    /// to feed a napping baby). Nap 3 from 4:50, should wake by 5:40.
    func testDuringADaytimeNapTheWakeCountdownComesBeforeAFeed() {
        let asleep = napped() + [sleep("s3", t(16, 50), nil)]
        let due = scene(feedAt: t(17, 25), now: t(17, 30), events: asleep)   // the bottle was due at 5:25; the wake in 10
        XCTAssertEqual(due.centre.label, "Wake in"); XCTAssertEqual(due.centre.seconds, 10 * 60); XCTAssertFalse(due.centre.isDue)
        XCTAssertTrue(due.headline?.hasPrefix("Wake in 10 min") ?? false, "the headline too: \(due.headline ?? "nil")")
        let soon = scene(feedAt: t(17, 30), now: t(17, 15), events: asleep)   // the bottle in 15, the wake in 25
        XCTAssertEqual(soon.centre.label, "Wake in"); XCTAssertEqual(soon.centre.seconds, 25 * 60)
        XCTAssertTrue(soon.headline?.hasPrefix("Wake in 25 min") ?? false, soon.headline ?? "nil")
        // with no wake countdown yet (the wake more than an hour away) the feed counts down as before:
        // testAsleepOrStirringTheCentreCountsDownToTheFeedOrSaysFeedNow
    }

    /// At night a feed while asleep (a night feed) still comes before a later wake.
    func testAtNightAFeedStillComesBeforeTheWake() {
        let asleep = napped() + [sleep("s3", t(16, 50), nil)]
        let due = scene(feedAt: t(16, 55), now: t(17, 0), events: asleep, night: true)   // due at 4:55, the wake in 40
        XCTAssertEqual(due.centre.label, "Feed now"); XCTAssertTrue(due.centre.isDue)
        let soon = scene(feedAt: t(17, 20), now: t(17, 0), events: asleep, night: true)   // in 20, the wake in 40
        XCTAssertEqual(soon.centre.label, "Feed in"); XCTAssertEqual(soon.centre.seconds, 20 * 60)
    }

    func testAsleepOrStirringTheCentreCountsDownToTheFeedOrSaysFeedNow() {
        func centre(_ ev: [EventDTO], _ now: Date) -> RingCentre {
            let p = plan(), h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
            return RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: now))
        }
        let asleep = napped() + [sleep("s3", t(14, 0), nil)]
        XCTAssertEqual(centre(asleep, t(14, 15)), RingCentre(label: "Feed in", seconds: 25 * 60, isCountdown: true), "the bottle at 2:40")
        XCTAssertEqual(centre(asleep + [stir(t(14, 10))], t(14, 15)).label, "Feed in", "stirring is asleep")
        let due = centre(asleep, t(14, 50))
        XCTAssertEqual(due.label, "Feed now"); XCTAssertTrue(due.isDue)
        XCTAssertEqual(due.chip, "☾ Asleep 50m", "LUL-70 #8: the pill is the asleep time")
        XCTAssertEqual(due.spoken, "Feed now. 3 hours 10 minutes since last feed. Asleep 50 minutes.")
    }

    // MARK: Where the due ghost goes

    func testADueGhostSitsJustAfterTheShadingsEdge() throws {
        let ev = napped(), p = plan(), now = t(14, 50)
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        let l = DayRingLayout(boxWidth: 360)
        let due = try XCTUnwrap(m.predictedTargets(layout: l, calendar: cal).first { $0.action == .predicted(rowID: "feed-1") })
        XCTAssertEqual(due.degrees, m.degrees(at: now) + l.dueGhostOffsetDegrees, accuracy: 1e-9)
        XCTAssertGreaterThan(hypot(due.center.x - l.point(.degrees(m.degrees(at: now)), radius: l.radius).x,
                                   due.center.y - l.point(.degrees(m.degrees(at: now)), radius: l.radius).y), l.badgeRadius, "just after the shading's edge, not on it")
        let next = try XCTUnwrap(m.predictedTargets(layout: l, calendar: cal).first { $0.action == .predicted(rowID: "feed-2") })
        XCTAssertEqual(next.degrees, m.degrees(at: t(16, 15)), accuracy: 1e-9, "a coming one at its likely time")
    }

    // MARK: VoiceOver in the centre

    func testTheCentresTitleReadsWhatItShowsAndTheWindowIsReadOnce() {
        let s = sleep("s3", t(14, 0), nil)
        let stirring = HomeModel.make(events: napped() + [s, stir(t(14, 20))], plan: plan(), now: t(14, 30), calendar: cal)
        XCTAssertEqual(stirring.phase, .asleep, "a stir is a moment")
        let c = RingCentre(home: stirring, plan: plan(), now: t(14, 30), calendar: cal)
        XCTAssertEqual(DayRingCenter.titleLabel(c, home: stirring), "Asleep", "the screen says Asleep for: never Stirring")
        let counting = RingCentre(label: "Nap in", seconds: 300, isCountdown: true, chip: "ideal 2:55 · down by 3:10", chipSpoken: "ideal time 2:55, down by 3:10")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(counting), "the countdown already reads the window")
        XCTAssertFalse(DayRingCenter.chipHiddenFromVoiceOver(RingCentre(label: "Awake for", seconds: 300, isCountdown: false)))
        XCTAssertEqual(DayRingCenter.titleLabel(counting, home: stirring), "Nap in")
    }

    // MARK: The headline

    func testTheHeadlineFollowsTheCentresFeed() {
        func headline(_ ev: [EventDTO], _ now: Date) -> String? {
            let p = plan(), h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
            return h.headline(now: now, calendar: cal, plan: p, feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: now))
        }
        XCTAssertEqual(headline(napped(), t(14, 15)), "Bottle ~2:40\u{00A0}PM · ~120 ml")
        XCTAssertEqual(headline(napped(), t(14, 16)), "Bottle ~2:40\u{00A0}PM · ~120 ml")
        XCTAssertEqual(headline(napped(), t(14, 50)), "Feed now · was due 2:40\u{00A0}PM · ~120 ml")
        XCTAssertEqual(headline(napped(), t(13, 30)), "Next nap around 4:55\u{00A0}PM for ~45 minutes.", "more than an hour from anything: as before")
        XCTAssertEqual(headline(napped() + [bottle("b1", t(14, 45))], t(16, 0)), "Feed ~4:15\u{00A0}PM", "the feed at 4:15 is sooner than the nap at 4:55")
        XCTAssertEqual(headline(napped() + [bottle("b1", t(14, 45)), bottle("b2", t(16, 5))], t(16, 6)), "Nap in 49 min · 4:55\u{00A0}PM · ~45 min",
                       "no feed ahead: the nap within the hour")
        XCTAssertEqual(headline(napped() + [sleep("s3", t(14, 0), nil)], t(14, 50)), "Feed now · was due 2:40\u{00A0}PM · ~120 ml", "a night feed while asleep")
    }

    func testTheFeedHeadlinesAreShortAndVoiceOverReadsTheSentence() throws {
        func line(_ now: Date) throws -> HomeModel.HeadlineLine {
            let ev = napped(), p = plan(), h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
            return try XCTUnwrap(h.headlineLine(now: now, calendar: cal, plan: p, feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: now)))
        }
        XCTAssertEqual(try line(t(14, 15)).text, "Bottle ~2:40\u{00A0}PM · ~120 ml")
        XCTAssertEqual(try line(t(14, 15)).spoken, "Bottle, around 2:40 PM, about 120 millilitres.")
        XCTAssertEqual(try line(t(14, 50)).text, "Feed now · was due 2:40\u{00A0}PM · ~120 ml")
        XCTAssertEqual(try line(t(14, 50)).spoken, "Feed now. It was due at 2:40 PM, about 120 millilitres.")
    }

    // MARK: The day feed

    func testTheDayFeedIsComingUpThenEarlierTodayNewestFirst() {
        let ev = napped()
        let p = plan()
        let h = HomeModel.make(events: ev, plan: p, now: t(14, 15), calendar: cal)
        let s = TodayTimeline.sections(events: ev, plan: p, now: t(14, 15), calendar: cal, baby: .they,
                                       feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: t(14, 15)))
        XCTAssertEqual(s.map(\.title), ["Coming up", "Earlier today"])
        let up = s[0].entries, earlier = s[1].entries
        XCTAssertEqual(up.map(\.kind), [.predicted, .predicted, .planned, .planned])
        XCTAssertEqual(earlier.map(\.kind), [.sleep, .feed, .sleep, .wake], "the 11:04 nap ended after the 11:40 feed: it sits where it ended")
        XCTAssertEqual(up[0].title, "Bottle"); XCTAssertEqual(up[0].detail, "~2:40 PM · ~120 ml")
        XCTAssertEqual(up[0].spoken, "Bottle, around 2:40 PM, about 120 ml")
        XCTAssertEqual(up[1].title, "Feed"); XCTAssertEqual(up[1].detail, "~" + Fmt.clockAmPm(up[1].time, calendar: cal))
        XCTAssertEqual(up.map(\.time), [t(14, 40), t(16, 15), t(16, 55), t(19)], "coming up: soonest first")
        XCTAssertEqual(earlier.map(\.time), [t(11, 4), t(11, 40), t(8, 56), t(7, 5)], "then the day, newest first")
        XCTAssertTrue(up[0].isFuture)
    }

    // MARK: Overdue: 15 minutes past its time (as the Live Activity's feed_overdue)

    func testFifteenMinutesPastItsTimeAFeedIsOverdue() throws {
        let due = try XCTUnwrap(predictions(napped(), now: t(14, 54)).first)
        XCTAssertTrue(due.isDueNow); XCTAssertFalse(due.isOverdue, "14 minutes late: due")
        XCTAssertEqual(due.dueLabel, "Feed now")
        let over = try XCTUnwrap(predictions(napped(), now: t(14, 55)).first)
        XCTAssertTrue(over.isOverdue, "15 minutes past 2:40")
        XCTAssertEqual(over.dueLabel, "Feed overdue")
        XCTAssertFalse(try XCTUnwrap(predictions(napped(), now: t(14, 15)).first).isOverdue, "not due: never overdue")
    }

    /// LUL-64: the ring, the centre and the headline let go of it an hour after it was due (`LiveActivityProjection.feedEnd`, at `dueAt ??
    /// likely`); Coming up keeps it.
    func testADueFeedIsPastWindowAnHourAfterItWasDue() throws {
        let p = plan(feeds: [feedRow("feed-1", t(14, 25), t(14, 40), t(14, 55), method: "bottle")])
        let before = try XCTUnwrap(predictions([], now: t(15, 39), plan: p).first)
        XCTAssertFalse(before.isPastWindow, "likely + 59 min")
        let after = try XCTUnwrap(predictions([], now: t(15, 40), plan: p).first, "still listed")
        XCTAssertTrue(after.isPastWindow, "2:40 + 1 h (it was 2:55 + 2 h)")
        let h = HomeModel.make(events: napped(), plan: p, now: t(15, 41), calendar: cal)
        let ring = DayRingModel.make(events: napped(), plan: p, now: t(15, 41), calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertTrue(ring.predictedFeeds.isEmpty)
        let c = RingCentre(home: h, plan: p, now: t(15, 41), calendar: cal, feeds: FeedPrediction.list(plan: p, events: napped(), home: h, now: t(15, 41)))
        XCTAssertNotEqual(c.label, "Feed overdue")
        // a feed the server promoted to "Feed now" keeps its first due time: an hour after that, not after its new likely time
        let promoted = plan(feeds: [feedRow("feed-1", t(14, 25), t(14, 40), t(14, 55), method: "bottle", dueNow: true, dueAt: t(14, 30))])
        XCTAssertFalse(try XCTUnwrap(predictions([], now: t(15, 29), plan: promoted).first).isPastWindow)
        XCTAssertTrue(try XCTUnwrap(predictions([], now: t(15, 30), plan: promoted).first).isPastWindow, "dueAt 2:30 + 1 h")
    }

    /// The server's `dueNow` alone never keeps "Feed now" up past the hour: Home's ring, centre and headline let go.
    func testDueNowAloneNeverKeepsFeedNowPastTheHour() throws {
        let ev = [sleep("s1", t(8, 56), t(9, 50))]
        let p = plan(feeds: [feedRow("feed-1", t(9, 45), t(10, 0), t(10, 15), method: "bottle", dueNow: true)])
        XCTAssertFalse(try XCTUnwrap(predictions(ev, now: t(10, 59), plan: p).first).isPastWindow)
        let now = t(11, 5)
        let f = try XCTUnwrap(predictions(ev, now: now, plan: p).first, "still listed in Coming up")
        XCTAssertTrue(f.isDueNow); XCTAssertTrue(f.isPastWindow, "10:00 + 1 h has passed")
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let feeds = FeedPrediction.list(plan: p, events: ev, home: h, now: now)
        let ring = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertTrue(ring.predictedFeeds.isEmpty, "no ghost on the ring")
        let c = RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: feeds)
        XCTAssertFalse(c.label.hasPrefix("Feed"), c.label); XCTAssertFalse(c.isDue)
        let line = h.headline(now: now, calendar: cal, plan: p, feeds: feeds) ?? ""
        XCTAssertFalse(line.hasPrefix("Feed"), line)
    }

    func testTheCentreCountsUpAnOverdueFeedInCoral() {
        let ev = napped(), p = plan(), now = t(15, 0)
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let c = RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: now))
        XCTAssertEqual(c.label, "Feed overdue"); XCTAssertEqual(c.tone, .overdue); XCTAssertTrue(c.isDue)
        XCTAssertEqual(c.seconds, 20 * 60, "since 2:40")
        // LUL-194: napped() logged bottle b0 at 11:40 (3h 20m ago)
        XCTAssertEqual(c.chip, "fed 3h 20m ago · awake 2h 22m")
        XCTAssertEqual(c.chipShort, "fed 3h 20m ago")
        XCTAssertTrue(c.chipShowsLastFeed)
        XCTAssertFalse(c.showsElapsedWord)
        XCTAssertEqual(c.spoken, "Feed, 20 minutes late. Last feed 3 hours 20 minutes ago. Awake for 2 hours 22 minutes.")
        // Without a feed logged today, the pill keeps today's "was due …" fallback
        let noFeedToday = ev.filter { $0.id != "b0" }
        let hNoFeed = HomeModel.make(events: noFeedToday, plan: p, now: now, calendar: cal)
        let cNoFeed = RingCentre(home: hNoFeed, plan: p, now: now, calendar: cal, feeds: FeedPrediction.list(plan: p, events: noFeedToday, home: hNoFeed, now: now))
        XCTAssertEqual(cNoFeed.chip, "was due 2:40 · awake 2h 22m")
        XCTAssertFalse(cNoFeed.chipShowsLastFeed)
        XCTAssertEqual(cNoFeed.spoken, "Feed overdue, 20 minutes late, was due 2:40, awake for 2 hours 22 minutes")
        let due = RingCentre(home: h, plan: p, now: t(14, 50), calendar: cal, feeds: FeedPrediction.list(plan: p, events: ev, home: h, now: t(14, 50)))
        XCTAssertEqual(due.tone, .due)
    }

    func testAnOverdueFeedSaysFeedOverdueOnTheCardTheHeadlineAndComingUp() throws {
        let ev = napped(), p = plan(), now = t(15, 0)
        let f = try XCTUnwrap(predictions(ev, now: now).first)
        let card = PredictedFeedCard(prediction: f, now: now, suggestedSide: nil, calendar: cal)
        XCTAssertEqual(card.kicker, "Feed overdue")
        XCTAssertEqual(card.title, "Bottle, overdue")
        XCTAssertEqual(card.summary, "Was due 2:40 PM · ~120 ml")
        XCTAssertEqual(card.voiceOver, "Feed overdue: bottle, about 120 millilitres, was due 2:40 PM")
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        XCTAssertEqual(h.headline(now: now, calendar: cal, plan: p, feeds: predictions(ev, now: now)), "Feed overdue · was due 2:40\u{00A0}PM · ~120 ml")
        let up = try XCTUnwrap(TodayTimeline.sections(events: ev, plan: p, now: now, calendar: cal, baby: .they, feeds: predictions(ev, now: now))
            .first { $0.id == .comingUp }).entries
        let row = try XCTUnwrap(up.first { $0.id == "predicted-feed-1" })
        XCTAssertEqual(row.title, "Bottle · feed overdue")
        XCTAssertEqual(row.detail, "~120 ml · was due 2:40 PM")
    }

    /// The ghost: mint while coming, sand while due, warm amber once overdue (with a halo).
    func testTheGhostIsMintSandThenOverdueAmber() throws {
        let ev = napped()
        let coming = try XCTUnwrap(predictions(ev, now: t(14, 15)).first)
        XCTAssertEqual(GhostStyle(coming, now: t(14, 15)).tint, .mint); XCTAssertFalse(GhostStyle(coming, now: t(14, 15)).halo)
        let due = try XCTUnwrap(predictions(ev, now: t(14, 50)).first)
        XCTAssertEqual(GhostStyle(due, now: t(14, 50)).tint, .sand); XCTAssertTrue(GhostStyle(due, now: t(14, 50)).prominent)
        let over = try XCTUnwrap(predictions(ev, now: t(15, 0)).first)
        let s = GhostStyle(over, now: t(15, 0))
        XCTAssertEqual(s.tint, .overdue); XCTAssertTrue(s.prominent); XCTAssertTrue(s.halo)
        XCTAssertEqual(s.color(in: .day), RingPalette.day.overdue)
    }

    // MARK: An overdue feed stays until a feeding is logged

    /// Past its likely time with nothing logged, a predicted feed stays as "Feed now" until a bottle or a breast feed is logged.
    func testAnOverdueFeedStaysUntilAFeedIsLogged() throws {
        let p = plan()
        let due = try XCTUnwrap(list([], now: t(15, 30), plan: p).first { $0.id == "feed-1" })
        XCTAssertTrue(due.isDueNow)
        XCTAssertTrue(list([], now: t(15, 50), plan: p).contains { $0.id == "feed-1" && $0.isDueNow }, "long past its window: still there")
        XCTAssertFalse(list([bottle("b", t(15, 52))], now: t(15, 55), plan: p).contains { $0.id == "feed-1" }, "a bottle: gone")
        let breast = EventDTO(id: "br", type: EventKind.breast, start: t(15, 52), end: t(16, 5), payload: ["sides": ["left"]], updatedAt: t(16, 5))
        XCTAssertFalse(list([breast], now: t(16, 6), plan: p).contains { $0.id == "feed-1" }, "a breast feed: gone")
    }

    /// A re-plan that still has the feed (the server marks it dueNow) keeps it as "Feed now".
    func testItStaysAfterAReplanThatStillHasIt() throws {
        var again = plan(feeds: [feedRow("feed-1", t(14, 25), t(15, 40), t(15, 55), method: "bottle", ml: VolumeRange(min: 110, max: 130), dueNow: true),
                                 feedRow("feed-2", t(16, 30), t(16, 45), t(17, 0), method: "breast")])
        again.createdAt = t(15, 40)
        let f = try XCTUnwrap(list([], now: t(15, 40), plan: again).first { $0.id == "feed-1" })
        XCTAssertTrue(f.isDueNow); XCTAssertEqual(f.at, t(15, 40))
    }

    /// "Coming up", collapsed: the due feed is the next feed.
    func testTheCollapsedComingUpKeepsTheDueFeed() throws {
        let feeds = list([], now: t(15, 30), plan: plan())
        let up = try XCTUnwrap(TodayTimeline.sections(events: [], plan: plan(), now: t(15, 30), calendar: cal, baby: BabyRef(name: "Theo", pronoun: .he),
                                                      feeds: feeds).first { $0.id == .comingUp })
        let short = ComingUp.collapsed(up.entries)
        XCTAssertTrue(short.contains { $0.id == "predicted-feed-1" && $0.title.contains("feed overdue") }, short.map(\.title).description)
        XCTAssertFalse(short.contains { $0.id == "predicted-feed-2" }, "the later feed is behind Show all")
    }

    // MARK: LUL-130: paid plan with no regular feed row left never invents a feed time

    func testLul130PaidPlanWithNoRegularFeedRowShowsRemainingPlannedFeedOrNothing() {
        let now = t(17, 30)
        let ev = napped()

        // 1. Paid plan with no feed row at all (only sleep rows): Home shows nothing for feeds and never invents a time
        let noFeedsPlan = plan(feeds: [])
        let noFeedsHome = HomeModel.make(events: ev, plan: noFeedsPlan, now: now, calendar: cal)
        let noFeeds = FeedPrediction.list(plan: noFeedsPlan, events: ev, home: noFeedsHome, now: now, dreamFeedOn: true)
        XCTAssertTrue(noFeeds.isEmpty, "paid plan with no feed row must not invent a feed")
        let ring = DayRingModel.make(events: ev, plan: noFeedsPlan, now: now, calendar: cal, home: noFeedsHome, feedPaused: false, planIsStale: false)
        XCTAssertTrue(ring.predictedFeeds.isEmpty)
        let centre = RingCentre(home: noFeedsHome, plan: noFeedsPlan, now: now, calendar: cal, feeds: noFeeds)
        XCTAssertFalse(centre.label.hasPrefix("Feed"), centre.label)
        XCTAssertFalse(centre.label.hasPrefix("Dream feed"), centre.label)
        XCTAssertFalse((noFeedsHome.headline(now: now, calendar: cal, plan: noFeedsPlan, feeds: noFeeds) ?? "").localizedCaseInsensitiveContains("feed"))
        let comingUp = TodayTimeline.sections(events: ev, plan: noFeedsPlan, now: now, calendar: cal, baby: BabyRef(name: "Theo", pronoun: .he), feeds: noFeeds)
            .first { $0.id == .comingUp }?.entries ?? []
        XCTAssertTrue(comingUp.filter { $0.kind == .predicted }.isEmpty, "Coming up never invents a predicted feed")

        // 2. Paid plan where all regular feed rows are already covered by logged feeds -> empty (no invented feed)
        let coveredPlan = plan(feeds: [feedRow("feed-1", t(14, 25), t(14, 40), t(14, 55), method: "bottle")])
        let coveredEvents = ev + [bottle("b-cover", t(14, 35))]
        let coveredHome = HomeModel.make(events: coveredEvents, plan: coveredPlan, now: now, calendar: cal)
        XCTAssertTrue(FeedPrediction.list(plan: coveredPlan, events: coveredEvents, home: coveredHome, now: now, dreamFeedOn: true).isEmpty)

        // 3. Paid plan with no regular feed row left, only a remaining dream feed -> shows ONLY that dream feed (or nothing when off)
        let dreamRow = PlanRow(id: "dream-1", kind: PlanKind.dreamFeed, earliest: t(22, 15), likely: t(22, 30), latest: t(22, 45))
        var dreamPlan = plan(feeds: [dreamRow])
        dreamPlan.night = NightDTO(sleepEventId: "night-1", startedAt: t(19, 15))
        dreamPlan.nightKnown = true
        let nightEvents = ev + [sleep("night-1", t(19, 15), nil)]
        let nightNow = t(21, 30)
        let nightHome = HomeModel.make(events: nightEvents, plan: dreamPlan, now: nightNow, calendar: cal)
        let withDreamOn = FeedPrediction.list(plan: dreamPlan, events: nightEvents, home: nightHome, now: nightNow, dreamFeedOn: true)
        XCTAssertEqual(withDreamOn.map(\.id), ["dream-1"])
        XCTAssertTrue(withDreamOn[0].isDreamFeed)
        let withDreamOff = FeedPrediction.list(plan: dreamPlan, events: nightEvents, home: nightHome, now: nightNow, dreamFeedOn: false)
        XCTAssertTrue(withDreamOff.isEmpty)

        // 4. Paid plan with no regular daytime feed row left, only a remaining planned night feed -> shows ONLY that night feed
        let nextDay = cal.date(byAdding: .day, value: 1, to: t(0, 0))!
        let nightFeedAt = nextDay.addingTimeInterval(2 * 3600 + 30 * 60)
        let nightFeedRow = feedRow("night-feed-1", nightFeedAt.addingTimeInterval(-15 * 60), nightFeedAt, nightFeedAt.addingTimeInterval(15 * 60), method: "breast")
        let nightFeedPlan = plan(feeds: [nightFeedRow])
        let nightFeedList = FeedPrediction.list(plan: nightFeedPlan, events: nightEvents, home: nightHome, now: nightNow, dreamFeedOn: false)
        XCTAssertEqual(nightFeedList.map(\.id), ["night-feed-1"])
        XCTAssertFalse(nightFeedList[0].isDreamFeed)
    }
}
