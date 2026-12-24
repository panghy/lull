import XCTest
import SwiftData
import SwiftUI
@testable import Lull

/// iOS Live Activities: the wire contract with the server's fixture, the device and Live Activity routes, `X-Lull-Widget-Action`, the
/// Lock Screen buttons for any baby with their Undo, the token race guard, the local projection's rules, deep links and the switch.
@MainActor final class LiveActivitiesTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow = Date()
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
    let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")
    let hex64 = String(repeating: "ab", count: 32)

    override func setUp() async throws {
        Fmt.use24hOverride = false
        clockNow = t(14, 10)
    }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }

    // MARK: Fixtures and helpers

    func makeMock() -> MockAPIClient {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.calendar = cal
        mock.baby = theo
        mock.addBaby(mia, awakeDay: true)
        return mock
    }

    func makeStore(_ mock: MockAPIClient, clock: (() -> Date)? = nil, calendar: Calendar? = nil) throws -> AppStore {
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let storeClock: () -> Date = clock ?? { self.clockNow }
        let storeCal: Calendar = calendar ?? cal
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: storeClock, calendar: storeCal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.live.\(UUID().uuidString)")!)
        return store
    }

    /// Theo on screen, both babies pulled.
    func twoBabies() async throws -> (MockAPIClient, AppStore) {
        let mock = makeMock()
        let store = try makeStore(mock)
        await store.refresh()
        await store.pullOther(mia.id)
        XCTAssertEqual(store.currentBabyID, theo.id)
        return (mock, store)
    }

    func makeManager(_ store: AppStore, _ mock: MockAPIClient, host: FakeHost = FakeHost()) -> LiveActivityManager {
        let m = LiveActivityManager(store: store, api: mock, host: host, defaults: UserDefaults(suiteName: "lull.live.m.\(UUID().uuidString)")!)
        m.canStart = { true }
        m.wait = { _ in }
        m.appBuild = "1.0 (1)"
        m.apnsToken = { nil }
        return m
    }

    func fixture() throws -> (babyId: String, states: [String: Any]) {
        let path = #filePath.replacingOccurrences(of: "LiveActivitiesTests.swift", with: "Fixtures/live-activities.json")
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (try XCTUnwrap(o["babyId"] as? String), try XCTUnwrap(o["states"] as? [String: Any]))
    }

    func decode(_ any: Any) throws -> State {
        try JSONDecoder().decode(State.self, from: JSONSerialization.data(withJSONObject: any))
    }

    func base(_ phase: LullActivityPhase = .nap) -> State { State(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: phase) }

    // MARK: The wire contract (server fixture)

    func testEveryServerFixtureDecodesAndCoversEveryPhase() throws {
        let (babyId, states) = try fixture()
        XCTAssertEqual(babyId, babyId.lowercased())
        var phases: Set<String> = []
        for (name, raw) in states {
            let s = try decode(raw)
            XCTAssertNotNil(s.phaseKind, "\(name): \(s.phase) is a known phase")
            if let k = s.targetKind { XCTAssertNotNil(LullActivityTargetKind(rawValue: k), "\(name): \(k)") }
            XCTAssertEqual(s.schemaVersion, 1)
            XCTAssertNil(s.localUndo); XCTAssertNil(s.localFeedPausedSec)
            phases.insert(s.phase)
            // round trip: what the phone keeps is what the server sent
            XCTAssertEqual(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(s)), s, name)
            // the APNs payload stays well under Apple's 4 KB
            let payload: [String: Any] = ["aps": ["timestamp": 1_796_752_800, "event": "update", "content-state": raw, "stale-date": 1_796_780_700]]
            XCTAssertLessThan(try JSONSerialization.data(withJSONObject: payload).count, 1200, name)
            // every state draws: words, a timer or a target, and its buttons
            let p = LullActivityPresentation(babyId: babyId, style: .full, state: s, now: Date(timeIntervalSince1970: s.startedAt ?? s.targetTimeAt ?? 0), calendar: cal)
            XCTAssertFalse(p.phaseLabel.isEmpty, name)
            XCTAssertEqual(p.pills.count, 2, name)
            XCTAssertFalse(p.accessibilityLabel.isEmpty, name)
        }
        XCTAssertEqual(phases, Set(LullActivityPhase.allCases.map(\.rawValue)), "the fixture has every phase")
    }

    func testFixtureOverlapAndMultiBabyFieldsDecode() throws {
        let (_, states) = try fixture()
        let feed = try decode(XCTUnwrap(states["feed_breast_overlap_night"]))
        XCTAssertEqual(feed.phaseKind, .feedBreast)
        XCTAssertEqual(feed.feedSide, "left")
        XCTAssertEqual(feed.isNight, true)
        XCTAssertNotNil(feed.asleepSinceAt)
        XCTAssertTrue(feed.showBabyName)
        let dream = try decode(XCTUnwrap(states["dream_feed_night_upcoming"]))
        XCTAssertEqual(dream.isDreamFeed, true)
        XCTAssertEqual(dream.feedAmountMl, 110)
        let p = LullActivityPresentation(babyId: "b", style: .full, state: dream, calendar: cal)
        XCTAssertEqual(p.pills.map(\.title), ["Skip", "Log 110 ml"])
        XCTAssertEqual(p.babyName, "Theo")
        let wakeOpen = try decode(XCTUnwrap(states["nap_wake_open"]))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: wakeOpen, calendar: cal).track, .solid, "no frozen 0:00 for an open wake")
    }

    // MARK: Presentation

    func testThePresentationFollowsEachPhase() throws {
        let start = t(13), ideal = t(14, 30)
        var nap = base(.napWakeSoon)
        nap.openEventId = "s1"; nap.planRowId = "nap-2"; nap.startedAt = sec(start); nap.windowStartAt = sec(t(14)); nap.windowEndAt = sec(ideal)
        nap.targetKind = "wake_in"; nap.targetTimeAt = sec(ideal)
        var p = LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(14, 10), calendar: cal)
        // LUL-54: "Wake in", as on Home, the Watch and the widgets
        XCTAssertEqual(p.phaseLabel, "Wake in")
        XCTAssertEqual(p.tint, .lavender)
        XCTAssertEqual(p.clock, .countDown(to: ideal))
        XCTAssertEqual(p.track, .progress(t(14)...ideal))
        XCTAssertEqual(p.targetLabel, "Ideal wake 2:30 PM")
        XCTAssertEqual(p.pills.map(\.title), ["Stirring", "Awake"])
        XCTAssertEqual(p.pills[1].tint, .sun, "the Awake button is sun")
        XCTAssertEqual(p.pills[1].request, LullActivityRequest(babyId: "b", action: .awake, eventId: "s1", rowId: "nap-2"))
        XCTAssertEqual(p.accessibilityLabel, "Theo, Wake in 20 minutes, ideal wake at 2:30 PM, asleep for 1 hour 10 minutes")
        XCTAssertEqual(p.bodyURL.absoluteString, "lull://baby/b")

        // a night wake: Awake is Up for the day
        var night = nap; night.phase = LullActivityPhase.nightWakeSoon.rawValue; night.isNight = true
        p = LullActivityPresentation(babyId: "b", style: .full, state: night, calendar: cal)
        XCTAssertTrue(p.pills[1].request.isNight)

        var must = base(.napMustWake); must.openEventId = "s1"; must.planRowId = "nap-2"; must.startedAt = sec(start)
        must.targetKind = "wake_now"; must.targetTimeAt = sec(t(15))
        p = LullActivityPresentation(babyId: "b", style: .full, state: must, calendar: cal)
        XCTAssertEqual(p.phaseLabel, "Wake now")
        XCTAssertEqual(p.targetLabel, "Was due 3:00 PM")
        XCTAssertEqual(p.tint, .overdue)
        XCTAssertEqual(p.pills.map(\.request.action), [.tenMore, .wakeNow])
        XCTAssertEqual(p.pills[0].request.point, "must_wake_by", "the server's prompt point (parsePromptId)")
        XCTAssertEqual(p.pills[1].request.point, "must_wake_by", "Awake's waking_now answers the same prompt")
        XCTAssertEqual(p.track, .solid); XCTAssertNil(p.track.bar, "LUL-79: no bounded end, no bar")
        XCTAssertEqual(p.islandTrack, .halo)
        XCTAssertEqual(p.clock, .countUp(from: t(15)), "LUL-138: counts up from must-wake, not sleep start")
        XCTAssertEqual(p.clockSuffix, "late")

        var over = base(.putDownOverdue); over.planRowId = "nap-3"; over.isBedtime = true; over.targetKind = "nap_overdue"; over.targetTimeAt = sec(t(19))
        p = LullActivityPresentation(babyId: "b", style: .full, state: over, calendar: cal)
        XCTAssertEqual(p.phaseLabel, "Bedtime overdue")
        XCTAssertEqual(p.clock, .countUp(from: t(19)), "how long it has been due, not a frozen 0:00")
        XCTAssertEqual(p.tint, .overdue)
        XCTAssertEqual(p.pills.map(\.title), ["Log Actual", "Asleep Now"])
        XCTAssertEqual(p.pills[0].link?.absoluteString, "lull://baby/b/sleep", "Log Actual opens the Sleep entry")
        XCTAssertNil(p.pills[1].link); XCTAssertEqual(p.pills[1].request.action, .asleep)
        var soonDown = over; soonDown.phase = LullActivityPhase.putDownIdeal.rawValue; soonDown.targetKind = "ideal_down"
        p = LullActivityPresentation(babyId: "b", style: .full, state: soonDown, calendar: cal)
        XCTAssertEqual(p.pills.map(\.title), ["Push 10 min", "Asleep"], "not yet overdue: the snooze")
        XCTAssertEqual(p.pills[0].request.point, "must_down_by")

        var bottle = base(.feedUpcoming); bottle.planRowId = "feed-2"; bottle.feedMethod = "bottle"; bottle.targetKind = "feed_at"; bottle.targetTimeAt = sec(t(15))
        p = LullActivityPresentation(babyId: "b", style: .full, state: bottle, calendar: cal)
        XCTAssertEqual(p.pills.map(\.title), ["Push 10 min", "Log feed"], "no amount: the button opens the Feeding card")
        XCTAssertEqual(p.pills[1].link?.absoluteString, "lull://baby/b/feed/feed-2")
        bottle.feedAmountMl = 120
        p = LullActivityPresentation(babyId: "b", style: .full, state: bottle, calendar: cal)
        XCTAssertEqual(p.targetLabel, "Bottle ~3:00 PM · ~120 ml")
        XCTAssertEqual(p.pills[1].request.action, .logBottle)
        XCTAssertEqual(p.pills[1].request.amountMl, 120)
        bottle.feedMethod = "breast"
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: bottle, calendar: cal).pills.map(\.title), ["Push 10 min", "Start feed"])

        var feeding = base(.feedBreast); feeding.openEventId = "f1"; feeding.feedSide = "right"; feeding.startedAt = sec(t(14))
        p = LullActivityPresentation(babyId: "b", style: .full, state: feeding, calendar: cal)
        XCTAssertEqual(p.phaseLabel, "Feeding · Right")
        XCTAssertEqual(p.pills.map(\.title), ["Pause", "Done"])
        XCTAssertEqual(p.track, .solid); XCTAssertNil(p.track.bar, "LUL-79: a breast feed has no end, so no bar (it read as done)")
        XCTAssertEqual(p.islandTrack, .halo, "the Island keeps its still halo")
        XCTAssertEqual(p.targetLabel, "Started 2:00 PM", "the line under the bar moves up into its place")
        feeding.localFeedPausedSec = 754
        p = LullActivityPresentation(babyId: "b", style: .full, state: feeding, calendar: cal)
        XCTAssertEqual(p.clock, .paused(seconds: 754))
        XCTAssertEqual(p.badge, "Paused")
        XCTAssertEqual(p.pills.map(\.title), ["Resume", "Done"])

        feeding.localUndo = UndoBanner(token: "tok", label: "Feed saved", actionKind: "done", targetEventIds: ["f1"], expiresAt: 0)
        p = LullActivityPresentation(babyId: "b", style: .full, state: feeding, calendar: cal)
        XCTAssertEqual(p.pills.map(\.title), ["Undo"])
        XCTAssertEqual(p.pills[0].request, LullActivityRequest(babyId: "b", action: .undo, token: "tok"))
        XCTAssertTrue(p.accessibilityLabel.contains("Feed saved. Undo available"))

        // the name shows for a single-baby family too, even from an older payload that says showBabyName: false
        XCTAssertEqual(nap.showBabyName, false)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: nap, calendar: cal).babyName, "Theo")
        XCTAssertTrue(LullActivityPresentation(babyId: "b", style: .full, state: nap, calendar: cal).accessibilityLabel.contains("Theo"))
        // two babies: the name and its colour
        var two = nap; two.showBabyName = true; two.babyName = "  "
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: two, calendar: cal).babyName, "Baby")
        // a 24-hour phone
        Fmt.use24hOverride = true
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: nap, calendar: cal).targetLabel, "Ideal wake 14:30")
    }

    func testOverdueFeedsAreWarmAmberWithLogActualAndANowButton() throws {
        var bottle = base(.feedOverdue); bottle.planRowId = "feed-2"; bottle.feedMethod = "bottle"; bottle.feedAmountMl = 120
        bottle.targetKind = "feed_now"; bottle.targetTimeAt = sec(t(15))
        var p = LullActivityPresentation(babyId: "b", style: .full, state: bottle, now: t(15, 20), calendar: cal)
        XCTAssertEqual(p.tint, .overdue); XCTAssertEqual(p.symbol, "drop.fill")
        XCTAssertEqual(p.phaseLabel, "Feed overdue")
        XCTAssertEqual(p.targetLabel, "Bottle · was due 3:00 PM · ~120 ml")
        XCTAssertEqual(p.clock, .countUp(from: t(15)), "how long it has been due")
        XCTAssertEqual(p.track, .solid); XCTAssertNil(p.track.bar, "LUL-79: no bounded end, no bar")
        XCTAssertEqual(p.pills.map(\.title), ["Log Actual", "Log 120 ml"])
        XCTAssertEqual(p.pills[0].link?.absoluteString, "lull://baby/b/feed/feed-2")
        XCTAssertNil(p.pills[1].link); XCTAssertEqual(p.pills[1].request.action, .logBottle); XCTAssertEqual(p.pills[1].request.amountMl, 120)
        XCTAssertTrue(p.accessibilityLabel.contains("Feed overdue, due 20 minutes ago"), p.accessibilityLabel)

        // no amount: one link only (Log feed opens the Feeding card)
        var noAmount = bottle; noAmount.feedAmountMl = nil
        p = LullActivityPresentation(babyId: "b", style: .full, state: noAmount, calendar: cal)
        XCTAssertEqual(p.pills.map(\.title), ["Push 10 min", "Log feed"])
        XCTAssertEqual(p.pills.compactMap(\.link).count, 1)

        var breast = bottle; breast.feedMethod = "breast"; breast.feedAmountMl = nil; breast.planRowId = nil
        p = LullActivityPresentation(babyId: "b", style: .full, state: breast, calendar: cal)
        XCTAssertEqual(p.pills.map(\.title), ["Log Actual", "Start Now"])
        XCTAssertEqual(p.pills[0].link?.absoluteString, "lull://baby/b/feed")
        XCTAssertNil(p.pills[1].link); XCTAssertEqual(p.pills[1].request.action, .startFeed)

        var dream = bottle; dream.isDreamFeed = true
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: dream, calendar: cal).phaseLabel, "Dream feed overdue")

        // the stopwatch is coral only when it counts how late it is
        XCTAssertEqual(p.clockColor, LullPalette.overdue)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: base(.feedDue), calendar: cal).clockColor, LullPalette.text)
    }

    /// Overdue is a calm warm amber-orange, never the destructive coral: the same tint on the Lock Screen, StandBy and the Dynamic Island.
    func testOverduePhasesUseTheWarmAmberOverdueTint() {
        for ph in [LullActivityPhase.putDownOverdue, .napMustWake, .feedOverdue] {
            XCTAssertEqual(LullActivityPresentation.tint(ph), .overdue, "\(ph)")
        }
        XCTAssertEqual(LullActivityPresentation.Tint.overdue.color, LullPalette.overdue)
        XCTAssertEqual(LullPalette.overdue, LullPalette.hex(0xF59342))
        XCTAssertNotEqual(LullPalette.overdue, LullPalette.coral, "coral stays for destructive actions and errors")
        XCTAssertNotEqual(LullPalette.overdue, LullPalette.sand)
        var must = base(.napMustWake); must.targetKind = "wake_now"; must.targetTimeAt = sec(t(15))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: must, calendar: cal).clockColor, LullPalette.overdue)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: base(.nap), calendar: cal).clockColor, LullPalette.text)
    }

    func testTheIntentCarriesTheRequest() {
        let r = LullActivityRequest(babyId: "9B1D2C3E-0000-4000-8000-0000000000B2", action: .tenMore, eventId: nil, rowId: "nap-2", isNight: true,
                                    amountMl: nil, point: "should_wake_by", token: nil)
        let back = LullActivityIntent(r).request
        XCTAssertEqual(back?.babyId, r.babyId.lowercased())
        XCTAssertEqual(back?.action, .tenMore)
        XCTAssertNil(back?.eventId); XCTAssertNil(back?.amountMl); XCTAssertNil(back?.token)
        XCTAssertEqual(back?.rowId, "nap-2"); XCTAssertEqual(back?.point, "should_wake_by"); XCTAssertEqual(back?.isNight, true)
    }

    // MARK: Device and Live Activity routes

    func json(_ e: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as? [String: Any])
    }

    func testDeviceInfoSendsTheEnvironmentWithEitherToken() throws {
        let start = try json(DeviceInfo(liveActivityStartToken: hex64, apnsEnvironment: "sandbox", appBuild: "1"))
        XCTAssertEqual(start["liveActivityStartToken"] as? String, hex64)
        XCTAssertEqual(start["apnsEnvironment"] as? String, "sandbox", "a start token alone still says sandbox (alerts denied)")
        XCTAssertNil(start["apnsToken"])

        let both = try json(DeviceInfo(apnsToken: hex64, liveActivityStartToken: hex64, apnsEnvironment: "production", appBuild: "1"))
        XCTAssertEqual(both["apnsEnvironment"] as? String, "production")

        let cleared = try json(DeviceInfo(clearsLiveActivityStartToken: true, appBuild: "1"))
        XCTAssertTrue(cleared["liveActivityStartToken"] is NSNull, "null clears the server's start token")
        XCTAssertNil(cleared["apnsEnvironment"])

        let plain = try json(DeviceInfo(appBuild: "1"))
        XCTAssertNil(plain["liveActivityStartToken"]); XCTAssertNil(plain["apnsEnvironment"]); XCTAssertNil(plain["apnsToken"])
    }

    func http() -> HTTPAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStub.self]
        HTTPStub.requests = []; HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (200, "{}") }
        return HTTPAPIClient(base: URL(string: "https://lull.test/api")!, session: URLSession(configuration: config), tokenProvider: { "tok" })
    }

    func testWidgetActionHeaderGoesOnEventWritesOnlyInItsScope() async throws {
        let api = http()
        let e = EventDTO(type: EventKind.stir, start: t(14), payload: ["level": "stirring"], updatedAt: t(14))
        _ = try? await WidgetActionScope.$current.withValue("commit") { try await api.pushEvents([e]) }
        _ = try? await WidgetActionScope.$current.withValue("commit") { try await api.patchEvent(e) }
        _ = try? await WidgetActionScope.$current.withValue("undo") { try await api.deleteEvent(id: e.id, updatedAt: t(14)) }
        _ = try? await api.pushEvents([e])
        let seen = HTTPStub.requests.map { ($0.request.httpMethod ?? "", $0.request.url!.path, $0.request.value(forHTTPHeaderField: "X-Lull-Widget-Action")) }
        XCTAssertEqual(seen.count, 4)
        XCTAssertEqual(seen[0].0, "POST"); XCTAssertEqual(seen[0].2, "commit")
        XCTAssertEqual(seen[1].0, "PATCH"); XCTAssertEqual(seen[1].1, "/api/events/\(e.id)"); XCTAssertEqual(seen[1].2, "commit")
        XCTAssertEqual(seen[2].0, "DELETE"); XCTAssertEqual(seen[2].2, "undo")
        XCTAssertNil(seen[3].2, "an ordinary write has no header")
    }

    func testLiveActivityRoutes() async throws {
        let api = http()
        try await BabyScope.$current.withValue("b9") {
            try await api.upsertLiveActivity(LiveActivityRegistration(activityId: "act-1", babyId: mia.id, pushToken: hex64, apnsEnvironment: "sandbox"))
            try await api.deleteLiveActivity(activityId: "act-1")
        }
        XCTAssertEqual(HTTPStub.requests.count, 2)
        let put = HTTPStub.requests[0]
        XCTAssertEqual(put.request.httpMethod, "PUT")
        XCTAssertEqual(put.request.url?.path, "/api/live-activities")
        XCTAssertNil(put.request.value(forHTTPHeaderField: "X-Lull-Baby"), "the baby is in the body")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: put.body) as? [String: String])
        XCTAssertEqual(body, ["activityId": "act-1", "babyId": mia.id, "pushToken": hex64, "apnsEnvironment": "sandbox"])
        XCTAssertEqual(HTTPStub.requests[1].request.httpMethod, "DELETE")
        XCTAssertEqual(HTTPStub.requests[1].request.url?.path, "/api/live-activities/act-1")
    }

    // MARK: Lock Screen buttons for any baby

    func testAsleepForAnotherBabyWritesItsOwnEventWithTheCommitHeaderAndUndoDeletesIt() async throws {
        let (mock, store) = try await twoBabies()
        let runner = LockScreenActionRunner(store: store)
        guard case .undoable(let label, let ids, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .asleep, rowId: "m-n2")))
        else { return XCTFail("undoable") }
        XCTAssertEqual(label, "Asleep logged")
        XCTAssertEqual(store.currentBabyID, theo.id, "the baby on screen does not change")
        XCTAssertNil(store.event(id: ids[0]), "not on Theo's Home")
        let sleep = try XCTUnwrap(store.events(ofBaby: mia.id).first { $0.id == ids[0] })
        XCTAssertEqual(sleep.type, EventKind.sleep)
        XCTAssertEqual(sleep.source, "widget")
        XCTAssertNil(sleep.end)
        await store.flush()
        let put = try XCTUnwrap(mock.widgetActions.last { $0.ids.contains(sleep.id) })
        XCTAssertEqual(put.kind, "put"); XCTAssertEqual(put.action, "commit")
        XCTAssertEqual(mock.pushHeaders.last { $0.ids.contains(sleep.id) }?.baby, mia.id)
        XCTAssertNil(runner.run(LullActivityRequest(babyId: mia.id, action: .asleep)), "already asleep: nothing more")

        runner.undo(UndoBanner(token: "x", label: label, actionKind: "asleep", targetEventIds: ids, expiresAt: 0), babyId: mia.id, reopen: nil)
        await store.flush()
        let del = try XCTUnwrap(mock.widgetActions.last)
        XCTAssertEqual(del.kind, "delete"); XCTAssertEqual(del.ids, [sleep.id]); XCTAssertEqual(del.action, "undo")
        XCTAssertEqual(mock.events[sleep.id]?.deleted, true)
        XCTAssertNil(store.openSleep(ofBaby: mia.id))
    }

    func testAwakeEndsTheSleepAndUndoReopensIt_DayAndNight() async throws {
        let (mock, store) = try await twoBabies()
        let runner = LockScreenActionRunner(store: store)
        _ = runner.run(LullActivityRequest(babyId: mia.id, action: .asleep))
        await store.flush()
        let sleep = try XCTUnwrap(store.openSleep(ofBaby: mia.id))
        clockNow = clockNow.addingTimeInterval(50 * 60)

        // by day: Awake ends the sleep (a PATCH with the commit header)
        guard case .undoable(let label, let ids, let sleepId, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .awake, eventId: sleep.id)))
        else { return XCTFail() }
        XCTAssertEqual(label, "Awake logged"); XCTAssertEqual(ids, [sleep.id]); XCTAssertEqual(sleepId, sleep.id)
        await store.flush()
        XCTAssertEqual(mock.events[sleep.id]?.end, clockNow)
        XCTAssertEqual(mock.widgetActions.last?.kind, "patch"); XCTAssertEqual(mock.widgetActions.last?.action, "commit")
        runner.undo(UndoBanner(token: "x", label: label, actionKind: "awake", targetEventIds: ids, sleepId: sleepId, expiresAt: 0), babyId: mia.id, reopen: nil)
        await store.flush()
        XCTAssertNil(mock.events[sleep.id]?.end, "open again")
        XCTAssertEqual(mock.widgetActions.last?.action, "undo")

        // by night: Up for the day ends the sleep and starts the day, with the waking_now decision in the wake zone; Undo takes all back
        guard case .undoable(let nightLabel, let nightIds, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .wakeNow,
                                                                                                            eventId: sleep.id, rowId: "m-bed", isNight: true,
                                                                                                            point: "must_wake_by")))
        else { return XCTFail() }
        XCTAssertEqual(nightLabel, "Up for the day")
        XCTAssertEqual(nightIds.count, 3)
        await store.flush()
        let all = store.events(ofBaby: mia.id)
        let day = try XCTUnwrap(all.first { $0.id == nightIds[1] })
        XCTAssertEqual(day.type, EventKind.dayStart); XCTAssertEqual(day.source, "widget")
        let decision = try XCTUnwrap(all.first { $0.id == nightIds[2] })
        XCTAssertEqual(decision.text("choice"), "waking_now"); XCTAssertEqual(decision.text("promptId"), "m-bed:must_wake_by")
        XCTAssertEqual(decision.text("sleepId"), sleep.id)
        XCTAssertNotNil(mock.events[sleep.id]?.end)
        runner.undo(UndoBanner(token: "y", label: nightLabel, actionKind: "wake_now", targetEventIds: nightIds, sleepId: sleep.id, expiresAt: 0),
                    babyId: mia.id, reopen: nil)
        await store.flush()
        XCTAssertNil(mock.events[sleep.id]?.end)
        XCTAssertEqual(mock.events[day.id]?.deleted, true)
        XCTAssertEqual(mock.events[decision.id]?.deleted, true)
        XCTAssertEqual(store.currentBabyID, theo.id)
    }

    func testStartPauseDoneAndUndoKeepTheFeedsPause() async throws {
        let (mock, store) = try await twoBabies()
        let runner = LockScreenActionRunner(store: store)
        guard case .undoable(_, let ids, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .startFeed))) else { return XCTFail() }
        let feedId = ids[0]
        XCTAssertEqual(store.runningFeed(ofBaby: mia.id)?.id, feedId)
        XCTAssertEqual(store.feedPauses(ofBaby: mia.id)[feedId]?.currentSide, "left")
        XCTAssertTrue(store.feedPauses.isEmpty, "Theo's pauses are untouched")
        clockNow = clockNow.addingTimeInterval(300)
        XCTAssertEqual(runner.run(LullActivityRequest(babyId: mia.id, action: .pauseFeed, eventId: feedId)), .applied)
        XCTAssertNotNil(store.feedPauses(ofBaby: mia.id)[feedId]?.pausedAt)
        XCTAssertEqual(runner.run(LullActivityRequest(babyId: mia.id, action: .pauseFeed, eventId: feedId)), .applied, "an old Pause again: no change")
        XCTAssertNotNil(store.feedPauses(ofBaby: mia.id)[feedId]?.pausedAt)

        // the card's feeding time stands still at 5 minutes
        let manager = makeManager(store, mock)
        XCTAssertEqual(manager.projectedState(forBaby: mia.id)?.localFeedPausedSec, 300)

        clockNow = clockNow.addingTimeInterval(600)
        guard case .undoable(let label, _, _, let reopen) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .done, eventId: feedId)))
        else { return XCTFail() }
        XCTAssertEqual(label, "Feed saved")
        await store.flush()
        let ended = try XCTUnwrap(mock.events[feedId])
        XCTAssertEqual(ended.end, clockNow.addingTimeInterval(-600), "a paused feed ends at its pause")
        XCTAssertEqual(ended.payload["activeSeconds"], .number(300))
        XCTAssertNil(store.feedPauses(ofBaby: mia.id)[feedId])

        runner.undo(UndoBanner(token: "x", label: label, actionKind: "done", targetEventIds: [feedId], expiresAt: 0), babyId: mia.id, reopen: reopen)
        await store.flush()
        XCTAssertNil(mock.events[feedId]?.end)
        XCTAssertNil(mock.events[feedId]?.payload["activeSeconds"])
        XCTAssertNotNil(store.feedPauses(ofBaby: mia.id)[feedId]?.pausedAt, "it comes back paused, as it was")
        XCTAssertEqual(store.feedPauses(ofBaby: mia.id)[feedId]?.sideCredited["left"], 300)
    }

    func testLogBottleMatchesLogItWithTheLastMilkAndItsGhostComesBackOnUndo() async throws {
        // LUL-91: pin `now` and pass the test calendar into MockAPIClient at init (with seed: false so no default-timezone
        // seed-bottle from Calendar.current can supersede feed-1 after plan.createdAt), and exercise SGT, UTC and a US zone.
        for tzID in ["Asia/Singapore", "UTC", "America/Los_Angeles"] {
            var tzCal = Calendar(identifier: .gregorian)
            tzCal.timeZone = try XCTUnwrap(TimeZone(identifier: tzID))
            let pinnedNow = try XCTUnwrap(tzCal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 10)))
            let dayStart = try XCTUnwrap(tzCal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 7, minute: 0)))
            let mock = MockAPIClient(clock: { pinnedNow }, seed: false, calendar: tzCal)
            mock.baby = theo
            var row = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: pinnedNow.addingTimeInterval(10 * 60), likely: pinnedNow.addingTimeInterval(25 * 60),
                              latest: pinnedNow.addingTimeInterval(40 * 60))
            row.method = "bottle"; row.volumeMl = VolumeRange(min: 110, max: 130)
            mock.usePlan(PlanDTO(rows: [row], dayStart: dayStart, createdAt: pinnedNow.addingTimeInterval(-3600)))
            let store = try makeStore(mock, clock: { pinnedNow }, calendar: tzCal)
            await store.refresh()
            store.prefs.lastMilk = "breast milk"
            XCTAssertEqual(store.feedPredictions.map(\.id), ["feed-1"], tzID)
            let runner = LockScreenActionRunner(store: store)
            guard case .undoable(let label, let ids, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: theo.id, action: .logBottle, rowId: "feed-1",
                                                                                                        amountMl: 120)), tzID)
            else { return XCTFail(tzID) }
            XCTAssertEqual(label, "Bottle logged · 120 ml", tzID)
            let e = try XCTUnwrap(store.event(id: ids[0]), tzID)
            XCTAssertEqual(e.source, "widget", tzID)
            XCTAssertEqual(e.payload["takenMl"], .number(120), tzID); XCTAssertEqual(e.payload["offeredMl"], .number(120), tzID)
            XCTAssertEqual(e.payload["milk"], .string("breast_milk"), tzID)
            XCTAssertEqual(e.start, pinnedNow, "the predicted time is still ahead: now (\(tzID))")
            XCTAssertEqual(store.loggedPredictions.values.first, e.id, tzID)
            XCTAssertTrue(store.feedPredictions.isEmpty, "its ghost goes (\(tzID))")
            runner.undo(UndoBanner(token: "x", label: label, actionKind: "log_bottle", targetEventIds: ids, expiresAt: 0), babyId: theo.id, reopen: nil)
            XCTAssertTrue(store.loggedPredictions.isEmpty, tzID)
            XCTAssertEqual(store.feedPredictions.map(\.id), ["feed-1"], "and comes back (\(tzID))")
        }
    }

    func testTenMoreSkipStirAndSettledWriteTheirDecisionsAndTheLogSaysFromLockScreen() async throws {
        let (_, store) = try await twoBabies()
        let runner = LockScreenActionRunner(store: store)
        guard case .undoable(_, let snooze, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .tenMore, rowId: "m-n2",
                                                                                                point: "must_down_by")))
        else { return XCTFail() }
        let d = try XCTUnwrap(store.events(ofBaby: mia.id).first { $0.id == snooze[0] })
        XCTAssertEqual(d.text("choice"), "ten_more"); XCTAssertEqual(d.text("promptId"), "m-n2:must_down_by")
        let lines = DecisionDetail.lines(for: d, baby: BabyRef(baby: mia), now: clockNow)
        XCTAssertEqual(lines.last, DecisionDetail.Line(label: "How", value: "From Lock Screen"))
        XCTAssertEqual(lines.first?.value, "Put Mia down?")

        guard case .undoable(let skipLabel, let skip, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .skip, rowId: "dream")))
        else { return XCTFail() }
        XCTAssertEqual(skipLabel, "Dream feed skipped")
        let s = try XCTUnwrap(store.events(ofBaby: mia.id).first { $0.id == skip[0] })
        XCTAssertEqual(s.text("choice"), "skip"); XCTAssertEqual(s.text("promptId"), "dream:dream_feed"); XCTAssertEqual(s.text("category"), "DREAM_FEED")

        XCTAssertNil(runner.run(LullActivityRequest(babyId: mia.id, action: .stir)), "no open sleep: no stir")
        _ = runner.run(LullActivityRequest(babyId: mia.id, action: .asleep))
        let sleep = try XCTUnwrap(store.openSleep(ofBaby: mia.id))
        guard case .undoable(_, let stir, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .stir, eventId: sleep.id))) else { return XCTFail() }
        let st = try XCTUnwrap(store.events(ofBaby: mia.id).first { $0.id == stir[0] })
        XCTAssertEqual(st.text("level"), "stirring"); XCTAssertEqual(st.text("sleepId"), sleep.id)
        clockNow = clockNow.addingTimeInterval(120)
        guard case .undoable(let backLabel, let settled, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .settle, eventId: sleep.id)))
        else { return XCTFail() }
        XCTAssertEqual(backLabel, "Back asleep logged")
        XCTAssertEqual(store.events(ofBaby: mia.id).first { $0.id == settled[0] }?.type, EventKind.settled)
    }

    // MARK: The manager: the Undo hold, the token guard, a cold card

    func testTheUndoHoldIsGuardedByItsToken() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        await manager.reconcile()
        let card = try XCTUnwrap(host.handles.first { $0.babyId == mia.id })
        XCTAssertEqual(card.state.phaseKind, .putDownSoon)
        XCTAssertTrue(card.state.showBabyName)
        XCTAssertEqual(card.state.babyName, "Mia")

        let gate = Gate()
        manager.wait = { _ in await gate.wait() }
        manager.newToken = { "tok-1" }
        let tap = Task { await manager.perform(LullActivityRequest(babyId: mia.id, action: .asleep, rowId: "m-n2")) }
        try await until { gate.waiting }
        // the hold: the new state (asleep) with the Undo, kept past its 10 seconds by the stale date
        XCTAssertEqual(card.state.localUndo?.token, "tok-1")
        XCTAssertEqual(card.state.localUndo?.label, "Asleep logged")
        XCTAssertEqual(card.state.phaseKind, .nap)
        XCTAssertEqual(card.staleDates.last??.timeIntervalSince(clockNow), 12)
        XCTAssertNotNil(store.openSleep(ofBaby: mia.id), "written at once, before the 10 seconds")
        // the send runs beside the hold, not before it (see testWhenTheHoldStartsItsWritesHaveNotGoneOutYet): wait for the outbox
        await store.flush()
        XCTAssertEqual(mock.widgetActions.last?.action, "commit", "and sent")

        // a stale Undo (another token) does nothing
        await manager.perform(LullActivityRequest(babyId: mia.id, action: .undo, token: "old"))
        XCTAssertEqual(card.state.localUndo?.token, "tok-1")
        // the real Undo reverses it, and the hold goes
        await manager.perform(LullActivityRequest(babyId: mia.id, action: .undo, token: "tok-1"))
        XCTAssertNil(card.state.localUndo)
        XCTAssertNil(store.openSleep(ofBaby: mia.id))
        XCTAssertEqual(card.state.phaseKind, .putDownSoon)
        XCTAssertEqual(mock.widgetActions.last?.action, "undo")
        let updates = card.updates.count
        // the first tap's wait ends: its token is gone, so it leaves the card alone
        gate.open()
        await tap.value
        XCTAssertEqual(card.updates.count, updates)
    }

    /// LUL-58: the hold starts before the writes it queued have had a turn on the main actor. The send runs in its own task, so a test
    /// that looks at what was sent must wait for the outbox; whether it went out by the time the hold is seen is down to scheduling.
    func testWhenTheHoldStartsItsWritesHaveNotGoneOutYet() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        await manager.reconcile()
        let card = try XCTUnwrap(host.handles.first { $0.babyId == mia.id })
        let sending = Gate(), undoWindow = Gate()
        var atHold: (sent: [String?], sending: Bool)?
        // seen from inside the hold, the earliest a test can look: the order of the main actor's work, not a timing
        undoWindow.onWait = { atHold = (mock.widgetActions.map(\.action), sending.waiting) }
        manager.flushWrites = { await sending.wait(); await store.flush() }
        manager.wait = { _ in await undoWindow.wait() }
        manager.newToken = { "tok-1" }
        let tap = Task { await manager.perform(LullActivityRequest(babyId: mia.id, action: .asleep, rowId: "m-n2")) }
        try await until { undoWindow.waiting && sending.waiting }
        let held = try XCTUnwrap(atHold)
        XCTAssertFalse(held.sent.contains("commit"), "nothing is sent yet when the hold starts")
        XCTAssertFalse(held.sending, "the manager's send has not started either")
        // waiting for the outbox sends it, with the hold still showing
        await store.flush()
        XCTAssertEqual(mock.widgetActions.last?.action, "commit")
        XCTAssertEqual(card.state.localUndo?.token, "tok-1")
        sending.open(); undoWindow.open()
        await tap.value
    }

    /// LUL-58: a flush that finds one running waits for it, and that one still sends a write queued while it was sending, in the same pass.
    func testAFlushThatFindsOneRunningReturnsOnlyOnceAWriteQueuedMeanwhileIsSent() async throws {
        let (mock, store) = try await twoBabies()
        let pushing = Gate()
        var held = false
        mock.onPut = { if !held { held = true; await pushing.wait() } }
        let first = store.log(EventKind.diaper, payload: ["kind": "wet"])
        let running = Task { await store.flush() }
        try await until { pushing.waiting }
        // queued while the first push is out
        let second = store.log(EventKind.diaper, payload: ["kind": "dirty"])
        let late = Task { await store.flush() }
        try await until { mock.pushBatches.count == 1 }
        pushing.open()
        await late.value
        XCTAssertEqual(mock.pushBatches.flatMap { $0 }.filter { [first.id, second.id].contains($0) }, [first.id, second.id], "both sent, in order")
        XCTAssertEqual(store.pendingCount, 0)
        await running.value
    }

    func testAfterTheHoldTheCardSettlesOrEnds() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        await manager.reconcile()
        let card = try XCTUnwrap(host.handles.first { $0.babyId == mia.id })
        await manager.perform(LullActivityRequest(babyId: mia.id, action: .asleep, rowId: "m-n2"))
        XCTAssertNil(card.state.localUndo)
        XCTAssertEqual(card.state.phaseKind, .nap, "settled to the nap")
        let sleep = try XCTUnwrap(card.state.openEventId)
        // late in the afternoon: the nap row is over and bedtime is more than an hour off
        clockNow = clockNow.addingTimeInterval(3 * 3600)
        await manager.perform(LullActivityRequest(babyId: mia.id, action: .awake, eventId: sleep))
        XCTAssertTrue(card.ended, "awake with nothing coming: the card ends")
    }

    func testAButtonOnAPartnersCardPullsTheSleepFirst() async throws {
        let mock = makeMock()
        let store = try makeStore(mock)
        await store.refresh()   // Theo only: Mia's events are not on this phone
        // the partner put Mia down; the server started her card on this phone
        let sleep = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-40 * 60), payload: ["location": "crib"], updatedAt: clockNow)
        _ = try await BabyScope.$current.withValue(mia.id) { try await mock.pushEvents([sleep]) }
        let host = FakeHost()
        host.handles.append(FakeHandle(babyId: mia.id, state: base(.nap), host: host))
        let manager = makeManager(store, mock, host: host)
        XCTAssertNil(store.cachedEvent(sleep.id, ofBaby: mia.id))
        await manager.perform(LullActivityRequest(babyId: mia.id, action: .awake, eventId: sleep.id))
        XCTAssertEqual(mock.events[sleep.id]?.end, clockNow)
        XCTAssertEqual(store.currentBabyID, theo.id)
    }

    func testTokensAndTheSwitch() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        XCTAssertTrue(manager.enabled, "on by default")
        await manager.startTokenChanged(hex64)
        XCTAssertEqual(mock.devices.last?.liveActivityStartToken, hex64)
        await manager.reconcile()
        let card = try XCTUnwrap(host.handles.first { $0.babyId == mia.id })
        await manager.pushTokenChanged(activityId: card.activityId, babyId: mia.id, token: hex64)
        XCTAssertEqual(mock.liveActivities[card.activityId]?.babyId, mia.id)
        XCTAssertEqual(mock.liveActivities[card.activityId]?.pushToken, hex64)

        await manager.setEnabled(false)
        XCTAssertTrue(card.ended)
        XCTAssertTrue(host.handles.isEmpty)
        XCTAssertEqual(mock.devices.last?.clearsLiveActivityStartToken, true)
        XCTAssertTrue(mock.deletedLiveActivities.contains(card.activityId))
        XCTAssertTrue(mock.liveActivities.isEmpty)
        await manager.reconcile()
        XCTAssertTrue(host.handles.isEmpty, "off: no card comes back")

        await manager.setEnabled(true)
        XCTAssertEqual(mock.devices.last?.liveActivityStartToken, hex64, "the start token goes back")
        XCTAssertNotNil(host.handles.first { $0.babyId == mia.id })
    }

    func testReconcileEndsARemovedBabysCardAndADuplicate() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let gone = FakeHandle(babyId: "00000000-0000-4000-8000-00000000dead", state: base(), host: host)
        let first = FakeHandle(babyId: mia.id, state: base(), host: host), second = FakeHandle(babyId: mia.id, state: base(), host: host)
        host.handles = [gone, first, second]
        await makeManager(store, mock, host: host).reconcile()
        XCTAssertTrue(gone.ended); XCTAssertTrue(second.ended); XCTAssertFalse(first.ended)
    }

    // MARK: Review fixes: stale caches, tokens on a silent wake, the hold, the switch offline, prompt points

    func testAFullReconcileKeepsACardWhoseBabyCouldNotBePulled() async throws {
        let mock = makeMock()
        let store = try makeStore(mock)
        await store.refresh()   // Theo only: Mia's events are not on this phone
        // the partner put Mia down; the server started her card on this phone
        let sleep = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-40 * 60), payload: ["location": "crib"], updatedAt: clockNow)
        _ = try await BabyScope.$current.withValue(mia.id) { try await mock.pushEvents([sleep]) }
        let host = FakeHost()
        var started = base(.nap); started.openEventId = sleep.id
        let card = FakeHandle(babyId: mia.id, state: started, host: host)
        let stranger = FakeHandle(babyId: "00000000-0000-4000-8000-00000000beef", state: base(), host: host)
        host.handles = [card, stranger]
        let manager = makeManager(store, mock, host: host)

        // a pull or a write about Theo: Mia's card is not looked at
        await manager.reconcile(only: [theo.id])
        XCTAssertFalse(card.ended); XCTAssertTrue(card.updates.isEmpty)
        // offline: neither Mia's pull nor the list works, so no card ends from what this phone has
        mock.offline = true
        await manager.reconcile()
        XCTAssertFalse(card.ended); XCTAssertTrue(card.updates.isEmpty); XCTAssertFalse(stranger.ended)
        // online: Mia is pulled first, so her card follows the sleep; the list says the other baby is gone
        mock.offline = false
        await manager.reconcile()
        XCTAssertFalse(card.ended)
        XCTAssertEqual(card.state.openEventId, sleep.id); XCTAssertEqual(card.state.babyName, "Mia")
        XCTAssertTrue(stranger.ended)
    }

    func testTheCardOfTheBabyOnScreenWaitsForItsOwnPull() async throws {
        let mock = makeMock()
        let store = try makeStore(mock)
        await store.refresh()
        XCTAssertEqual(store.currentBabyID, theo.id)
        // the partner put Theo down; the server started his card on this phone
        let sleep = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-40 * 60), payload: ["location": "crib"], updatedAt: clockNow)
        _ = try await BabyScope.$current.withValue(theo.id) { try await mock.pushEvents([sleep]) }
        let host = FakeHost()
        var started = base(.nap); started.openEventId = sleep.id
        let card = FakeHandle(babyId: theo.id, state: started, host: host)
        host.handles = [card]
        let manager = makeManager(store, mock, host: host)

        // the foreground's pull fails: Theo's cache has no sleep, so nothing may end or change his card
        mock.offline = true
        await store.refresh()
        XCTAssertTrue(store.planNotRefreshed)
        await manager.afterRefresh()
        await manager.reconcile()
        await manager.reconcile(only: [theo.id])
        XCTAssertFalse(card.ended); XCTAssertTrue(card.updates.isEmpty)
        // the pull works: the card follows the sleep
        mock.offline = false
        await store.refresh()
        XCTAssertFalse(store.planNotRefreshed)
        await manager.afterRefresh()
        XCTAssertFalse(card.ended)
        XCTAssertEqual(card.state.openEventId, sleep.id); XCTAssertEqual(card.state.startedAt, sec(sleep.start))
    }

    func testASilentWakeSendsTheTokensActivityKitHasNow() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let card = FakeHandle(babyId: mia.id, state: base(), host: host)
        host.handles = [card]
        let token = String(repeating: "cd", count: 32)
        host.pushToStartToken = hex64; card.pushToken = token
        let manager = makeManager(store, mock, host: host)
        await manager.uploadPending()   // no token stream has delivered anything yet
        XCTAssertEqual(mock.devices.last?.liveActivityStartToken, hex64)
        XCTAssertEqual(mock.liveActivities[card.activityId]?.pushToken, token)
        XCTAssertEqual(mock.liveActivities[card.activityId]?.babyId, mia.id)
        let next = String(repeating: "ef", count: 32)
        card.pushToken = next
        await manager.reconcile()
        XCTAssertEqual(mock.liveActivities[card.activityId]?.pushToken, next)
    }

    func testTheUndoHoldStartsBeforeTheWritesAreSentAndNothingReplacesIt() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        await manager.reconcile()
        let card = try XCTUnwrap(host.handles.first { $0.babyId == mia.id })
        let sending = Gate(), undoWindow = Gate()
        manager.flushWrites = { await sending.wait() }
        manager.wait = { _ in await undoWindow.wait() }
        manager.newToken = { "tok-1" }
        let tap = Task { await manager.perform(LullActivityRequest(babyId: mia.id, action: .asleep, rowId: "m-n2")) }
        // the 10 seconds run while the writes are still going out: both are under way at once (the send starts in its own task,
        // which may have its turn only after the hold has started, so wait for both rather than check the send at once)
        try await until { undoWindow.waiting && sending.waiting }
        XCTAssertEqual(card.state.localUndo?.token, "tok-1")
        // past the card's own expiry time, a sync, the foreground or a settle still leave the hold alone
        clockNow = clockNow.addingTimeInterval(60)
        await manager.reconcile()
        await manager.reconcile(only: [mia.id])
        await manager.settle(mia.id)
        XCTAssertEqual(card.state.localUndo?.token, "tok-1")
        undoWindow.open()
        // the card settles at the end of the hold, without waiting for the writes
        try await until { card.state.localUndo == nil }
        XCTAssertEqual(card.state.phaseKind, .nap)
        XCTAssertNil(manager.holds[mia.id])
        sending.open()
        await tap.value
    }

    func testTurningOffOfflineClearsTheTokensOnceTheServerIsBack() async throws {
        let (mock, store) = try await twoBabies()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        await manager.startTokenChanged(hex64)
        await manager.reconcile()
        let card = try XCTUnwrap(host.handles.first { $0.babyId == mia.id })
        await manager.pushTokenChanged(activityId: card.activityId, babyId: mia.id, token: hex64)
        XCTAssertNotNil(mock.liveActivities[card.activityId])

        mock.offline = true
        await manager.setEnabled(false)
        XCTAssertTrue(card.ended)
        XCTAssertNotEqual(mock.devices.last?.clearsLiveActivityStartToken, true, "not sent yet")
        XCTAssertTrue(manager.defaults.bool(forKey: LiveActivityManager.pendingClearKey))
        mock.offline = false
        await manager.reconcile()
        XCTAssertEqual(mock.devices.last?.clearsLiveActivityStartToken, true)
        XCTAssertTrue(mock.deletedLiveActivities.contains(card.activityId))
        XCTAssertNil(mock.liveActivities[card.activityId])
        XCTAssertFalse(manager.defaults.bool(forKey: LiveActivityManager.pendingClearKey))
        let sent = mock.devices.count
        await manager.uploadPending()
        XCTAssertEqual(mock.devices.count, sent, "sent once")

        // off and on again while offline: the clear is dropped, and the start token goes back
        mock.offline = true
        await manager.setEnabled(false)
        await manager.setEnabled(true)
        mock.offline = false
        await manager.uploadPending()
        XCTAssertEqual(mock.devices.last?.liveActivityStartToken, hex64)
        XCTAssertNotEqual(mock.devices.last?.clearsLiveActivityStartToken, true)
    }

    func testWakingNowAnswersTheServersWakePrompt() async throws {
        let (_, store) = try await twoBabies()
        let runner = LockScreenActionRunner(store: store)
        _ = runner.run(LullActivityRequest(babyId: mia.id, action: .asleep))
        let sleep = try XCTUnwrap(store.openSleep(ofBaby: mia.id))
        guard case .undoable(_, let ids, _, _) = try XCTUnwrap(runner.run(LullActivityRequest(babyId: mia.id, action: .wakeNow, eventId: sleep.id,
                                                                                             rowId: "m-n2")))
        else { return XCTFail() }
        await store.flush()
        let decision = try XCTUnwrap(store.events(ofBaby: mia.id).first { $0.id == ids.last })
        XCTAssertEqual(decision.text("promptId"), "m-n2:should_wake_by", "the server's parsePromptId point")
        var should = base(.napShouldWake); should.openEventId = sleep.id; should.planRowId = "m-n2"
        let pills = LullActivityPresentation(babyId: mia.id, style: .full, state: should, calendar: cal).pills
        XCTAssertEqual(pills.map(\.request.action), [.tenMore, .wakeNow])
        XCTAssertEqual(pills.map(\.request.point), ["should_wake_by", "should_wake_by"])
    }

    func testACountUpRunsAWholeNight() {
        XCTAssertGreaterThanOrEqual(LullActivityClockText.countUpSpan, LiveActivityProjection.sameNight, "an 18-hour night's sleep never stops ticking")
    }

    // MARK: Deep links

    func testEachLogAndFeedSheetHasItsOwnId() {
        func prefill(_ row: String) -> FeedPrefill {
            FeedPrefill(prediction: FeedPrediction(id: row, method: .bottle, earliest: t(14, 30), likely: t(14, 40), latest: t(15), isDueNow: true,
                                                   at: t(14, 40)),
                        now: t(15), lastMilk: "formula", suggestedSide: nil)
        }
        let sheets: [RootView.Sheet] = [.log, .logEntry(.sleep), .logEntry(.diaper), .logEntry(.feed), .feed,
                                        .predictedFeed(prefill("feed-2")), .predictedFeed(prefill("feed-3")), .asleep, .stir(nil)]
        XCTAssertEqual(Set(sheets.map(\.id)).count, sheets.count, "a Log Actual link replaces whatever Log or Feeding sheet is open")
        XCTAssertEqual(RootView.Sheet.predictedFeed(prefill("feed-2")).id, RootView.Sheet.predictedFeed(prefill("feed-2")).id, "stable")
    }

    func testDeepLinks() async throws {
        let id = mia.id
        XCTAssertEqual(LullDeepLink(url: URL(string: "lull://baby/\(id.uppercased())")!), .baby(id))
        XCTAssertEqual(LullDeepLink(url: URL(string: "lull://baby/\(id)/feed/feed-2")!), .feed(baby: id, rowId: "feed-2"))
        XCTAssertEqual(LullDeepLink(url: LullDeepLink.feed(baby: id, rowId: "feed 2").url), .feed(baby: id, rowId: "feed 2"))
        XCTAssertEqual(LullDeepLink(url: URL(string: "lull://baby/\(id)/sleep")!), .sleep(baby: id))
        XCTAssertEqual(LullDeepLink.sleep(baby: id).url.absoluteString, "lull://baby/\(id)/sleep")
        XCTAssertEqual(LullDeepLink(url: URL(string: "lull://baby/\(id)/feed")!), .feed(baby: id, rowId: nil))
        XCTAssertEqual(LullDeepLink.feed(baby: id, rowId: nil).url.absoluteString, "lull://baby/\(id)/feed")
        XCTAssertNil(LullDeepLink(url: URL(string: "lull://baby/not-a-uuid")!))
        XCTAssertNil(LullDeepLink(url: URL(string: "lull://baby/\(id)/other")!))
        XCTAssertNil(LullDeepLink(url: URL(string: "lull://settings")!))
        XCTAssertNil(LullDeepLink(url: URL(string: "https://lull.family/join/abc")!), "an invite link goes on to the join flow")

        let (_, store) = try await twoBabies()
        let ok = await store.openBaby(id: id.uppercased())
        XCTAssertTrue(ok)
        XCTAssertEqual(store.currentBabyID, id)
        let missing = await store.openBaby(id: "00000000-0000-4000-8000-00000000dead")
        XCTAssertFalse(missing)
        XCTAssertEqual(store.currentBabyID, id)
    }

    // MARK: The local projection

    func input(rows: [PlanRow], events: [EventDTO], now: Date, isNight: Bool = false, nightStartedAt: Date? = nil, planCreated: Date? = nil,
               dreamFeedOn: Bool = true) -> LiveActivityProjection.Input {
        LiveActivityProjection.Input(babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: dreamFeedOn,
                                     plan: PlanDTO(rows: rows, dayStart: t(7), createdAt: planCreated ?? t(7)), events: events, now: now,
                                     isNight: isNight, nightStartedAt: nightStartedAt)
    }
    func project(_ rows: [PlanRow], _ events: [EventDTO] = [], at now: Date, isNight: Bool = false, nightStartedAt: Date? = nil,
                 planCreated: Date? = nil) -> State? {
        LiveActivityProjection.project(input(rows: rows, events: events, now: now, isNight: isNight, nightStartedAt: nightStartedAt, planCreated: planCreated))
    }
    func napRow(_ id: String = "n1", ideal: Date, must: Date?, should: Date? = nil, mustWake: Date? = nil, canWake: Date? = nil,
                kind: String = PlanKind.nap) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: ideal.addingTimeInterval(-600), likely: ideal, latest: ideal.addingTimeInterval(900),
                gradient: Gradient(cueFrom: ideal.addingTimeInterval(-900), idealDown: ideal, mustDownBy: must, canWakeFrom: canWake,
                                   shouldWakeBy: should, mustWakeBy: mustWake))
    }
    func feedRow(_ id: String = "feed-2", likely: Date, latest: Date, method: String? = "bottle", kind: String = PlanKind.feed) -> PlanRow {
        var r = PlanRow(id: id, kind: kind, earliest: likely.addingTimeInterval(-600), likely: likely, latest: latest)
        r.method = method; r.volumeMl = VolumeRange(min: 110, max: 130)
        return r
    }
    func sleep(_ id: String, _ s: Date, _ e: Date? = nil) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func ev(_ type: String, _ at: Date, _ p: [String: JSONValue] = [:]) -> EventDTO { EventDTO(type: type, start: at, end: at, payload: p, updatedAt: at) }

    func testProjectionAlwaysShowsTheBabyName() throws {
        let s = try XCTUnwrap(project([], [sleep("s1", t(13))], at: t(13, 20)))
        XCTAssertTrue(s.showBabyName, "babyCount == 1 still shows the name")
    }

    func testPutDownLeadEscalationAndEnd() throws {
        let nap = napRow(ideal: t(14), must: t(14, 15), should: t(15, 30))
        XCTAssertNil(project([nap], at: t(12, 59)), "not before 60 minutes ahead")
        let soon = try XCTUnwrap(project([nap], at: t(13, 15)))
        XCTAssertEqual(soon.phaseKind, .putDownSoon)
        XCTAssertEqual(soon.windowStartAt, sec(t(13))); XCTAssertEqual(soon.windowEndAt, sec(t(14)))
        XCTAssertEqual(soon.target, .idealDown); XCTAssertEqual(soon.targetTimeAt, sec(t(14)))
        XCTAssertEqual(soon.staleAt, sec(t(16, 15)), "2 hours past down-by (later than the planned end)")
        let ideal = try XCTUnwrap(project([nap], at: t(14, 5)))
        XCTAssertEqual(ideal.phaseKind, .putDownIdeal); XCTAssertEqual(ideal.target, .downBy); XCTAssertEqual(ideal.targetTimeAt, sec(t(14, 15)))
        XCTAssertEqual(ideal.windowStartAt, sec(t(14))); XCTAssertEqual(ideal.windowEndAt, sec(t(14, 15)))
        let over = try XCTUnwrap(project([nap], at: t(14, 20)))
        XCTAssertEqual(over.phaseKind, .putDownOverdue); XCTAssertNil(over.windowEndAt, "unbounded")
        XCTAssertEqual(over.target, .napOverdue); XCTAssertEqual(over.targetTimeAt, sec(t(14)), "counts up from the ideal time")
        XCTAssertNotNil(project([nap], at: t(16, 14)), "kept for 2 hours past down-by")
        XCTAssertNil(project([nap], at: t(16, 15)))

        // no down-by: overdue 15 minutes past the ideal time, and shown 2 hours past it
        let open = napRow("n2", ideal: t(14), must: nil)
        XCTAssertEqual(project([open], at: t(14, 10))?.phaseKind, .putDownIdeal)
        let late = try XCTUnwrap(project([open], at: t(14, 15)))
        XCTAssertEqual(late.phaseKind, .putDownOverdue); XCTAssertEqual(late.target, .napOverdue); XCTAssertEqual(late.targetTimeAt, sec(t(14)))
        XCTAssertNotNil(project([open], at: t(15, 59)))
        XCTAssertNil(project([open], at: t(16)))

        // bedtime: down-by plus 2 hours
        let bed = napRow("bed", ideal: t(19), must: t(19, 15), kind: PlanKind.bedtime)
        let b = try XCTUnwrap(project([bed], at: t(20, 40)))
        XCTAssertEqual(b.isBedtime, true); XCTAssertEqual(b.phaseKind, .putDownOverdue)
        XCTAssertNotNil(project([bed], at: t(21, 14)))
        XCTAssertNil(project([bed], at: t(21, 15)))
        XCTAssertNil(project([bed], at: t(18, 30), isNight: true), "never by night")

        // a sleep had for the row satisfies it
        XCTAssertNil(project([nap], [sleep("s", t(13, 50), t(14, 40))], at: t(14, 50)))
    }

    /// LUL-20: the projection flags the cue zone from `cueFrom` (LUL-79: the words no longer change there; the tint and symbol do).
    func testPutDownSoonFlagsTheCueZoneFromCueFrom() throws {
        let nap = napRow(ideal: t(14), must: t(14, 15), should: t(15, 30))   // cueFrom 13:45
        let pre = try XCTUnwrap(project([nap], at: t(13, 30)))
        XCTAssertEqual(pre.phaseKind, .putDownSoon); XCTAssertEqual(pre.inCueZone, false)
        let atCue = try XCTUnwrap(project([nap], at: t(13, 45)))
        XCTAssertEqual(atCue.phaseKind, .putDownSoon); XCTAssertEqual(atCue.inCueZone, true)
        let bed = napRow("bed", ideal: t(19), must: t(19, 15), kind: PlanKind.bedtime)
        XCTAssertEqual(try XCTUnwrap(project([bed], at: t(18, 30))).inCueZone, false)
        XCTAssertEqual(try XCTUnwrap(project([bed], at: t(18, 50))).inCueZone, true)
        XCTAssertNil(try XCTUnwrap(project([nap], at: t(14, 5))).inCueZone, "only put_down_soon carries the flag")
    }

    func testCueZoneFlagIsOptionalOnTheWire() throws {
        let old = #"{"schemaVersion":1,"babyName":"Theo","babyColorIndex":2,"showBabyName":false,"phase":"put_down_soon"}"#
        let s = try JSONDecoder().decode(State.self, from: Data(old.utf8))
        XCTAssertNil(s.inCueZone)
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Nap in")
    }

    /// LUL-79 (P&D): a label beside a countdown number always says "… in", before and inside the cue zone.
    func testPutDownSoonSaysInEitherSideOfTheCueZone() throws {
        var s = base(.putDownSoon)
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Nap in")
        s.inCueZone = false
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Nap in")
        s.isBedtime = true
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Bedtime in")
        s.inCueZone = true
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Bedtime in")
        s.isBedtime = nil
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Nap in")
    }

    func testVoiceOverNeverSaysInTwice() throws {
        let ideal = t(14)
        var s = base(.putDownSoon)
        s.windowStartAt = sec(t(13)); s.windowEndAt = sec(ideal); s.targetKind = "ideal_down"; s.targetTimeAt = sec(ideal)
        let pre = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(13, 8), calendar: cal)
        XCTAssertEqual(pre.phaseLabel, "Nap in")
        XCTAssertTrue(pre.accessibilityLabel.contains("Nap in 52 minutes"), pre.accessibilityLabel)
        XCTAssertFalse(pre.accessibilityLabel.contains("in in"), pre.accessibilityLabel)
        s.isBedtime = true
        let bed = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(13, 8), calendar: cal)
        XCTAssertTrue(bed.accessibilityLabel.contains("Bedtime in 52 minutes"), bed.accessibilityLabel)
        XCTAssertFalse(bed.accessibilityLabel.contains("in in"), bed.accessibilityLabel)
        s.inCueZone = true
        let cue = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(13, 8), calendar: cal)
        XCTAssertEqual(cue.phaseLabel, "Bedtime in")
        XCTAssertTrue(cue.accessibilityLabel.contains("Bedtime in 52 minutes"), cue.accessibilityLabel)
    }

    func testTenMoreHoldsTheCardBackForTenMinutes() throws {
        let nap = napRow(ideal: t(14), must: t(14, 15), should: t(15, 30))
        let snooze = ev(EventKind.decision, t(14, 6), ["choice": "ten_more", "promptId": "n1:must_down_by"])
        XCTAssertNil(project([nap], [snooze], at: t(14, 10)))
        XCTAssertEqual(project([nap], [snooze], at: t(14, 17))?.phaseKind, .putDownOverdue)
        var deleted = snooze; deleted.deletedAt = t(14, 7)
        XCTAssertEqual(project([nap], [deleted], at: t(14, 10))?.phaseKind, .putDownIdeal, "Undo of the snooze brings it back at once")
    }

    func testPredictedFeedLeadDueEndAndCoverage() throws {
        let feed = feedRow(likely: t(15), latest: t(15, 10))
        let history = (1...3).map { d in ev(EventKind.bottle, t(10).addingTimeInterval(-Double(d) * 86_400), ["takenMl": 120]) }
        XCTAssertNil(project([feed], at: t(14, 29)))
        XCTAssertNil(project([feed], at: t(14, 35))?.feedAmountMl, "LUL-137: < 3 bottles in 7d suppresses volume")
        let up = try XCTUnwrap(project([feed], history, at: t(14, 35)))
        XCTAssertEqual(up.phaseKind, .feedUpcoming); XCTAssertEqual(up.feedAmountMl, 120); XCTAssertEqual(up.feedMethod, "bottle")
        XCTAssertEqual(up.windowStartAt, sec(t(14, 30))); XCTAssertEqual(up.windowEndAt, sec(t(15)))
        XCTAssertEqual(up.staleAt, sec(t(16)), "feedEnd: an hour after it was due (LUL-64)")
        let due = try XCTUnwrap(project([feed], at: t(15, 5)))
        XCTAssertEqual(due.phaseKind, .feedDue); XCTAssertEqual(due.target, .feedNow); XCTAssertNil(due.windowStartAt)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: due, calendar: cal).tint, .sand, "due: amber")
        XCTAssertEqual(project([feed], at: t(15, 14))?.phaseKind, .feedDue)
        let over = try XCTUnwrap(project([feed], at: t(15, 20)))
        XCTAssertEqual(over.phaseKind, .feedOverdue, "15 minutes past due")
        XCTAssertEqual(over.target, .feedNow); XCTAssertEqual(over.targetTimeAt, sec(t(15))); XCTAssertEqual(over.staleAt, sec(t(16)))
        XCTAssertNil(over.windowStartAt); XCTAssertNil(over.windowEndAt)
        XCTAssertNotNil(project([feed], at: t(15, 59)))
        XCTAssertNil(project([feed], at: t(16)), "an hour after it was due: the card ends (LUL-64)")
        // a bottle the plan did not see covers it
        XCTAssertNil(project([feed], [ev(EventKind.bottle, t(14, 50), ["takenMl": 120])], at: t(14, 55)))
        XCTAssertNotNil(project([feed], [ev(EventKind.bottle, t(10), ["takenMl": 120])], at: t(14, 55), planCreated: t(11)), "a feed the plan saw does not")
        // a skipped dream feed, and a dream feed with the switch off
        let dream = feedRow("dream", likely: t(22), latest: t(22, 30), kind: PlanKind.dreamFeed)
        XCTAssertEqual(project([dream], at: t(21, 40))?.isDreamFeed, true)
        XCTAssertNil(project([dream], [ev(EventKind.decision, t(21, 35), FeedPrediction.skipDecision(rowID: "dream"))], at: t(21, 40)))
        XCTAssertNil(LiveActivityProjection.project(input(rows: [dream], events: [], now: t(21, 40), dreamFeedOn: false)))
    }

    /// LUL-64: a feed reminder ends an hour after it was due (`(dueAt ?? likely) + 60 min`), as the server's `feedEndOf`, never 2 hours
    /// past its latest time.
    func testAFeedReminderEndsAnHourAfterItWasDue() throws {
        let feed = feedRow(likely: t(15), latest: t(15, 10))
        let last = try XCTUnwrap(project([feed], at: t(15, 59)))
        XCTAssertEqual(last.phaseKind, .feedOverdue)
        XCTAssertEqual(last.staleAt, sec(t(16)), "likely + 60 min")
        XCTAssertNil(project([feed], at: t(16)), "an hour after it was due: gone (it was 17:10)")
    }

    /// A missed feed the server promoted to "Feed now" keeps its first due time (`dueAt`): its reminder ends an hour after that, not
    /// after its new likely time.
    func testAPromotedFeedEndsFromItsDueAt() throws {
        var feed = feedRow(likely: t(14, 20), latest: t(14, 30))
        feed.dueNow = true; feed.dueAt = t(14)
        let due = try XCTUnwrap(project([feed], at: t(14, 20)))
        XCTAssertEqual(due.phaseKind, .feedOverdue, "14:00 + 15 min has passed and it is due")
        XCTAssertEqual(due.staleAt, sec(t(15)), "dueAt + 60 min")
        XCTAssertNotNil(project([feed], at: t(14, 59)))
        XCTAssertNil(project([feed], at: t(15)), "gone at 15:00, not 15:20")
    }

    /// `dueNow` alone never makes a feed overdue before its time (the late-hour case): overdue at `max(likely, (dueAt ?? likely) + 15)`.
    func testNoOverdueBeforeTheDueTime() throws {
        var feed = feedRow(likely: t(23, 40), latest: t(23, 50))
        feed.dueNow = true
        XCTAssertEqual(project([feed], at: t(23, 30))?.phaseKind, .feedDue, "due (dueNow), not overdue before its time")
        XCTAssertEqual(project([feed], at: t(23, 54))?.phaseKind, .feedDue)
        XCTAssertEqual(project([feed], at: t(23, 55))?.phaseKind, .feedOverdue, "likely + 15 min")
        var promoted = feed
        promoted.dueAt = t(23, 10)
        XCTAssertEqual(project([promoted], at: t(23, 30))?.phaseKind, .feedDue, "dueAt + 15 has passed, but never overdue before likely")
        XCTAssertEqual(project([promoted], at: t(23, 40))?.phaseKind, .feedOverdue)
        XCTAssertEqual(project([promoted], at: t(23, 40))?.staleAt, sec(t(0, 10, day: 12)), "dueAt + 60 min")
    }

    func testAwakeTieBreaks() throws {
        let nap = napRow(ideal: t(15), must: t(15, 15), should: t(16, 30))
        let feed = feedRow(likely: t(14, 50), latest: t(15, 20))
        XCTAssertEqual(project([nap, feed], at: t(14, 25))?.phaseKind, .feedUpcoming, "both upcoming: the earlier")
        XCTAssertEqual(project([nap, feed], at: t(14, 55))?.phaseKind, .feedDue, "due beats upcoming")
        XCTAssertEqual(project([nap, feed], at: t(15, 2))?.phaseKind, .putDownIdeal, "both due: the put-down")
        // logging the feed moves the card to the put-down
        XCTAssertEqual(project([nap, feed], [ev(EventKind.bottle, t(14, 58), ["takenMl": 120])], at: t(15, 2))?.phaseKind, .putDownIdeal)
        XCTAssertEqual(project([nap, feed], [ev(EventKind.bottle, t(14, 52), ["takenMl": 120])], at: t(14, 55))?.phaseKind, .putDownSoon)
    }

    func testNapPhasesInOrderOfPrecedence() throws {
        let row = napRow(ideal: t(13), must: t(13, 15), should: t(14, 30), mustWake: t(15), canWake: t(14))
        let s = sleep("s1", t(13, 2))
        let nap = try XCTUnwrap(project([row], [s], at: t(13, 20)))
        XCTAssertEqual(nap.phaseKind, .nap); XCTAssertEqual(nap.openEventId, "s1"); XCTAssertEqual(nap.planRowId, "n1")
        XCTAssertEqual(nap.windowStartAt, sec(t(13, 2))); XCTAssertEqual(nap.windowEndAt, sec(t(14, 30))); XCTAssertEqual(nap.target, .wakeBy)
        XCTAssertEqual(nap.staleAt, sec(t(13, 2).addingTimeInterval(7 * 3600 + 45 * 60)))
        let soon = try XCTUnwrap(project([row], [s], at: t(14, 5)))
        // LUL-54: the wake lead is 60 minutes, so the bar starts at 1:30 (an hour before the 2:30 ideal wake), not 2:00
        XCTAssertEqual(soon.phaseKind, .napWakeSoon); XCTAssertEqual(soon.windowStartAt, sec(t(13, 30))); XCTAssertEqual(soon.target, .wakeIn)
        let stir = ev(EventKind.stir, t(14, 10), ["level": "stirring", "sleepId": "s1"])
        XCTAssertEqual(project([row], [s, stir], at: t(14, 12))?.phaseKind, .napStirring, "stirring beats wake soon")
        XCTAssertEqual(project([row], [s, stir], at: t(14, 35))?.phaseKind, .napShouldWake, "should wake beats stirring")
        let should = try XCTUnwrap(project([row], [s], at: t(14, 35)))
        XCTAssertEqual(should.windowStartAt, sec(t(14, 30))); XCTAssertEqual(should.windowEndAt, sec(t(15)))
        XCTAssertEqual(project([row], [s, stir], at: t(15, 1))?.phaseKind, .napMustWake)
        // ten more in the wake zone: calm, counting down the snooze
        let ten = ev(EventKind.decision, t(15, 2), ["choice": "ten_more", "sleepId": "s1"])
        let held = try XCTUnwrap(project([row], [s, ten], at: t(15, 5)))
        XCTAssertEqual(held.phaseKind, .nap); XCTAssertEqual(held.target, .snoozed); XCTAssertEqual(held.targetTimeAt, sec(t(15, 12)))
    }

    func testStirringExpiresAfterAnHourAndClearsOnSettledOrAFeed() throws {
        let row = napRow(ideal: t(13), must: t(13, 15), should: t(16))
        let s = sleep("s1", t(13))
        let stir = ev(EventKind.stir, t(13, 10), ["level": "stirring"])
        XCTAssertEqual(project([row], [s, stir], at: t(13, 30))?.phaseKind, .napStirring)
        XCTAssertEqual(project([row], [s, stir], at: t(14, 11))?.phaseKind, .nap, "an hour on: just asleep")
        XCTAssertEqual(project([row], [s, stir, ev(EventKind.settled, t(13, 20))], at: t(13, 30))?.phaseKind, .nap)
        XCTAssertEqual(project([row], [s, stir, ev(EventKind.diaper, t(13, 20), ["kind": "wet"])], at: t(13, 30))?.phaseKind, .nap)
        XCTAssertEqual(project([row], [s, stir, ev(EventKind.decision, t(13, 20), ["choice": "let_sleep"])], at: t(13, 30))?.phaseKind, .napStirring,
                       "a decision does not clear it")
    }

    func testShortNapClampsTheWindowAndACanWakeOnlyRowIsOpenEnded() throws {
        let short = napRow(ideal: t(13, 45), must: t(13, 55), should: t(14, 10))
        let soon = try XCTUnwrap(project([short], [sleep("s1", t(13, 50))], at: t(13, 55)))
        XCTAssertEqual(soon.phaseKind, .napWakeSoon)
        XCTAssertEqual(soon.windowStartAt, sec(t(13, 50)), "never before the nap began")
        let open = napRow(ideal: t(13), must: t(13, 15), canWake: t(14))
        let s = try XCTUnwrap(project([open], [sleep("s1", t(13))], at: t(14, 5)))
        XCTAssertEqual(s.phaseKind, .napWakeOpen); XCTAssertEqual(s.target, .wakeOpen); XCTAssertNil(s.windowEndAt)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal).targetLabel, "Can wake anytime")
    }

    func testTheNightStaysDarkExceptFeedsAndTheMorningWake() throws {
        let bed = napRow("bed", ideal: t(19), must: t(19, 15), should: t(6, 30, day: 12), mustWake: t(7, 0, day: 12), canWake: t(6, 0, day: 12),
                         kind: PlanKind.bedtime)
        let night = sleep("s1", t(19, 5))
        XCTAssertNil(project([bed], [night], at: t(23), isNight: true, nightStartedAt: t(19, 5)), "calm all night")
        let feed = feedRow("feed-n1", likely: t(1, 0, day: 12), latest: t(1, 30, day: 12), method: "breast")
        let up = try XCTUnwrap(project([bed, feed], [night], at: t(0, 35, day: 12), isNight: true, nightStartedAt: t(19, 5)))
        XCTAssertEqual(up.phaseKind, .feedUpcoming); XCTAssertEqual(up.isNight, true); XCTAssertEqual(up.asleepSinceAt, sec(t(19, 5)))

        // a night waking, then a later sleep: the morning still counts down from the bedtime row
        let woke = sleep("s1", t(19, 5), t(3, 0, day: 12)), later = sleep("s2", t(3, 10, day: 12))
        let morning = try XCTUnwrap(project([bed], [woke, later], at: t(6, 5, day: 12), isNight: true, nightStartedAt: t(19, 5)))
        XCTAssertEqual(morning.phaseKind, .nightWakeSoon); XCTAssertEqual(morning.isNight, true); XCTAssertEqual(morning.openEventId, "s2")
        // LUL-54: the morning wake lead is 60 minutes, so the bar starts at 5:30 (an hour before the 6:30 ideal wake), not 6:00
        XCTAssertEqual(morning.windowStartAt, sec(t(5, 30, day: 12))); XCTAssertEqual(morning.windowEndAt, sec(t(6, 30, day: 12)))
        XCTAssertEqual(morning.target, .wakeIn)
        let awake = LullActivityPresentation(babyId: "b", style: .full, state: morning, calendar: cal).pills[1].request
        XCTAssertEqual(awake.action, .awake); XCTAssertTrue(awake.isNight, "Awake is Up for the day")
        XCTAssertEqual(project([bed], [woke, later], at: t(6, 40, day: 12), isNight: true, nightStartedAt: t(19, 5))?.phaseKind, .napShouldWake)

        // a bedtime row with no wake gradient: no 5:00 AM fallback
        let bare = napRow("bed", ideal: t(19), must: t(19, 15), kind: PlanKind.bedtime)
        XCTAssertNil(project([bare], [night], at: t(5, 0, day: 12), isNight: true, nightStartedAt: t(19, 5)))

        // both due: the morning wake beats the feed
        let lateFeed = feedRow("feed-n2", likely: t(6, 20, day: 12), latest: t(6, 50, day: 12))
        XCTAssertEqual(project([bed, lateFeed], [night], at: t(6, 35, day: 12), isNight: true, nightStartedAt: t(19, 5))?.phaseKind, .napShouldWake)
        // both upcoming: the earlier
        XCTAssertEqual(project([bed, lateFeed], [night], at: t(6, 5, day: 12), isNight: true, nightStartedAt: t(19, 5))?.phaseKind, .feedUpcoming)
        // LUL-54: the morning wake now shows from 5:30, before a 6:40 feed's 30-minute lead; once both are upcoming, the earlier (the 6:30 wake) wins
        let dawnFeed = feedRow("feed-n3", likely: t(6, 40, day: 12), latest: t(7, 10, day: 12))
        XCTAssertEqual(project([bed, dawnFeed], [night], at: t(5, 45, day: 12), isNight: true, nightStartedAt: t(19, 5))?.phaseKind, .nightWakeSoon)
        XCTAssertEqual(project([bed, dawnFeed], [night], at: t(6, 15, day: 12), isNight: true, nightStartedAt: t(19, 5))?.phaseKind, .nightWakeSoon)
    }

    func testABreastFeedWinsAndShowsTheSleepUnderIt() throws {
        let night = sleep("s1", t(19, 5))
        var feed = ev(EventKind.breast, t(23, 30), ["sides": ["right"]]); feed.end = nil
        let s = try XCTUnwrap(project([], [night, feed], at: t(23, 40), isNight: true))
        XCTAssertEqual(s.phaseKind, .feedBreast); XCTAssertEqual(s.feedSide, "right"); XCTAssertEqual(s.asleepSinceAt, sec(t(19, 5)))
        XCTAssertEqual(s.isNight, true)
        XCTAssertEqual(s.staleAt, sec(t(23, 30).addingTimeInterval(7 * 3600 + 45 * 60)))
    }

    func testACanWakeRowWithAMustWakeCountsDownToItLikeTheServer() throws {
        let row = napRow(ideal: t(13), must: t(13, 15), mustWake: t(15), canWake: t(14))
        let s = sleep("s1", t(13, 2))
        let open = try XCTUnwrap(project([row], [s], at: t(14, 5)))
        XCTAssertEqual(open.phaseKind, .napWakeOpen)
        XCTAssertEqual(open.windowStartAt, sec(t(14))); XCTAssertEqual(open.windowEndAt, sec(t(15)))
        XCTAssertEqual(open.target, .wakeBy); XCTAssertEqual(open.targetTimeAt, sec(t(15)))
        let stir = ev(EventKind.stir, t(14, 8), ["level": "stirring", "sleepId": "s1"])
        let stirring = try XCTUnwrap(project([row], [s, stir], at: t(14, 10)))
        XCTAssertEqual(stirring.phaseKind, .napStirring); XCTAssertEqual(stirring.target, .wakeBy)
        XCTAssertEqual(stirring.windowStartAt, sec(t(14))); XCTAssertEqual(stirring.windowEndAt, sec(t(15)))
        XCTAssertEqual(project([row], [s], at: t(15, 1))?.phaseKind, .napMustWake)
        // the morning: the same rule on the bedtime row
        let bed = napRow("bed", ideal: t(19), must: t(19, 15), mustWake: t(7, 0, day: 12), canWake: t(6, 0, day: 12), kind: PlanKind.bedtime)
        let morning = try XCTUnwrap(project([bed], [sleep("n", t(19, 5))], at: t(6, 10, day: 12), isNight: true, nightStartedAt: t(19, 5)))
        XCTAssertEqual(morning.phaseKind, .napWakeOpen); XCTAssertEqual(morning.isNight, true)
        XCTAssertEqual(morning.windowStartAt, sec(t(6, 0, day: 12))); XCTAssertEqual(morning.windowEndAt, sec(t(7, 0, day: 12)))
        XCTAssertEqual(morning.target, .wakeBy); XCTAssertEqual(morning.targetTimeAt, sec(t(7, 0, day: 12)))
    }

    func testALateNapRunningIntoTheNightCountsDownToBedtimesMorning() throws {
        let late = napRow("n3", ideal: t(17), must: t(17, 15), should: t(18), mustWake: t(18, 30))
        let bed = napRow("bed", ideal: t(19), must: t(19, 15), should: t(6, 30, day: 12), mustWake: t(7, 0, day: 12), canWake: t(6, 0, day: 12),
                         kind: PlanKind.bedtime)
        XCTAssertEqual(LiveActivityProjection.overnightWakeRow(rows: [late, bed], matched: late, nightStartedAt: t(17, 5))?.id, "bed",
                       "a nap row is never the morning's row")
        XCTAssertEqual(LiveActivityProjection.overnightWakeRow(rows: [late, bed], matched: bed, nightStartedAt: t(19, 5))?.id, "bed")
        let s = try XCTUnwrap(project([late, bed], [sleep("s1", t(17, 5))], at: t(6, 10, day: 12), isNight: true, nightStartedAt: t(17, 5)))
        XCTAssertEqual(s.planRowId, "bed"); XCTAssertEqual(s.phaseKind, .nightWakeSoon)
    }

    // MARK: LUL-54: a 60-minute wake lead, "Wake in", and "Time to wake" counting down to the must-wake

    func testWakeSoonStartsSixtyMinutesBeforeTheIdealWake() throws {
        let row = napRow(ideal: t(13), must: t(13, 15), should: t(14, 30))
        let s = sleep("s1", t(13, 2))
        let soon = try XCTUnwrap(project([row], [s], at: t(13, 35)))
        XCTAssertEqual(soon.phaseKind, .napWakeSoon, "55 minutes before the 2:30 ideal wake")
        XCTAssertEqual(soon.target, .wakeIn); XCTAssertEqual(soon.targetTimeAt, sec(t(14, 30)))
        XCTAssertEqual(soon.windowStartAt, sec(t(13, 30))); XCTAssertEqual(soon.windowEndAt, sec(t(14, 30)))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: soon, now: t(13, 35), calendar: cal).clock, .countDown(to: t(14, 30)))
        XCTAssertEqual(project([row], [s], at: t(13, 25))?.phaseKind, .nap, "65 minutes before: still asleep")
    }

    func testTheMorningWakeLeadIsSixtyMinutes() throws {
        let bed = napRow("bed", ideal: t(19), must: t(19, 15), should: t(7, 0, day: 12), mustWake: t(7, 30, day: 12), kind: PlanKind.bedtime)
        let night = sleep("s1", t(19, 5))
        let morning = try XCTUnwrap(project([bed], [night], at: t(6, 5, day: 12), isNight: true, nightStartedAt: t(19, 5)))
        XCTAssertEqual(morning.phaseKind, .nightWakeSoon); XCTAssertEqual(morning.target, .wakeIn)
        XCTAssertEqual(morning.windowStartAt, sec(t(6, 0, day: 12))); XCTAssertEqual(morning.windowEndAt, sec(t(7, 0, day: 12)))
        XCTAssertNil(project([bed], [night], at: t(5, 55, day: 12), isNight: true, nightStartedAt: t(19, 5)), "more than an hour before: calm")
    }

    func testWakeSoonSaysWakeIn() throws {
        let ideal = t(14, 30)
        var nap = base(.napWakeSoon)
        nap.openEventId = "s1"; nap.planRowId = "nap-2"; nap.startedAt = sec(t(13)); nap.windowStartAt = sec(t(13, 30)); nap.windowEndAt = sec(ideal)
        nap.targetKind = "wake_in"; nap.targetTimeAt = sec(ideal)
        let day = LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(14, 10), calendar: cal)
        XCTAssertEqual(day.phaseLabel, "Wake in")
        XCTAssertEqual(day.clock, .countDown(to: ideal))
        XCTAssertEqual(day.accessibilityLabel, "Theo, Wake in 20 minutes, ideal wake at 2:30 PM, asleep for 1 hour 10 minutes", "never \"Wake in in\"")
        var night = nap; night.phase = LullActivityPhase.nightWakeSoon.rawValue; night.isNight = true
        let morning = LullActivityPresentation(babyId: "b", style: .full, state: night, now: t(14, 10), calendar: cal)
        XCTAssertEqual(morning.phaseLabel, "Wake in")
        XCTAssertEqual(morning.accessibilityLabel, "Theo, Wake in 20 minutes, ideal wake at 2:30 PM, asleep for 1 hour 10 minutes")
    }

    func testTimeToWakeCountsDownToMustWakeBy() throws {
        var s = base(.napShouldWake)
        s.openEventId = "s1"; s.planRowId = "n1"; s.startedAt = sec(t(13))
        s.targetKind = "wake_by"; s.targetTimeAt = sec(t(15)); s.windowStartAt = sec(t(14, 30)); s.windowEndAt = sec(t(15))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(14, 35), calendar: cal)
        XCTAssertEqual(p.phaseLabel, "Time to wake")
        XCTAssertEqual(p.clock, .countDown(to: t(15)), "counts down to the must-wake, not up from the put-down")
        XCTAssertEqual(p.track, .progress(t(14, 30)...t(15)))
        XCTAssertEqual(p.targetLabel, "Wake by 3:00 PM")
        XCTAssertEqual(p.accessibilityLabel, "Theo, Time to wake, 25 minutes left, wake by 3:00 PM, asleep for 1 hour 35 minutes")
        // the projection gives the same state
        let row = napRow(ideal: t(13), must: t(13, 15), should: t(14, 30), mustWake: t(15))
        let projected = try XCTUnwrap(project([row], [sleep("s1", t(13, 2))], at: t(14, 35)))
        XCTAssertEqual(projected.phaseKind, .napShouldWake)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: projected, now: t(14, 35), calendar: cal).clock, .countDown(to: t(15)))
    }

    func testTimeToWakeWithNoMustWakeKeepsCountingUp() throws {
        var s = base(.napShouldWake)
        s.openEventId = "s1"; s.planRowId = "n1"; s.startedAt = sec(t(13))
        s.targetKind = "wake_by"; s.targetTimeAt = sec(t(14, 30))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(14, 35), calendar: cal).clock, .countUp(from: t(13)),
                       "no must-wake (no window end): how long it has slept")
        // the projection: no must-wake, so no window
        let noMust = napRow(ideal: t(13), must: t(13, 15), should: t(14, 30))
        let projected = try XCTUnwrap(project([noMust], [sleep("s1", t(13, 2))], at: t(14, 35)))
        XCTAssertEqual(projected.phaseKind, .napShouldWake); XCTAssertNil(projected.windowEndAt)
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: projected, now: t(14, 35), calendar: cal).clock, .countUp(from: t(13, 2)))
        // asleep or stirring with a "wake by" bar still count up from the put-down
        var nap = base(.nap)
        nap.startedAt = sec(t(13)); nap.targetKind = "wake_by"; nap.targetTimeAt = sec(t(16)); nap.windowStartAt = sec(t(13)); nap.windowEndAt = sec(t(16))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(13, 20), calendar: cal).clock, .countUp(from: t(13)))
        var stirring = nap; stirring.phase = LullActivityPhase.napStirring.rawValue
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: stirring, now: t(13, 20), calendar: cal).clock, .countUp(from: t(13)))
    }

    func testNapWakeOpenWithAMustWakeCountsDown() throws {
        var s = base(.napWakeOpen)
        s.openEventId = "s1"; s.planRowId = "n1"; s.startedAt = sec(t(13))
        s.targetKind = "wake_by"; s.targetTimeAt = sec(t(15)); s.windowStartAt = sec(t(14)); s.windowEndAt = sec(t(15))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(14, 5), calendar: cal)
        XCTAssertEqual(p.clock, .countDown(to: t(15)))
        XCTAssertEqual(p.track, .progress(t(14)...t(15)))
        XCTAssertEqual(p.phaseLabel, "Can wake")
        // E&R review: VoiceOver by phase, never "Can wake in 55 minutes"
        XCTAssertEqual(p.accessibilityLabel, "Theo, Can wake, 55 minutes left, wake by 3:00 PM, asleep for 1 hour 5 minutes")
        // an open wake with no must-wake still counts up
        var open = base(.napWakeOpen); open.startedAt = sec(t(13)); open.targetKind = "wake_open"; open.targetTimeAt = sec(t(14))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: open, now: t(14, 5), calendar: cal).clock, .countUp(from: t(13)))
    }

    // MARK: LUL-54: keepingShownWindow (the server-pushed window start wins when the card is otherwise the same)

    /// A "wake in" card with the phone's 60-minute lead, and the same card as a 30-minute server pushed it.
    func wakeInCards() -> (local: State, shown: State) {
        var local = base(.napWakeSoon)
        local.openEventId = "s1"; local.planRowId = "n1"; local.startedAt = sec(t(13))
        local.targetKind = "wake_in"; local.targetTimeAt = sec(t(14, 30)); local.windowStartAt = sec(t(13, 30)); local.windowEndAt = sec(t(14, 30))
        var shown = local; shown.windowStartAt = sec(t(14))
        return (local, shown)
    }

    func testKeepingShownWindowKeepsTheShownStartWhenEverythingMatches() {
        let (local, shown) = wakeInCards()
        let kept = LiveActivityProjection.keepingShownWindow(local, shown: shown)
        XCTAssertEqual(kept.windowStartAt, sec(t(14)), "the card keeps the start it shows")
        var expected = local; expected.windowStartAt = sec(t(14))
        XCTAssertEqual(kept, expected, "nothing else is taken from the shown card")
    }

    func testKeepingShownWindowTakesTheLocalStateOnAnyMismatch() {
        let (local, shown) = wakeInCards()
        var phase = shown; phase.phase = LullActivityPhase.nap.rawValue
        var event = shown; event.openEventId = "s2"
        var row = shown; row.planRowId = "n2"
        var target = shown; target.targetTimeAt = sec(t(14, 45))
        var noStart = shown; noStart.windowStartAt = nil
        // a stirring nap entering the lead: same phase and time, but "wake by" (bar from the put-down) turns "wake in" (bar from the lead)
        var kind = shown; kind.targetKind = "wake_by"; kind.windowStartAt = sec(t(13))
        var started = shown; started.startedAt = sec(t(12, 50))
        for (name, other) in [("phase", phase), ("openEventId", event), ("planRowId", row), ("targetTimeAt", target), ("no shown start", noStart),
                              ("targetKind", kind), ("startedAt", started)] {
            XCTAssertEqual(LiveActivityProjection.keepingShownWindow(local, shown: other), local, name)
        }
    }

    /// E&R review: a nap whose start is edited (a short nap clamps its bar to the put-down) takes the new start, not the bar it showed.
    func testKeepingShownWindowTakesTheLocalStateWhenTheNapStartIsEdited() throws {
        let row = napRow(ideal: t(13, 45), must: t(13, 55), should: t(14, 10))
        let before = try XCTUnwrap(project([row], [sleep("s1", t(13, 50))], at: t(13, 58)))
        let edited = try XCTUnwrap(project([row], [sleep("s1", t(13, 40))], at: t(13, 58)))
        XCTAssertEqual(before.phaseKind, .napWakeSoon); XCTAssertEqual(edited.phaseKind, .napWakeSoon)
        XCTAssertEqual(before.windowStartAt, sec(t(13, 50))); XCTAssertEqual(edited.windowStartAt, sec(t(13, 40)))
        let kept = LiveActivityProjection.keepingShownWindow(edited, shown: before)
        XCTAssertEqual(kept, edited)
        XCTAssertEqual(kept.windowStartAt, sec(t(13, 40)), "the bar starts at the edited put-down")
    }

    func testKeepingShownWindowTakesTheLocalStateWhenNothingIsShown() {
        let (local, _) = wakeInCards()
        XCTAssertEqual(LiveActivityProjection.keepingShownWindow(local, shown: nil), local)
    }

    /// Before #306 the server's wake lead is 30 minutes: its push starts the bar at ideal − 30 m while the phone projects ideal − 60 m. The
    /// card keeps the pushed start, so a reconcile sends no update (no bar jump, no push loop).
    func testAThirtyMinuteServerLeadIsKeptWithNoFlicker() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        mock.baby = theo
        clockNow = t(14, 10)   // 20 minutes before the 2:30 ideal wake
        mock.usePlan(PlanDTO(rows: [napRow(ideal: t(13), must: t(13, 15), should: t(14, 30), mustWake: t(15))], dayStart: t(7), createdAt: t(7)))
        let nap = EventDTO(type: EventKind.sleep, start: t(13, 2), payload: ["location": "crib"], updatedAt: t(13, 2))
        _ = try await BabyScope.$current.withValue(theo.id) { try await mock.pushEvents([nap]) }
        let store = try makeStore(mock)
        await store.refresh()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        let local = try XCTUnwrap(manager.projectedState(forBaby: theo.id))
        XCTAssertEqual(local.phaseKind, .napWakeSoon); XCTAssertEqual(local.target, .wakeIn)
        XCTAssertEqual(local.windowStartAt, sec(t(13, 30)), "the phone's 60-minute lead")

        var pushed = local; pushed.windowStartAt = sec(t(14))   // the server's nap_wake_soon, 30 minutes before
        let card = FakeHandle(babyId: theo.id, state: pushed, host: host)
        host.handles = [card]
        await manager.settle(theo.id)
        XCTAssertTrue(card.updates.isEmpty, "same phase and target: no update")
        XCTAssertEqual(card.state.windowStartAt, sec(t(14)), "the card keeps ideal − 30 m")

        // a real change (the should-wake time) still goes out, with the phone's own window
        clockNow = t(14, 35)
        await manager.settle(theo.id)
        XCTAssertEqual(card.updates.count, 1)
        XCTAssertEqual(card.state.phaseKind, .napShouldWake)
        XCTAssertEqual(card.state.windowStartAt, sec(t(14, 30))); XCTAssertEqual(card.state.windowEndAt, sec(t(15)))
    }

    #if DEBUG
    /// LUL-84: a card ActivityKit refuses is still no error for the parent, but a debug build keeps why, for the UI tests' readout;
    /// the next card that starts clears it.
    func testARefusedCardIsRecordedForTheUITestsAndTheNextOneClearsIt() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        mock.baby = theo
        clockNow = t(14, 10)   // a nap since 1:02: a card to show
        mock.usePlan(PlanDTO(rows: [napRow(ideal: t(13), must: t(13, 15), should: t(14, 30), mustWake: t(15))], dayStart: t(7), createdAt: t(7)))
        let nap = EventDTO(type: EventKind.sleep, start: t(13, 2), payload: ["location": "crib"], updatedAt: t(13, 2))
        _ = try await BabyScope.$current.withValue(theo.id) { try await mock.pushEvents([nap]) }
        let store = try makeStore(mock)
        await store.refresh()
        let host = FakeHost()
        let manager = makeManager(store, mock, host: host)
        XCTAssertNotNil(manager.projectedState(forBaby: theo.id), "a nap: a card to show")
        struct Refused: Error, CustomStringConvertible { var description: String { "unsupportedTarget" } }
        host.requestError = Refused()
        await manager.settle(theo.id)
        XCTAssertTrue(host.handles.isEmpty, "no card")
        XCTAssertEqual(manager.lastRequestError, "unsupportedTarget")
        XCTAssertTrue(manager.testReadout.hasSuffix("error=unsupportedTarget"), manager.testReadout)
        host.requestError = nil
        await manager.settle(theo.id)
        XCTAssertEqual(host.handles.count, 1, "the card starts")
        XCTAssertNil(manager.lastRequestError)
        XCTAssertTrue(manager.testReadout.hasPrefix("running=1 phases=nap"), manager.testReadout)
    }
    #endif

    // MARK: The Lock Screen header (TF31)

    /// The card's height, laid out at the Lock Screen's width.
    func cardHeight(_ card: LullLockScreenCard, size: DynamicTypeSize = .large) -> CGFloat {
        let host = UIHostingController(rootView: card.frame(width: 370).environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: 370, height: 2000)).height
    }

    /// TF30 dogfood: the name and "Nap soon" sat on the 28 pt timer's baseline, pushed down under a tall phantom top margin. Centred on the
    /// timer, the header is as tall as its tallest side, and every variant is shorter (or, with nothing to push down, the same).
    func testTheLockScreenHeaderCentresTheNameAndPhaseOnTheTimer() throws {
        XCTAssertEqual(LullLockScreenCard.headerAlignment, .center)
        XCTAssertEqual(LullLockScreenCard(p: LullActivityPresentation(babyId: "b", style: .full, state: base())).headerAlignment, .center, "the default")
        let (babyId, states) = try fixture()
        func presentation(_ name: String, _ edit: (inout State) -> Void = { _ in }) throws -> LullActivityPresentation {
            var s = Self.shifted(try decode(try XCTUnwrap(states[name], name)), to: Date())
            edit(&s)
            return LullActivityPresentation(babyId: babyId, style: .full, state: s, calendar: .current)
        }
        var paused = try presentation("feed_breast_overlap_night") { $0.localFeedPausedSec = 754; $0.asleepSinceAt = nil }
        XCTAssertEqual(paused.badge, "Paused")
        let shorter: [(String, LullActivityPresentation)] = [
            ("put_down_soon", try presentation("put_down_soon")),
            ("put_down_overdue", try presentation("put_down_overdue")),
            ("multi-baby", try presentation("put_down_soon") { $0.showBabyName = true; $0.babyName = "Mia"; $0.babyColorIndex = 1 }),
            ("paused", paused),
        ]
        for (name, p) in shorter {
            XCTAssertNotNil(p.babyName, name)
            let centred = cardHeight(LullLockScreenCard(p: p)), baseline = cardHeight(LullLockScreenCard(p: p, headerAlignment: .firstTextBaseline))
            XCTAssertGreaterThan(centred, 0, name)
            XCTAssertLessThan(centred, baseline - 4, "\(name): no phantom margin over the name (\(centred) vs \(baseline))")
        }
        // no name: the phase alone, centred beside the timer, never taller
        paused.babyName = nil
        XCTAssertLessThanOrEqual(cardHeight(LullLockScreenCard(p: paused)), cardHeight(LullLockScreenCard(p: paused, headerAlignment: .firstTextBaseline)) + 0.5)
        // through xxxLarge the row stays side by side and centred; at the accessibility sizes it stacks (no alignment to shift)
        let soon = try presentation("put_down_soon")
        for size in [DynamicTypeSize.xSmall, .large, .xxxLarge] {
            XCTAssertLessThan(cardHeight(LullLockScreenCard(p: soon), size: size),
                              cardHeight(LullLockScreenCard(p: soon, headerAlignment: .firstTextBaseline), size: size), "\(size)")
        }
        for size in [DynamicTypeSize.accessibility2, .accessibility5] {
            let h = cardHeight(LullLockScreenCard(p: soon), size: size)
            XCTAssertGreaterThan(h, cardHeight(LullLockScreenCard(p: soon)), "\(size): stacked and taller, never cut")
            XCTAssertEqual(h, cardHeight(LullLockScreenCard(p: soon, headerAlignment: .firstTextBaseline), size: size), accuracy: 0.5, "\(size)")
        }
    }

    /// `LULL_LA_SHOTS`: the TF31 Lock Screen card (Nap soon and Overdue) for review, drawn in a window like the other review cards.
    func testRenderTheLockScreenHeaderForReview() async throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_LA_SHOTS"] else { throw XCTSkip("LULL_LA_SHOTS is not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let (babyId, states) = try fixture()
        let ps = try ["put_down_soon", "put_down_overdue"].map { name in
            LullActivityPresentation(babyId: babyId, style: .full, state: Self.shifted(try decode(try XCTUnwrap(states[name])), to: Date()), calendar: .current)
        }
        let sheet = VStack(spacing: 16) {
            ForEach(Array(ps.enumerated()), id: \.offset) { _, p in
                LullLockScreenCard(p: p).frame(width: 370).background(LullPalette.bg).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
        .padding(16).frame(width: 402).background(Color.black)
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map { UIWindow(windowScene: $0) })
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        try await snapshot(sheet, in: window, width: 402, to: "\(dir)/tf31-live-activity-lockscreen.png")
        window.isHidden = true
    }

    // MARK: The Apple Watch Smart Stack (TF31 round 2)

    /// A view drawn in a window (live timers and bars render there), at `scale`.
    func renderInWindow(_ view: some View, width: CGFloat, scale: CGFloat = 2) async throws -> UIImage {
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map { UIWindow(windowScene: $0) })
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: AnyView(view))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        host.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let format = UIGraphicsImageRendererFormat(); format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
    }

    /// Bright pixels (any channel over 140 on the black card) in the part of the image from `from` to `to` (fractions of its width).
    func brightPixels(_ image: UIImage, from: CGFloat, to: CGFloat) throws -> Int {
        let cg = try XCTUnwrap(image.cgImage)
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for y in 0..<h { for x in Int(CGFloat(w) * from)..<Int(CGFloat(w) * to) {
            let i = (y * w + x) * 4
            if max(data[i], data[i + 1], data[i + 2]) > 140 { n += 1 }
        } }
        return n
    }

    func watchPresentations() throws -> [(String, LullActivityPresentation)] {
        let (babyId, states) = try fixture()
        func p(_ name: String, _ edit: (inout State) -> Void = { _ in }) throws -> LullActivityPresentation {
            var s = Self.shifted(try decode(try XCTUnwrap(states[name], name)), to: Date())
            edit(&s)
            return LullActivityPresentation(babyId: babyId, style: .compact, state: s, calendar: .current)
        }
        var noName = try p("put_down_soon"); noName.babyName = nil
        return [("normal", try p("put_down_soon")), ("overdue", try p("put_down_overdue")),
                ("paused", try p("feed_breast_overlap_night") { $0.localFeedPausedSec = 754; $0.asleepSinceAt = nil }),
                ("no-name", noName)]
    }

    /// TF30 dogfood: the Smart Stack card stacked four lines down its left side with a 22 pt timer, the right half empty, and no "Paused". Now the
    /// context is on the left (the baby, the phase, then "Paused" or the target) and a bold 26 pt timer on the right half, on 41, 45/46 and 49 mm.
    func testTheWatchCardPutsABoldTimerOnTheRightHalfBesideItsContext() async throws {
        XCTAssertEqual(LullWatchCard.timerSize, 26); XCTAssertEqual(LullWatchCard.timerWeight, .bold)
        let ps = try watchPresentations()
        XCTAssertEqual(LullWatchCard.subline(ps[2].1), "Paused", "a paused feed says so")
        XCTAssertEqual(LullWatchCard.subline(ps[0].1), ps[0].1.targetLabel, "else the one target")
        XCTAssertNotNil(ps[0].1.targetLabel)
        XCTAssertEqual(ps[1].1.tint, .overdue, "overdue: the warm amber timer")
        for width in LullWatchCard.smartStackWidths {
            for (name, p) in ps {
                let image = try await renderInWindow(LullWatchCard(p: p).frame(width: width).background(Color.black), width: width)
                XCTAssertEqual(image.size.width, width, accuracy: 0.5, "\(name) \(width)")
                // beside the timer: at most four short lines (a two-line phase), well under the old stack of four rows (99.5 pt)
                XCTAssertLessThan(image.size.height, 90, "\(name) \(width): beside the timer, not stacked under it (\(image.size.height))")
                let right = try brightPixels(image, from: 0.55, to: 0.97)
                XCTAssertGreaterThan(right, 400, "\(name) \(width): the timer fills the right half (\(right) bright pixels)")
                // two equal halves: nothing of the timer crosses into the left half's context
                let left = try brightPixels(image, from: 0.06, to: 0.48), all = try brightPixels(image, from: 0, to: 1)
                XCTAssertGreaterThan(left, 0, "\(name) \(width): the context on the left")
                XCTAssertLessThan(Double(right), Double(all), "\(name) \(width)")
            }
        }
        XCTAssertEqual(LullWatchCard.smartStackWidths, [152, 170, 188])
        // the Undo hold keeps its full-width message
        var undo = ps[0].1
        undo.undo = UndoBanner(token: "t", label: "Awake logged", actionKind: "awake", targetEventIds: [], expiresAt: 0)
        let held = try await renderInWindow(LullWatchCard(p: undo).frame(width: 152).background(Color.black), width: 152)
        XCTAssertGreaterThan(try brightPixels(held, from: 0.03, to: 0.5), 0)
    }

    /// Every phase the cards can show (`LullActivityPresentation.phaseLabel`). LUL-54: "Wake soon" is now "Wake in". LUL-79: "Next nap in",
    /// "Nap soon" and "Feed soon" are "Nap in" and "Feed in"; the "… soon" forms stay only where no number shows.
    static let allPhaseLabels = ["Asleep", "Stirring", "Wake in","Can wake", "Time to wake", "Wake now", "Nap in", "Bedtime in", "Nap soon", "Bedtime soon", "Nap now",
                                 "Bedtime now", "Nap overdue", "Bedtime overdue", "Feed in", "Dream feed in", "Feed soon", "Dream feed soon", "Feed now", "Dream feed now",
                                 "Feed overdue", "Dream feed overdue", "Feeding", "Feeding · Left", "Feeding · Right"]

    /// A text's natural one-line width in the Watch card's phase font.
    func phaseWidth(_ t: String, font: Font = LullWatchCard.phaseFont) -> CGFloat {
        UIHostingController(rootView: Text(t).font(font).fixedSize()).sizeThatFits(in: CGSize(width: 2000, height: 200)).width
    }

    /// The narrowest a text can be set: on one line, or (with two lines) at the best break between two words, as the Watch card sets it.
    func narrowest(_ text: String, font: Font, lines: Int) -> CGFloat {
        let words = LullWatchCard.phaseText(text).split(separator: " ").map(String.init)
        var best = phaseWidth(text, font: font)
        if lines >= 2 {
            for k in 1..<max(1, words.count) {
                best = min(best, [words[..<k].joined(separator: " "), words[k...].joined(separator: " ")].map { phaseWidth($0, font: font) }.max() ?? best)
            }
        }
        return best
    }

    /// TF31 round 2 follow-up: on 41 and 45 mm "Nap ov…" and "Feeding…" were cut short. Every phase label fits its half of the card with no
    /// ellipsis: on one line, or wrapped at a space onto the lines it may use, at no less than its smallest scale, on 41, 45/46 and 49 mm.
    func testEveryWatchPhaseLabelFitsItsHalfWithNoEllipsis() throws {
        XCTAssertEqual(Set(Self.allPhaseLabels).count, Self.allPhaseLabels.count)
        for width in LullWatchCard.smartStackWidths {
            let room = LullWatchCard.columnWidth(cardWidth: width) - (LullWatchCard.showsPhaseIcon ? LullWatchCard.phaseIconAllowance : 0)
            for label in Self.allPhaseLabels {
                let words = LullWatchCard.phaseText(label).split(separator: " ").map(String.init)
                // the narrowest way to set it: one line, or (allowed two lines) the best break between two words
                var best = phaseWidth(label)
                if LullWatchCard.phaseLineLimit >= 2 {
                    for k in 1..<max(1, words.count) {
                        let lines = [words[..<k].joined(separator: " "), words[k...].joined(separator: " ")]
                        best = min(best, lines.map { phaseWidth($0) }.max() ?? best)
                    }
                }
                XCTAssertLessThanOrEqual(best * LullWatchCard.phaseMinScale, room,
                                         "\(Int(width)) pt: \"\(label)\" needs \(best) pt at full size, \(room) pt of room")
            }
        }
        // "Feeding · Left" breaks after its dot, never before it
        XCTAssertEqual(LullWatchCard.phaseText("Feeding · Left").split(separator: " ").map(String.init), ["Feeding\u{00A0}·", "Left"])
        XCTAssertEqual(LullWatchCard.phaseText("Nap overdue"), "Nap overdue")
        // one line first, a step smaller at a time, before it wraps
        let steps = LullWatchFitText.scales(down: 0.7)
        XCTAssertEqual(steps.count, 4)
        for (got, want) in zip(steps, [1, 0.9, 0.8, 0.7] as [CGFloat]) { XCTAssertEqual(got, want, accuracy: 1e-9) }
        XCTAssertEqual(LullWatchFitText.scales(down: 0.6).count, 5)
        // a feed's target drops the name the phase already says, keeping the amount and the time
        var bottle = try watchPresentations()[0].1
        bottle.targetLabel = "Bottle ~120 ml · was due 12:57"
        XCTAssertEqual(LullWatchCard.subline(bottle), "~120 ml · was due 12:57")
        bottle.targetLabel = "Breast feed · due 12:57"
        XCTAssertEqual(LullWatchCard.subline(bottle), "Breast feed · due 12:57")
        bottle.targetLabel = "Ideal 1:20"
        XCTAssertEqual(LullWatchCard.subline(bottle), "Ideal 1:20")
        // and the third line of every fixture phase fits on one line too
        let (babyId, states) = try fixture()
        var sublines = Set(["Paused"])
        for (_, raw) in states {
            guard let st = try? decode(raw) else { continue }
            var dream = st; dream.isDreamFeed = true
            // fixed moments (never Date()): 12:58 PM is the widest "12:5x" time in the full style, 10:58 the widest two-digit-hour AM
            for s in [st, dream] {
                for (h, m) in [(12, 58), (10, 58), (1, 20)] {
                    for style in [LullActivityPresentation.TimeStyle.full, .compact] {
                        let at = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))!
                        if let sub = LullWatchCard.subline(LullActivityPresentation(babyId: babyId, style: style, state: Self.shifted(s, to: at), now: at, calendar: cal)) { sublines.insert(sub) }
                    }
                }
            }
        }
        XCTAssertGreaterThan(sublines.count, 4)
        for width in LullWatchCard.smartStackWidths {
            for sub in sublines {
                let w = narrowest(sub, font: LullWatchCard.sublineFont, lines: LullWatchCard.sublineLineLimit)
                XCTAssertLessThanOrEqual(w * LullWatchCard.sublineMinScale, LullWatchCard.columnWidth(cardWidth: width), "\(Int(width)) pt: \"\(sub)\" (\(w) pt)")
            }
        }
        // and the timer keeps its 26 pt bold half
        XCTAssertEqual(LullWatchCard.timerSize, 26)
        XCTAssertGreaterThanOrEqual(LullWatchCard.columnWidth(cardWidth: 152), 60)
    }

    /// `LULL_LA_SHOTS`: the Smart Stack card at 152, 170 and 188 pt in its normal, overdue and paused states, one sheet.
    func testRenderTheWatchCardsForReview() async throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_LA_SHOTS"] else { throw XCTSkip("LULL_LA_SHOTS is not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var ps = try watchPresentations().filter { $0.0 != "no-name" }
        // the longest phase: "Dream feed overdue"
        let (babyId, states) = try fixture()
        var dream = Self.shifted(try decode(try XCTUnwrap(states["feed_overdue"])), to: Date()); dream.isDreamFeed = true
        ps.insert(("dream-overdue", LullActivityPresentation(babyId: babyId, style: .compact, state: dream, calendar: .current)), at: 2)
        // LUL-54 (P&D): "Wake in" counting down an hour ahead, and "Time to wake" counting down to the must-wake
        for name in ["nap_wake_soon", "nap_should_wake"] {
            let s = Self.shifted(try decode(try XCTUnwrap(states[name], name)), to: Date())
            ps.append((name, LullActivityPresentation(babyId: babyId, style: .compact, state: s, calendar: .current)))
        }
        // LUL-54 (P&D option B): "Time to wake" at the start of its should → must bar and near its end (the bar fills as the Lock Screen's)
        let shouldWake = try decode(try XCTUnwrap(states["nap_should_wake"]))
        for (name, at) in [("time-to-wake-start", 0.03), ("time-to-wake-end", 0.95)] {
            ps.append((name, LullActivityPresentation(babyId: babyId, style: .compact, state: Self.shifted(shouldWake, to: Date(), at: at), calendar: .current)))
        }
        let sheet = HStack(alignment: .top, spacing: 14) {
            ForEach(LullWatchCard.smartStackWidths, id: \.self) { w in
                VStack(spacing: 10) {
                    Text("\(Int(w)) pt").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                    ForEach(Array(ps.enumerated()), id: \.offset) { _, e in
                        LullWatchCard(p: e.1).frame(width: w).background(Color(white: 0.12)).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
            }
        }
        .padding(16).background(Color.black)
        let image = try await renderInWindow(sheet, width: 152 + 170 + 188 + 2 * 14 + 32, scale: 3)
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent("tf31-watch-smart-stack.png"))
    }

    // MARK: The Dynamic Island's compact and minimal faces (LUL-57)

    /// The width a view takes when it is offered all it wants.
    func fittedWidth(_ view: some View) -> CGFloat {
        UIHostingController(rootView: AnyView(view)).sizeThatFits(in: CGSize(width: 2000, height: 200)).width
    }

    /// The Island's faces as a parent would see them now: under an hour, an hour or more, nursing, and a family of two.
    func islandFaces(now: Date = Date()) throws -> [(String, LullActivityPresentation)] {
        let (babyId, states) = try fixture()
        var soon = base(.napWakeSoon)
        soon.startedAt = sec(now.addingTimeInterval(-3600)); soon.targetKind = LullActivityTargetKind.wakeIn.rawValue
        soon.targetTimeAt = sec(now.addingTimeInterval(45 * 60)); soon.windowStartAt = sec(now.addingTimeInterval(-15 * 60)); soon.windowEndAt = soon.targetTimeAt
        var long = base(.nap)
        long.startedAt = sec(now.addingTimeInterval(-(2 * 3600 + 14 * 60)))
        let nursing = Self.shifted(try decode(try XCTUnwrap(states["feed_breast_overlap_night"])), to: now)
        let family = Self.shifted(try decode(try XCTUnwrap(states["nap_stirring"])), to: now)
        return [("under-60m", soon), ("60m-plus", long), ("nursing", nursing), ("multi-baby", family)].map {
            ($0.0, LullActivityPresentation(babyId: babyId, style: .full, state: $0.1, now: now, calendar: .current))
        }
    }

    /// The compact Island read "🌅 ◐2:...": the baby's dot was always drawn (`babyName` is always set), cut in half beside the icon. Now the dot
    /// shows only for a family of two or more, over the ring's corner, so the leading face is the ring's width either way.
    func testTheIslandShowsTheBabyOnlyForTwoBabiesOrMore() throws {
        var s = base(.napWakeSoon)
        s.startedAt = sec(Date().addingTimeInterval(-3600)); s.windowStartAt = sec(Date().addingTimeInterval(-600))
        s.windowEndAt = sec(Date().addingTimeInterval(1800))
        XCTAssertNil(s.isMultiBaby)
        let single = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal)
        XCTAssertFalse(single.isMultiBaby, "no key: one baby")
        XCTAssertNotNil(single.babyName, "the name is always set, so it cannot be the test for the dot")
        s.isMultiBaby = true
        let family = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal)
        XCTAssertTrue(family.isMultiBaby)
        s.isMultiBaby = false
        XCTAssertFalse(LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal).isMultiBaby)

        let w1 = fittedWidth(LullIslandCompactLeading(p: single)), w2 = fittedWidth(LullIslandCompactLeading(p: family))
        XCTAssertGreaterThan(w1, 0)
        XCTAssertLessThanOrEqual(w1, 24, "the ring alone, about 22 pt (\(w1))")
        XCTAssertEqual(w1, w2, accuracy: 0.5, "the baby's dot sits over the ring: no extra width")
        XCTAssertLessThanOrEqual(fittedWidth(LullIslandMinimal(p: single)), 24)
        XCTAssertLessThanOrEqual(fittedWidth(LullIslandMinimal(p: family)), 24, "the initial goes inside the ring")
    }

    /// The count-up reserved room for "18:00:00" in a fixed 56 pt, so the timer was cut off. Now it follows the timer's own rule ("45:12"
    /// under an hour, "2:14:05" over), at 13 pt rounded, with a digit-class placeholder ("00:00" under 1 h, "0:00:00" at 1 h+, LUL-152)
    /// so under-hour timers stay centered without jitter and 1 h+ timers still fit the compact trailing slot (<= 52 pt).
    func testTheIslandTimerIsPinnedToItsWidestCaseAndFits() throws {
        let faces = try islandFaces()
        let soon = try XCTUnwrap(faces.first { $0.0 == "under-60m" }?.1), long = try XCTUnwrap(faces.first { $0.0 == "60m-plus" }?.1)
        guard case .countDown = soon.islandTimer else { return XCTFail("a countdown: \(soon.islandTimer)") }
        guard case .countUp = long.islandTimer else { return XCTFail("a count-up: \(long.islandTimer)") }
        let shortPin = fittedWidth(Text(LullIslandTimerText.shortPlaceholder).font(LullIslandTimerText.font).monospacedDigit().lineLimit(1))
        let pin = fittedWidth(Text(LullIslandTimerText.widest).font(LullIslandTimerText.font).monospacedDigit().lineLimit(1))
        XCTAssertLessThan(shortPin, pin, "\"00:00\" is strictly narrower than \"0:00:00\"")
        XCTAssertLessThanOrEqual(pin, 52, "the widest case fits the compact trailing slot (\(pin))")
        let w45 = fittedWidth(LullIslandCompactTrailing(p: soon)), w2h = fittedWidth(LullIslandCompactTrailing(p: long))
        XCTAssertEqual(w45, shortPin, accuracy: 0.5, "45:00 countdown matches the \"00:00\" placeholder width")
        XCTAssertEqual(w2h, pin, accuracy: 0.5, "2:14:05 count-up matches the \"0:00:00\" placeholder width")
        XCTAssertLessThan(w45, w2h, "under-an-hour countdown is strictly narrower than 1 h+")
        var fiveMin = base(.napWakeSoon)
        fiveMin.targetKind = LullActivityTargetKind.wakeIn.rawValue
        fiveMin.targetTimeAt = sec(Date().addingTimeInterval(5 * 60))
        let w5 = fittedWidth(LullIslandCompactTrailing(p: LullActivityPresentation(babyId: "b", style: .full, state: fiveMin, calendar: cal)))
        XCTAssertEqual(w5, shortPin, accuracy: 0.5, "5:00 countdown matches the \"00:00\" width")
        XCTAssertEqual(w5, w45, accuracy: 0.5, "5:00 and 45:00 share the exact \"00:00\" width: no jitter under an hour")
        var fresh = base(.nap); fresh.startedAt = sec(Date().addingTimeInterval(-5 * 60))
        let freshPres = LullActivityPresentation(babyId: "b", style: .full, state: fresh, calendar: cal)
        XCTAssertEqual(LullIslandTimerText.placeholder(for: freshPres.islandTimer), LullIslandTimerText.shortPlaceholder)
        let wFresh = fittedWidth(LullIslandCompactTrailing(p: freshPres))
        XCTAssertGreaterThanOrEqual(wFresh, shortPin - 0.5)
        XCTAssertLessThanOrEqual(wFresh, pin + 1)
        XCTAssertLessThanOrEqual(wFresh, 52)
        XCTAssertGreaterThanOrEqual(LullIslandTimerText.countUpSpan, LiveActivityProjection.activeStale,
                                    "the count-up's cap is never reached before the card goes stale")
        XCTAssertLessThan(LullIslandTimerText.countUpSpan, 10 * 3600, "under ten hours, so it never reserves more than \"0:00:00\"")
        for (name, p) in faces {
            let w = fittedWidth(LullIslandCompactTrailing(p: p))
            if case .countDown = p.islandTimer {
                XCTAssertEqual(w, shortPin, accuracy: 1, "\(name): pinned to \"00:00\" (\(w) vs \(shortPin))")
            } else if name == "60m-plus" {
                XCTAssertEqual(w, pin, accuracy: 1, "\(name): pinned to \"0:00:00\" (\(w) vs \(pin))")
            } else {
                XCTAssertGreaterThanOrEqual(w, shortPin - 1, "\(name): at least \"00:00\" (\(w) vs \(shortPin))")
                XCTAssertLessThanOrEqual(w, pin + 1, "\(name): at most \"0:00:00\" (\(w) vs \(pin))")
            }
            XCTAssertLessThanOrEqual(w, 52, "\(name): fits the compact trailing slot whole, at 13 pt (\(w))")
        }
    }

    /// A paused feed is still and reads as the timer does: "12:34", "2:14:05".
    func testAPausedIslandTimerReadsAsTheTimer() throws {
        XCTAssertEqual(LullIslandTimerText.label(seconds: 754), "12:34")
        XCTAssertEqual(LullIslandTimerText.label(seconds: 2 * 3600 + 14 * 60 + 5), "2:14:05")
        XCTAssertEqual(LullIslandTimerText.label(seconds: -5), "0:00", "never negative")
        var p = try XCTUnwrap(try islandFaces().first { $0.0 == "60m-plus" }?.1)
        p.clock = .paused(seconds: 754)
        XCTAssertEqual(p.islandTimer, .paused(seconds: 754))
        XCTAssertEqual(fittedWidth(LullIslandCompactTrailing(p: p)),
                       fittedWidth(Text("00:00").font(LullIslandTimerText.font).monospacedDigit().lineLimit(1)), accuracy: 1, "pinned to \"00:00\" under an hour")
        p.clock = .paused(seconds: 2 * 3600 + 14 * 60 + 5)
        XCTAssertEqual(fittedWidth(LullIslandCompactTrailing(p: p)),
                       fittedWidth(Text("0:00:00").font(LullIslandTimerText.font).monospacedDigit().lineLimit(1)), accuracy: 1, "pinned to \"0:00:00\" at 1 h+")
    }

    /// A countdown stops at 0:00 and the card hands over to its due or overdue state: the range is never reversed (a target already past is
    /// an empty range at it, so nothing crashes and no minus sign shows).
    func testAnIslandCountdownStopsAtZeroAndNeverReverses() throws {
        let now = Date(timeIntervalSince1970: 1_796_752_800)
        let ahead = now.addingTimeInterval(45 * 60), past = now.addingTimeInterval(-90)
        XCTAssertEqual(LullIslandTimerText.countdownRange(to: ahead, now: now), now...ahead)
        XCTAssertEqual(LullIslandTimerText.countdownRange(to: past, now: now), past...past, "past: empty, at the target")
        XCTAssertEqual(LullIslandTimerText.countdownRange(to: now, now: now), now...now)
        // drawn with a target already past: it renders (no trap) in the under-hour "00:00" slot
        var s = base(.napWakeSoon)
        s.targetKind = LullActivityTargetKind.wakeIn.rawValue; s.targetTimeAt = sec(Date().addingTimeInterval(-90))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal)
        guard case .countDown = p.islandTimer else { return XCTFail("a countdown: \(p.islandTimer)") }
        XCTAssertEqual(fittedWidth(LullIslandCompactTrailing(p: p)),
                       fittedWidth(Text("00:00").font(LullIslandTimerText.font).monospacedDigit().lineLimit(1)), accuracy: 1)
    }

    /// Minimal (two activities side by side): the ring only, never the timer's text, which could not fit its ~24 pt.
    func testTheMinimalIslandIsTheRingWithNoTimer() throws {
        for (name, p) in try islandFaces() {
            XCTAssertLessThanOrEqual(fittedWidth(LullIslandMinimal(p: p)), 24, name)
            XCTAssertEqual(fittedWidth(LullIslandMinimal(p: p)), LullIsland.ringSize, accuracy: 0.5, name)
        }
    }

    /// VoiceOver reads words on the leading face ("Wake in 45 minutes"), never the timer's digits; the trailing timer is hidden from it.
    func testTheIslandSpeaksWordsNotDigits() throws {
        let faces = Dictionary(uniqueKeysWithValues: try islandFaces().map { ($0.0, $0.1) })
        let soon = try XCTUnwrap(faces["under-60m"]), long = try XCTUnwrap(faces["60m-plus"])
        XCTAssertTrue(soon.accessibilityLabel.contains("Wake in 45 minutes"), soon.accessibilityLabel)
        XCTAssertTrue(long.accessibilityLabel.contains("Asleep for 2 hours"), long.accessibilityLabel)
        for (name, p) in faces {
            XCTAssertNil(p.accessibilityLabel.range(of: #"\b\d+:\d\d:\d\d\b|\b\d+:\d\d\b(?! ?[AP]M)"#, options: .regularExpression),
                         "\(name): no timer digits in \(p.accessibilityLabel)")
        }
    }

    func testTheProjectionSetsIsMultiBabyFromTheFamilySize() throws {
        var i = input(rows: [], events: [sleep("s1", t(13))], now: t(13, 20))
        XCTAssertEqual(i.babyCount, 1)
        XCTAssertNil(try XCTUnwrap(LiveActivityProjection.project(i)).isMultiBaby, "one baby: no key, as the server")
        i.babyCount = 2
        XCTAssertEqual(try XCTUnwrap(LiveActivityProjection.project(i)).isMultiBaby, true)
        i.babyCount = 3
        XCTAssertEqual(try XCTUnwrap(LiveActivityProjection.project(i)).isMultiBaby, true)
    }

    func testTheFixtureCarriesIsMultiBabyOnFamilyStates() throws {
        let (_, states) = try fixture()
        let family: Set = ["nap_stirring", "night_wake_soon", "feed_breast_overlap_night", "dream_feed_night_upcoming"]
        for (name, raw) in states {
            let s = try decode(raw)
            if family.contains(name) {
                XCTAssertEqual(s.isMultiBaby, true, name); XCTAssertTrue(s.multiBaby, name)
            } else {
                XCTAssertNil(s.isMultiBaby, name); XCTAssertFalse(s.multiBaby, name)
            }
        }
        // the key is optional on the wire: a payload with no key still decodes
        var raw = try XCTUnwrap(states["nap_stirring"] as? [String: Any]); raw["isMultiBaby"] = nil
        XCTAssertNil(try decode(raw).isMultiBaby)
    }

    func testIslandRingIsProgressForBoundedTracksAndAHaloForOpenCountUps() throws {
        let (babyId, states) = try fixture()
        func p(_ name: String) throws -> LullActivityPresentation {
            LullActivityPresentation(babyId: babyId, style: .full, state: try decode(try XCTUnwrap(states[name], name)), calendar: cal)
        }
        let soon = try p("nap_wake_soon")
        guard case .progress(let range) = soon.track else { return XCTFail("nap_wake_soon has a bar") }
        XCTAssertEqual(soon.islandTrack, .progress(range, countsDown: false), "the ring fills as the bar does")
        XCTAssertEqual(try p("feed_breast_overlap_night").islandTrack, .halo, "nursing counts up with no end")
        XCTAssertEqual(try p("nap_wake_open").islandTrack, .halo)
        var asleep = base(.nap); asleep.startedAt = sec(t(13))
        XCTAssertEqual(LullActivityPresentation(babyId: babyId, style: .full, state: asleep, calendar: cal).islandTrack, .halo, "an open sleep with no window")
        let mustWake = try p("nap_must_wake")
        XCTAssertEqual(mustWake.phaseLabel, "Wake now")
        XCTAssertNotEqual(mustWake.targetLabel, "Wake now")
        XCTAssertTrue(mustWake.targetLabel?.hasPrefix("Was due ") == true, mustWake.targetLabel ?? "nil")
        XCTAssertEqual(mustWake.track, .solid)
        XCTAssertEqual(mustWake.islandTrack, .halo)
    }

    // MARK: LUL-70: the elapsed time awake or asleep on the Lock Screen

    /// As the server's `projectLiveActivityState` (`lastWakeAt`, `AWAKE_SINCE_MAX_MS`): the put-down and feed prompts carry the last wake
    /// within 18 hours, while no sleep runs; nothing else does.
    func testTheProjectionSetsAwakeSinceOnAwakeStates() throws {
        let nap = napRow(ideal: t(14), must: t(14, 15), should: t(15, 30))
        let woke = sleep("s0", t(11), t(12, 5))
        let soon = try XCTUnwrap(project([nap], [woke], at: t(13, 15)))
        XCTAssertEqual(soon.phaseKind, .putDownSoon)
        XCTAssertEqual(soon.awakeSinceAt, sec(t(12, 5)))
        XCTAssertEqual(project([nap], [woke], at: t(14, 5))?.phaseKind, .putDownIdeal)
        XCTAssertEqual(project([nap], [woke], at: t(14, 5))?.awakeSinceAt, sec(t(12, 5)))
        XCTAssertEqual(project([nap], [woke], at: t(14, 20))?.phaseKind, .putDownOverdue)
        XCTAssertEqual(project([nap], [woke], at: t(14, 20))?.awakeSinceAt, sec(t(12, 5)))
        XCTAssertEqual(project([nap], [sleep("s-1", t(8), t(9)), woke], at: t(13, 15))?.awakeSinceAt, sec(t(12, 5)), "the latest wake")
        XCTAssertNil(try XCTUnwrap(project([nap], at: t(13, 15))).awakeSinceAt, "no wake logged: no key, as the server")

        // a feed prompt while awake
        let feed = feedRow(likely: t(13, 30), latest: t(14))
        let due = try XCTUnwrap(project([feed], [woke], at: t(13, 35)))
        XCTAssertEqual(due.phaseKind?.isFeedPrompt, true)
        XCTAssertEqual(due.awakeSinceAt, sec(t(12, 5)))

        // 18 hours exactly is kept; a minute more is not
        let late = sleep("s-y", t(17, day: 10), t(19, 15, day: 10))
        XCTAssertEqual(project([nap], [late], at: t(13, 15))?.awakeSinceAt, sec(t(19, 15, day: 10)))
        let older = sleep("s-y", t(17, day: 10), t(19, 14, day: 10))
        XCTAssertEqual(project([nap], [older], at: t(13, 15))?.phaseKind, .putDownSoon)
        XCTAssertNil(project([nap], [older], at: t(13, 15))?.awakeSinceAt, "over 18 hours: none")

        // asleep: the nap's own start carries it, never awakeSinceAt
        XCTAssertNil(try XCTUnwrap(project([], [woke, sleep("s1", t(13))], at: t(13, 20))).awakeSinceAt)
        // a night feed while the night's sleep runs: "Asleep · <timer>" stays, no awake time
        let dream = feedRow("dream", likely: t(23, 30), latest: t(23, 59))
        let night = try XCTUnwrap(project([dream], [sleep("w", t(17), t(18, 30)), sleep("night", t(19, 5))], at: t(23, 10), isNight: true,
                                          nightStartedAt: t(19, 5)))
        XCTAssertEqual(night.phaseKind?.isFeedPrompt, true)
        XCTAssertNotNil(night.asleepSinceAt)
        XCTAssertNil(night.awakeSinceAt)
        // a breast feed: never
        var nursing = ev(EventKind.breast, t(13, 30)); nursing.end = nil
        XCTAssertNil(try XCTUnwrap(project([], [woke, nursing], at: t(13, 40))).awakeSinceAt)
    }

    /// The Lock Screen target line: "Awake 2 hr, 5 min · Ideal 3:35" from `awakeSinceAt`, "Asleep 42 min · …" from the sleep's start. The plain
    /// target stays for VoiceOver; a feed during a sleep keeps "Asleep · <timer>".
    func testTheLockScreenTargetLineCarriesTheElapsedTime() throws {
        var soon = base(.putDownSoon)
        soon.targetKind = LullActivityTargetKind.idealDown.rawValue; soon.targetTimeAt = sec(t(15, 35)); soon.awakeSinceAt = sec(t(13, 25))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: soon, now: t(15, 30), calendar: cal)
        let watchP = LullActivityPresentation(babyId: "b", style: .compact, state: soon, now: t(15, 30), calendar: cal)
        XCTAssertEqual(p.elapsed, LullActivityPresentation.Elapsed(word: "Awake", since: t(13, 25)))
        XCTAssertEqual(p.targetLabel, "Ideal 3:35 PM", "the plain target stays")
        XCTAssertTrue(p.accessibilityLabel.hasSuffix("awake for 2 hours 5 minutes"), p.accessibilityLabel)
        soon.awakeSinceAt = nil
        let none = LullActivityPresentation(babyId: "b", style: .full, state: soon, now: t(15, 30), calendar: cal)
        XCTAssertNil(none.elapsed, "no wake known: the target line as before")
        XCTAssertFalse(none.accessibilityLabel.contains("awake for"))

        var nap = base(.napWakeSoon)
        nap.startedAt = sec(t(14, 48)); nap.targetKind = LullActivityTargetKind.wakeIn.rawValue; nap.targetTimeAt = sec(t(15, 45))
        let wakeIn = LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(15, 30), calendar: cal)
        XCTAssertEqual(wakeIn.elapsed, LullActivityPresentation.Elapsed(word: "Asleep", since: t(14, 48)))
        // E&R review: VoiceOver says the shown "Asleep …" line too, not only "Awake …"
        XCTAssertTrue(wakeIn.accessibilityLabel.hasSuffix(", asleep for 42 minutes"), wakeIn.accessibilityLabel)
        // asleep is capped at 24 hours (PR-a's HomeModel.asleepSinceMax); awake at 18
        nap.startedAt = sec(t(15, 30, day: 10))
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(15, 30), calendar: cal).elapsed?.word, "Asleep", "24:00 is kept")
        nap.startedAt = sec(t(15, 29, day: 10))
        XCTAssertNil(LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(15, 30), calendar: cal).elapsed, "24:01: none")
        XCTAssertEqual(Fmt.asleepMax, 24 * 3600); XCTAssertEqual(Fmt.elapsedMax, 18 * 3600)
        // P&D option A: a plain nap's timer already counts up from the sleep's start: no second line saying the same
        var asleep = base(.nap); asleep.startedAt = sec(t(14, 48))
        let plain = LullActivityPresentation(babyId: "b", style: .full, state: asleep, calendar: cal)
        XCTAssertEqual(plain.clock, .countUp(from: t(14, 48)))
        XCTAssertNil(plain.elapsed, "a plain nap: the line is hidden")
        // an awake prompt that counts up from its due time (Nap now with no down-by, Feed now) still says how long the baby has been up
        var due = base(.feedDue)
        due.targetKind = LullActivityTargetKind.feedNow.rawValue; due.targetTimeAt = sec(t(15)); due.awakeSinceAt = sec(t(13, 25))
        let feedNow = LullActivityPresentation(babyId: "b", style: .full, state: due, now: t(15, 10), calendar: cal)
        XCTAssertEqual(feedNow.clock, .countUp(from: t(15)))
        XCTAssertEqual(feedNow.elapsed, LullActivityPresentation.Elapsed(word: "Awake", since: t(13, 25)))
        XCTAssertNil(LullActivityPresentation.shown(LullActivityPresentation.Elapsed(word: "Asleep", since: t(14, 48)), clock: .countUp(from: t(14, 48))))
        XCTAssertNotNil(LullActivityPresentation.shown(LullActivityPresentation.Elapsed(word: "Asleep", since: t(14, 48)), clock: .countDown(to: t(15, 45))))

        var breast = base(.feedBreast); breast.startedAt = sec(t(15)); breast.awakeSinceAt = sec(t(13))
        XCTAssertNil(LullActivityPresentation(babyId: "b", style: .full, state: breast, calendar: cal).elapsed, "nursing: none (LUL-53)")
        var nightFeed = base(.feedDue)
        nightFeed.targetKind = LullActivityTargetKind.feedNow.rawValue; nightFeed.targetTimeAt = sec(t(23)); nightFeed.asleepSinceAt = sec(t(19))
        nightFeed.awakeSinceAt = sec(t(18, 30))
        let night = LullActivityPresentation(babyId: "b", style: .full, state: nightFeed, calendar: cal)
        XCTAssertNil(night.elapsed, "a feed during a sleep keeps Asleep · <timer>")
        XCTAssertEqual(night.asleepSince, t(19))

        // the Smart Stack card: the elapsed time in place of the target, never over "Paused"
        XCTAssertEqual(LullWatchCard.elapsedLine(watchP), p.elapsed)
        var paused = base(.feedBreast); paused.localFeedPausedSec = 60
        XCTAssertNil(LullWatchCard.elapsedLine(LullActivityPresentation(babyId: "b", style: .compact, state: paused, calendar: cal)))
    }

    func testTheFixtureDecodesAwakeSinceAt() throws {
        let (babyId, states) = try fixture()
        let raw = try XCTUnwrap(states["put_down_soon_awake_since"] as? [String: Any])
        let s = try decode(raw)
        XCTAssertEqual(s.phaseKind, .putDownSoon)
        XCTAssertEqual(s.awakeSinceAt, 1_796_754_300)
        XCTAssertEqual(s.awakeSince, Date(timeIntervalSince1970: 1_796_754_300))
        XCTAssertEqual(LullActivityPresentation(babyId: babyId, style: .full, state: s, calendar: cal).elapsed,
                       LullActivityPresentation.Elapsed(word: "Awake", since: Date(timeIntervalSince1970: 1_796_754_300)))
        for (name, other) in states where name != "put_down_soon_awake_since" { XCTAssertNil(try decode(other).awakeSinceAt, name) }
        // optional on the wire: a payload with no key still decodes, and the phone keeps what the server sent
        var bare = raw; bare["awakeSinceAt"] = nil
        XCTAssertNil(try decode(bare).awakeSinceAt)
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(s)).awakeSinceAt, 1_796_754_300)
    }

    /// The Island (compact and minimal) is LUL-57's: the elapsed time leaves its ring, timer and widths as they were.
    func testTheIslandIsUnchangedByTheElapsedTime() throws {
        let (babyId, states) = try fixture()
        let with = Self.shifted(try decode(XCTUnwrap(states["put_down_soon_awake_since"])), to: Date())
        var without = with; without.awakeSinceAt = nil
        let a = LullActivityPresentation(babyId: babyId, style: .full, state: with, calendar: cal)
        let b = LullActivityPresentation(babyId: babyId, style: .full, state: without, calendar: cal)
        XCTAssertNotNil(a.elapsed); XCTAssertNil(b.elapsed)
        XCTAssertEqual(a.islandTimer, b.islandTimer); XCTAssertEqual(a.islandTrack, b.islandTrack)
        XCTAssertEqual(a.clock, b.clock); XCTAssertEqual(a.track, b.track); XCTAssertEqual(a.symbol, b.symbol); XCTAssertEqual(a.tint, b.tint)
        XCTAssertEqual(a.phaseLabel, b.phaseLabel); XCTAssertEqual(a.targetLabel, b.targetLabel)
        XCTAssertEqual(fittedWidth(LullIslandCompactLeading(p: a)), fittedWidth(LullIslandCompactLeading(p: b)), accuracy: 0.5)
        XCTAssertEqual(fittedWidth(LullIslandCompactTrailing(p: a)), fittedWidth(LullIslandCompactTrailing(p: b)), accuracy: 0.5)
        XCTAssertEqual(fittedWidth(LullIslandMinimal(p: a)), fittedWidth(LullIslandMinimal(p: b)), accuracy: 0.5)
    }

    // MARK: Screenshots (an artifact, written only when asked)

    /// `TEST_RUNNER_LULL_LA_SHOTS=<dir>`: the Lock Screen card for every fixture phase, at the default and an accessibility text size, the
    /// Watch card, and the Island's compact and minimal faces (LUL-57), as PNGs.
    func testRenderCardsForReview() async throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_LA_SHOTS"] else { throw XCTSkip("LULL_LA_SHOTS is not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let (babyId, states) = try fixture()
        var all = states.compactMap { k, v in (try? decode(v)).map { (k, $0) } }.sorted { $0.0 < $1.0 }
        if var paused = all.first(where: { $0.0 == "feed_breast_overlap_night" })?.1 {
            paused.localFeedPausedSec = 754; paused.asleepSinceAt = nil; paused.showBabyName = false
            all.append(("feed_breast_paused", paused))
        }
        if var undo = all.first(where: { $0.0 == "nap" })?.1 {
            undo.localUndo = UndoBanner(token: "t", label: "Awake logged", actionKind: "awake", targetEventIds: [], expiresAt: 0)
            all.append(("undo", undo))
        }
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map { UIWindow(windowScene: $0) })
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        for (name, raw) in all {
            // as if it were now: the timers and bars are live, so they are drawn at a moment inside the fixture's window
            let s = Self.shifted(raw, to: Date())
            let p = LullActivityPresentation(babyId: babyId, style: .full, state: s, calendar: .current)
            let watch = LullActivityPresentation(babyId: babyId, style: .compact, state: s, calendar: .current)
            for (suffix, size) in [("", DynamicTypeSize.large), ("-ax3", DynamicTypeSize.accessibility3)] {
                let card = LullLockScreenCard(p: p).frame(width: 370).background(LullPalette.bg).environment(\.dynamicTypeSize, size)
                try await snapshot(card, in: window, width: 370, to: "\(dir)/lock-\(name)\(suffix).png")
            }
            try await snapshot(LullWatchCard(p: watch).frame(width: 170).background(Color.black), in: window, width: 170, to: "\(dir)/watch-\(name).png")
        }
        // LUL-57: the Island's compact pill (leading ring, trailing timer either side of the camera) and its minimal face
        for (name, p) in try islandFaces() {
            let faces = HStack(spacing: 16) {
                HStack(spacing: 0) {
                    LullIslandCompactLeading(p: p).frame(width: 52, alignment: .leading)
                    Color.clear.frame(width: 126)
                    LullIslandCompactTrailing(p: p).frame(width: 52, alignment: .trailing)
                }
                .padding(.horizontal, 14).frame(height: 37).background(Capsule().fill(Color.black))
                LullIslandMinimal(p: p).frame(width: 37, height: 37).background(Circle().fill(Color.black))
            }
            .padding(16).frame(width: 402).background(Color(white: 0.3))
            try await snapshot(faces, in: window, width: 402, to: "\(dir)/island-\(name).png")
        }
        window.isHidden = true
    }

    /// `shifted`, with `now` at `fraction` of the bar (0: its start, 1: its end) instead of 40%.
    static func shifted(_ s: State, to now: Date, at fraction: Double) -> State {
        guard let a = s.windowStartAt, let b = s.windowEndAt else { return shifted(s, to: now) }
        return shifted(s, to: now.addingTimeInterval((0.4 - fraction) * (b - a)))
    }

    /// The fixture's times moved so that `now` falls where a parent would look: 40% into the bar, 35 minutes into a sleep or feed, or
    /// 6 minutes past a due time.
    static func shifted(_ s: State, to now: Date) -> State {
        let n = now.timeIntervalSince1970
        let anchor: Double
        if let a = s.windowStartAt, let b = s.windowEndAt { anchor = a + (b - a) * 0.4 }
        else if s.phaseKind == .feedDue || s.phaseKind == .putDownOverdue || s.phaseKind == .napMustWake, let t = s.targetTimeAt { anchor = t + 360 }
        else if let st = s.startedAt { anchor = st + 35 * 60 }
        else { anchor = (s.targetTimeAt ?? n) + 360 }
        let d = n - anchor
        func m(_ x: Double?) -> Double? { x.map { $0 + d } }
        var o = s
        o.startedAt = m(s.startedAt); o.windowStartAt = m(s.windowStartAt); o.windowEndAt = m(s.windowEndAt); o.targetTimeAt = m(s.targetTimeAt)
        o.asleepSinceAt = m(s.asleepSinceAt); o.staleAt = m(s.staleAt); o.awakeSinceAt = m(s.awakeSinceAt)
        return o
    }

    private func snapshot(_ view: some View, in window: UIWindow, width: CGFloat, to path: String) async throws {
        let host = UIHostingController(rootView: AnyView(view))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        host.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: path))
    }

    // MARK: Waiting

    func until(_ check: @escaping () -> Bool, timeout: TimeInterval = 5) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !check() {
            if Date() > end { struct Timeout: Error {}; throw Timeout() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

// MARK: Fakes

@MainActor final class FakeHandle: LiveActivityHandle {
    let activityId = UUID().uuidString
    let babyId: String
    var state: LullActivityAttributes.ContentState
    var pushToken: String?
    var updates: [LullActivityAttributes.ContentState] = []
    var staleDates: [Date?] = []
    var ended = false
    weak var host: FakeHost?
    init(babyId: String, state: LullActivityAttributes.ContentState, host: FakeHost?) { self.babyId = babyId; self.state = state; self.host = host }
    func update(_ state: LullActivityAttributes.ContentState, staleDate: Date?) async { self.state = state; updates.append(state); staleDates.append(staleDate) }
    func end(immediately: Bool) async { ended = true; host?.handles.removeAll { $0 === self } }
}

@MainActor final class FakeHost: LiveActivityHost {
    var areActivitiesEnabled = true
    var handles: [FakeHandle] = []
    var running: [LiveActivityHandle] { handles }
    var pushToStartToken: String?
    /// The next requests fail with this (ActivityKit refusing a card), until it is cleared.
    var requestError: Error?
    func request(babyId: String, state: LullActivityAttributes.ContentState, staleDate: Date?) throws -> LiveActivityHandle {
        if let requestError { throw requestError }
        let h = FakeHandle(babyId: babyId, state: state, host: self)
        handles.append(h)
        return h
    }
    func observe(startToken: @escaping (String) -> Void, pushToken: @escaping (String, String, String) -> Void, ended: @escaping (String) -> Void) {}
}

/// Holds the Undo's 10 seconds open until the test lets it go.
@MainActor final class Gate {
    private var k: CheckedContinuation<Void, Never>?
    private(set) var waiting = false
    /// Runs as the wait starts, before anything else on the main actor gets a turn.
    var onWait: (() -> Void)?
    func wait() async { waiting = true; onWait?(); await withCheckedContinuation { k = $0 } }
    func open() { k?.resume(); k = nil }
}
