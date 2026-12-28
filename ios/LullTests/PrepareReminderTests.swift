import XCTest
import SwiftData
@preconcurrency import UserNotifications
@testable import Lull

/// "Remind me to prepare bottles": a local alert "How early" before each predicted bottle, with Log it now, Remind me in 10 min and
/// Skip this feed.
@MainActor final class PrepareReminderTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    static var containers: [ModelContainer] = []
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    final class FakeCenter: NudgeCenter {
        var pending: [String: UNNotificationRequest] = [:]
        var removedIDs: [String] = []
        var addedAsyncIDs: [String] = []
        var delivered: [(id: String, babyId: String?, prediction: String?)] = []
        var removedDeliveredIDs: [String] = []
        func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void) {
            let ids = Array(pending.keys)
            Task { @MainActor in completion(ids) }
        }
        func remove(_ ids: [String]) {
            removedIDs.append(contentsOf: ids)
            for i in ids { pending.removeValue(forKey: i) }
        }
        func add(_ r: UNNotificationRequest) { pending[r.identifier] = r }
        func addAsync(_ r: UNNotificationRequest) async {
            addedAsyncIDs.append(r.identifier)
            pending[r.identifier] = r
        }
        func deliveredPrepareIDs() async -> [(id: String, babyId: String?, prediction: String?)] { delivered }
        func removeDelivered(_ ids: [String]) {
            removedDeliveredIDs.append(contentsOf: ids)
            let drop = Set(ids)
            delivered.removeAll { drop.contains($0.id) }
        }
    }

    func feedRow(_ id: String, _ e: Date, _ l: Date, _ la: Date, method: String?, ml: VolumeRange? = nil, dueNow: Bool? = nil) -> PlanRow {
        var r = PlanRow(id: id, kind: PlanKind.feed, earliest: e, likely: l, latest: la)
        r.method = method; r.volumeMl = ml; r.dueNow = dueNow
        return r
    }
    /// A bottle around 2:40 (2:25 – 2:55, 110–130 ml) and a breast feed around 4:15.
    func plan() -> PlanDTO {
        PlanDTO(rows: [feedRow("feed-1", t(14, 25), t(14, 40), t(14, 55), method: "bottle", ml: VolumeRange(min: 110, max: 130)),
                       feedRow("feed-2", t(16, 0), t(16, 15), t(16, 30), method: "breast")],
                dayStart: t(7, 5), createdAt: t(7))
    }
    func feeds(now: Date, plan p: PlanDTO? = nil) -> [FeedPrediction] {
        let p = p ?? plan()
        let hist = (1...3).map { d in
            let at = now.addingTimeInterval(-Double(d) * 86_400)
            return EventDTO(id: "hb-\(d)", type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at)
        }
        return FeedPrediction.list(plan: p, events: hist, home: HomeModel.make(events: hist, plan: p, now: now, calendar: cal), now: now)
    }
    func reminders(_ center: NudgeCenter = FakeCenter(), name: String? = "Theo", several: Bool = false) -> PrepareReminders {
        let r = PrepareReminders(center: center)
        r.calendar = cal
        r.baby = { BabyRef(name: name, pronoun: .he) }
        r.babyID = { "baby-1" }
        r.severalBabies = { several }
        return r
    }
    func settle() async { for _ in 0..<5 { await Task.yield() } }

    // MARK: Settings

    func testItIsOffUntilTurnedOnAnd15MinutesEarlyByDefault() {
        let prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.prep.\(UUID().uuidString)")!)
        XCTAssertFalse(prefs.prepareReminders)
        XCTAssertEqual(prefs.prepareLead, 15)
        XCTAssertEqual(PrepareReminders.leadOptions, [5, 10, 15, 20, 30, 45])
        prefs.prepareReminders = true; prefs.prepareLead = 30
        XCTAssertTrue(prefs.prepareReminders); XCTAssertEqual(prefs.prepareLead, 30)
        prefs.prepareLead = 7
        XCTAssertEqual(prefs.prepareLead, 15, "not one of the choices: the default")
    }

    // MARK: The alerts

    func testOneAlertPerPredictedBottleHowEarlyBeforeIt() throws {
        let ps = reminders().points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [])
        XCTAssertEqual(ps.count, 1, "the bottle only: a breast feed needs no bottle")
        let p = try XCTUnwrap(ps.first)
        XCTAssertEqual(p.date, t(14, 25))
        XCTAssertEqual(p.title, "Prepare about 120 ml")
        XCTAssertEqual(p.body, "Theo's feed at 2:40 PM")
        XCTAssertEqual(p.subtitle, "Lull · window 2:25 – 2:55 PM")
        XCTAssertEqual(p.key, FeedPrediction.loggedKey(feeds(now: t(14))[0]))
        XCTAssertEqual(reminders(name: nil).points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [])[0].body, "His feed at 2:40 PM")
        XCTAssertEqual(reminders(several: true).points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [])[0].title, "Theo: Prepare about 120 ml",
                       "with two babies the name leads, as the other alerts do")
    }

    func testNoPrepareAlertForADreamFeedItHasItsOwnAlert() throws {
        var df = PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: t(22), likely: t(22, 30), latest: t(23))
        df.method = "bottle"; df.volumeMl = VolumeRange(min: 110, max: 130)
        let p = PlanDTO(rows: plan().rows + [df], dayStart: t(7, 5), createdAt: t(7))
        let fs = feeds(now: t(14), plan: p)
        XCTAssertTrue(fs.contains { $0.id == "df" }, "a predicted feed on the ring")
        XCTAssertEqual(reminders().points(feeds: fs, now: t(14), lead: 15, skipped: []).map(\.key), [FeedPrediction.loggedKey(fs[0])],
                       "the bottle's alert only: the dream feed has its own Dream feed window alert")
        // that alert is the plan's, scheduled from the same row
        let n = LocalNudges(); n.calendar = cal
        XCTAssertTrue(n.points(plan: p, now: t(14)).contains { $0.id == "df.dream" && $0.category == NudgeCategory.dreamFeed })
    }

    func testNoAlertOnceItsTimeHasPassedForADueFeedOrASkippedOne() {
        let r = reminders()
        XCTAssertEqual(r.points(feeds: feeds(now: t(14, 30)), now: t(14, 30), lead: 15, skipped: []).count, 0, "2:25 has passed")
        XCTAssertEqual(r.points(feeds: feeds(now: t(14, 30)), now: t(14, 30), lead: 5, skipped: []).map(\.date), [t(14, 35)], "5 minutes early: still ahead")
        let key = FeedPrediction.loggedKey(feeds(now: t(14))[0])
        XCTAssertEqual(r.points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [key]).count, 0, "Skip this feed")
        XCTAssertEqual(r.points(feeds: feeds(now: t(14, 50)), now: t(14, 50), lead: 15, skipped: []).count, 0, "due now: Feed now says it")
    }

    func testTheAlertCarriesItsButtonsTheFeedAndTheBaby() throws {
        let r = reminders()
        let req = try XCTUnwrap(r.requests(r.points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [])).first)
        XCTAssertTrue(req.identifier.hasPrefix(PrepareReminders.prefix))
        XCTAssertEqual(req.content.categoryIdentifier, PrepareCategory.id)
        XCTAssertEqual(req.content.title, "Prepare about 120 ml"); XCTAssertEqual(req.content.subtitle, "Lull · window 2:25 – 2:55 PM")
        XCTAssertEqual(req.content.userInfo["prediction"] as? String, FeedPrediction.loggedKey(feeds(now: t(14))[0]))
        XCTAssertEqual(req.content.userInfo["babyId"] as? String, "baby-1")
        XCTAssertEqual(req.content.interruptionLevel, .active)
        let trigger = try XCTUnwrap(req.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(cal.date(from: trigger.dateComponents), t(14, 25))
        let cat = try XCTUnwrap(NotificationSetup.categories().first { $0.identifier == PrepareCategory.id })
        XCTAssertEqual(cat.actions.map(\.title), ["Log it now", "Remind me in 10 min", "Skip this feed"])
        XCTAssertEqual(cat.actions.map(\.identifier), [PrepareCategory.logNow, PrepareCategory.snooze, PrepareCategory.skip])
    }

    // MARK: Scheduling

    func testEachPlanReplacesTheAlertsAndTurningItOffClearsThem() async throws {
        let center = FakeCenter()
        center.pending["local.n1.down"] = UNNotificationRequest(identifier: "local.n1.down", content: UNNotificationContent(), trigger: nil)
        let r = reminders(center)
        r.schedule(feeds: feeds(now: t(14)), now: t(14), enabled: true, lead: 15, skipped: [])
        await settle()
        XCTAssertEqual(center.pending.keys.filter { $0.hasPrefix(PrepareReminders.prefix) }.count, 1)
        r.schedule(feeds: feeds(now: t(14)), now: t(14), enabled: true, lead: 30, skipped: [])
        await settle()
        let req = try XCTUnwrap(center.pending.values.first { $0.identifier.hasPrefix(PrepareReminders.prefix) })
        XCTAssertEqual(cal.date(from: try XCTUnwrap(req.trigger as? UNCalendarNotificationTrigger).dateComponents), t(14, 10), "30 minutes early now")
        r.schedule(feeds: feeds(now: t(14)), now: t(14), enabled: false, lead: 30, skipped: [])
        await settle()
        XCTAssertEqual(center.pending.keys.filter { $0.hasPrefix(PrepareReminders.prefix) }.count, 0, "off: none")
        XCTAssertNotNil(center.pending["local.n1.down"], "the sleep alerts are not touched")
    }

    func testRemindMeIn10MinutesAddsOneAlertThenAndSkipRemovesIt() async throws {
        let center = FakeCenter()
        let r = reminders(center)
        let req = try XCTUnwrap(r.requests(r.points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [])).first)
        await r.snooze(req.content, now: t(14, 25))
        let snoozed = try XCTUnwrap(center.pending.values.first)
        XCTAssertEqual(snoozed.content.title, "Prepare about 120 ml", "the same alert")
        XCTAssertEqual((snoozed.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval, 600)
        // a new plan keeps the snoozed one
        r.schedule(feeds: feeds(now: t(14, 26)), now: t(14, 26), enabled: true, lead: 15, skipped: [])
        await settle()
        XCTAssertNotNil(center.pending[snoozed.identifier])
        // Skip this feed: its alerts go, and it is not scheduled again
        let key = try XCTUnwrap(req.content.userInfo["prediction"] as? String)
        r.schedule(feeds: feeds(now: t(14, 26)), now: t(14, 26), enabled: true, lead: 15, skipped: [key])
        await settle()
        XCTAssertNil(center.pending[snoozed.identifier])
    }

    func testASnoozedAlertGoesWithItsFeed() async throws {
        let center = FakeCenter()
        let r = reminders(center)
        let req = try XCTUnwrap(r.requests(r.points(feeds: feeds(now: t(14)), now: t(14), lead: 15, skipped: [])).first)
        await r.snooze(req.content, now: t(14, 25))
        XCTAssertEqual(center.pending.keys.filter { $0.hasPrefix(PrepareReminders.snoozePrefix) }.count, 1)
        // the bottle is logged: the next plan has no such prediction, so its snoozed alert goes too
        r.schedule(feeds: [], now: t(14, 30), enabled: true, lead: 15, skipped: [])
        await settle()
        XCTAssertEqual(center.pending.keys.filter { $0.hasPrefix(PrepareReminders.snoozePrefix) }.count, 0)
    }

    // MARK: The buttons

    func makeStore(now: Date) throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { now }, seed: false); mock.calendar = cal
        mock.usePlan(plan())
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        s.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.prep.\(UUID().uuidString)")!)
        return (s, mock)
    }

    func testLogItNowLogsTheBottleNowWithTheAmountToOffer() async throws {
        let (s, _) = try makeStore(now: t(14, 25))
        await s.refresh()
        let key = FeedPrediction.loggedKey(try XCTUnwrap(s.feedPredictions.first))
        let logged = await s.handlePrepareAction(PrepareCategory.logNow, userInfo: ["prediction": key])
        let e = try XCTUnwrap(logged)
        XCTAssertEqual(e.type, EventKind.bottle)
        XCTAssertEqual(e.start, t(14, 25), "now: the predicted 2:40 is still ahead")
        XCTAssertEqual(e.payload["takenMl"]?.doubleValue, 120)
        XCTAssertFalse(s.feedPredictions.contains { $0.id == "feed-1" }, "its ghost goes")
        let again = await s.handlePrepareAction(PrepareCategory.logNow, userInfo: ["prediction": key])
        XCTAssertNil(again, "already logged: nothing more")
    }

    func testSigningOutTurnsItOffForTheNextAccount() throws {
        let (s, _) = try makeStore(now: t(14, 25))
        s.prefs.prepareReminders = true; s.prefs.prepareLead = 30; s.prefs.skipPrepare("feed-1@1")
        s.wipeLocal()
        XCTAssertFalse(s.prefs.prepareReminders); XCTAssertEqual(s.prefs.prepareLead, 15); XCTAssertEqual(s.prefs.skippedPrepares, [])
    }

    func testSkipThisFeedIsRememberedOnThisPhone() async throws {
        let (s, _) = try makeStore(now: t(14, 25))
        await s.refresh()
        let key = FeedPrediction.loggedKey(try XCTUnwrap(s.feedPredictions.first))
        let skipped = await s.handlePrepareAction(PrepareCategory.skip, userInfo: ["prediction": key])
        XCTAssertNil(skipped)
        XCTAssertTrue(s.prefs.skippedPrepares(forBaby: s.currentBabyID).contains(key))
        XCTAssertTrue(s.feedPredictions.contains { $0.id == "feed-1" }, "the prediction stays on the ring: only its alert is skipped")
    }
}
