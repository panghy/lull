import XCTest
import SwiftData
@testable import Lull

/// LUL-34: the family's volume unit (ml / oz) reaches every surface: the store and Settings (owner-only), the Log sheet and editor, Home,
/// History and Stats, the widgets, the Live Activity and the Watch. Events and plans stay whole millilitres.
@MainActor final class Lul34VolumeUnitTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow: Date!
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["bottle"], pronoun: "he")
    let owner = MemberDTO(id: "m-owner", displayName: "Jordan", role: .owner)
    let me = MemberDTO(id: "m-me", displayName: "Clement", role: .caregiver)

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 15))!
        Fmt.use24hOverride = false
    }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    func at(_ h: Int, _ m: Int = 0, day: Int = 15) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    func make(caregiver: Bool = false, container: ModelContainer? = nil, mock existing: MockAPIClient? = nil, pull: Bool = true,
              clock: (() -> Date)? = nil, calendar: Calendar? = nil) async throws -> (AppStore, MockAPIClient) {
        let storeClock: () -> Date = clock ?? { self.clockNow }
        let storeCal: Calendar = calendar ?? cal
        let mock = existing ?? MockAPIClient(clock: storeClock, calendar: storeCal)
        mock.calendar = storeCal; mock.baby = theo
        if caregiver { mock.becomeCaregiver(owner: "Jordan") }
        let c = try container ?? LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: storeClock, calendar: storeCal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.lul34.\(UUID().uuidString)")!)
        let account = caregiver ? AccountDTO(member: me, members: [owner, me])
                                : AccountDTO(member: MemberDTO(id: "m-me", displayName: "Clement", role: .owner), members: [MemberDTO(id: "m-me", displayName: "Clement", role: .owner)])
        store.familyAccount = { account }
        if pull { await store.refresh() }
        return (store, mock)
    }

    func bottle(_ ml: Double, at start: Date, taken: Bool = true) -> EventDTO {
        EventDTO(id: UUID().uuidString.lowercased(), type: EventKind.bottle, start: start, end: start,
                 payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": .string("formula")], updatedAt: start)
    }

    // MARK: The store

    func testTheFamilyStartsInMillilitresAndAnAnswerChangesItOnce() async throws {
        let (store, mock) = try await make()
        XCTAssertEqual(store.volumeUnit, .ml)
        var fired = 0
        store.onVolumeUnitChanged = { fired += 1 }
        XCTAssertFalse(store.applyVolumeUnit(nil), "an answer without a unit changes nothing")
        XCTAssertFalse(store.applyVolumeUnit(.ml))
        XCTAssertTrue(store.applyVolumeUnit(.oz)); XCTAssertFalse(store.applyVolumeUnit(.oz))
        XCTAssertEqual(store.volumeUnit, .oz); XCTAssertEqual(fired, 1)
        _ = mock
    }

    func testTheUnitIsKeptOnThePhoneAndWipedWithTheAccount() async throws {
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let (store, _) = try await make(container: c)
        store.applyVolumeUnit(.oz)
        let (again, _) = try await make(container: c, pull: false)
        XCTAssertEqual(again.volumeUnit, .oz, "read back from the cache on the next launch")
        again.wipeLocal()
        XCTAssertEqual(again.volumeUnit, .ml, "the next account does not inherit it")
    }

    func testASyncAnswerCarryingTheUnitConvergesEveryCaregiversPhone() async throws {
        let (store, mock) = try await make(caregiver: true)
        XCTAssertEqual(store.volumeUnit, .ml)
        var fired = 0
        store.onVolumeUnitChanged = { fired += 1 }
        mock.volumeUnit = .oz   // the owner switched on another phone
        await store.refresh()
        XCTAssertEqual(store.volumeUnit, .oz); XCTAssertEqual(fired, 1)
        await store.refresh()
        XCTAssertEqual(fired, 1, "an unchanged unit does not fire the widgets / Watch again")
    }

    func testSignInCarriesTheLocalesUnitAndTheAnswersUnitIsKept() async throws {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.volumeUnit = .oz
        let s = try await mock.signIn(identityToken: "mock", nonce: nil, authorizationCode: nil, timeZone: "UTC")
        XCTAssertEqual(mock.lastSignIn?.volumeUnit, VolumeUnit.localeDefault.rawValue)
        XCTAssertEqual(s.family?.volumeUnit, .oz)
        let (store, _) = try await make()
        store.afterSignIn(baby: s.baby, volumeUnit: s.family?.volumeUnit)
        XCTAssertEqual(store.volumeUnit, .oz)
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SignInBody(identityToken: "t", volumeUnit: "oz"))) as? [String: Any]
        XCTAssertEqual(body?["volumeUnit"] as? String, "oz")
    }

    func testTheDTOsDecodeTheUnitAndTolerateItsAbsence() throws {
        func settings(_ extra: String) throws -> SettingsDTO { try JSONDecoder().decode(SettingsDTO.self, from: Data(#"{"shortlist":[]\#(extra)}"#.utf8)) }
        XCTAssertEqual(try settings(#","volumeUnit":"oz""#).volumeUnit, .oz)
        XCTAssertNil(try settings("").volumeUnit, "an older server")
        XCTAssertNil(try settings(#","volumeUnit":"cups""#).volumeUnit, "an unknown unit is not taken")
        let page = try LullJSON.decoder.decode(SyncPage.self, from: Data(#"{"events":[],"cursor":"0","hasMore":false,"family":{"id":"f","timeZone":"UTC","volumeUnit":"oz"}}"#.utf8))
        XCTAssertEqual(page.family?.volumeUnit, .oz)
        let older = try LullJSON.decoder.decode(SyncPage.self, from: Data(#"{"events":[],"cursor":"0","hasMore":false}"#.utf8))
        XCTAssertNil(older.family)
    }

    // MARK: Settings: owner only

    func testTheOwnerSwitchesTheUnitAndEverySurfaceIsToldAtOnce() async throws {
        let (store, mock) = try await make()
        let model = SettingsModel(api: mock, store: store)
        var fired = 0
        store.onVolumeUnitChanged = { fired += 1 }
        XCTAssertTrue(model.canChange)
        let ok = await model.setVolumeUnit(.oz)
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.volumeUnitPatches, [.oz]); XCTAssertEqual(store.volumeUnit, .oz); XCTAssertEqual(fired, 1)
        XCTAssertNil(model.unitError)
        let back = await model.setVolumeUnit(.ml)
        XCTAssertTrue(back); XCTAssertEqual(store.volumeUnit, .ml); XCTAssertEqual(mock.volumeUnitPatches, [.oz, .ml])
    }

    func testTheOwnerCanSwitchOnEveryPlan() async throws {
        for tier in BillingTier.allCases {
            let (store, mock) = try await make()
            mock.billingStatusValue = .sample(tier: tier)
            let model = SettingsModel(api: mock, store: store)
            let ok = await model.setVolumeUnit(.oz)
            XCTAssertTrue(ok, tier.rawValue); XCTAssertEqual(store.volumeUnit, .oz, tier.rawValue)
        }
    }

    func testACaregiverSeesItReadOnlyWithTheOwnersName() async throws {
        let (store, mock) = try await make(caregiver: true)
        let model = SettingsModel(api: mock, store: store)
        XCTAssertFalse(model.canChange)
        XCTAssertEqual(model.ownerNote, "Only Jordan can change this.")
        let ok = await model.setVolumeUnit(.oz)
        XCTAssertFalse(ok)
        XCTAssertEqual(model.unitError, "Only Jordan can change this.")
        XCTAssertEqual(store.volumeUnit, .ml); XCTAssertTrue(mock.volumeUnitPatches.isEmpty, "nothing was sent")
    }

    func testAStaleScreenWhoseRoleChangedIsRefusedCalmly() async throws {
        let (store, mock) = try await make()   // the phone thinks it is the owner
        mock.becomeCaregiver(owner: "Jordan")  // the server says otherwise
        let model = SettingsModel(api: mock, store: store)
        let ok = await model.setVolumeUnit(.oz)
        XCTAssertFalse(ok)
        XCTAssertTrue(model.unitError?.hasPrefix("Only ") == true && model.unitError?.hasSuffix("can change this.") == true, "\(model.unitError ?? "nil")")
        XCTAssertEqual(store.volumeUnit, .ml)
    }

    // MARK: Logging and editing

    func testBottleStepperAndPresetsFollowTheUnitButSerializeWholeMl() async throws {
        XCTAssertEqual(BottleAmount.stepped(120, by: 5.0, unit: .ml), 125)
        XCTAssertEqual(BottleAmount.stepped(118, by: 0.5, unit: .oz), 133)
        XCTAssertEqual(BottleAmount.stepped(118, by: -1, unit: .oz), 89)
        XCTAssertEqual(BottleAmount.stepped(991, by: 1, unit: .oz), 991, "0...1000 ml")
        XCTAssertEqual(BottleAmount.presets(.ml), [60, 90, 120, 150]); XCTAssertEqual(BottleAmount.presets(.oz), [59, 89, 118, 148, 177])
        let (store, _) = try await make()
        let e = store.logBottle(ml: 133, milk: "formula", offered: nil, at: clockNow)
        XCTAssertEqual(e.payload["takenMl"], .number(133)); XCTAssertEqual(e.payload["offeredMl"], .number(133))
        XCTAssertEqual(store.prefs.lastMl, 133)
    }

    func testTheEditorStepsInOuncesAndSaysItsRangeInTheUnit() {
        var d = EventDraft(event: bottle(120, at: at(13, 10)))
        d.stepTaken(byDelta: 0.5, unit: .oz); XCTAssertEqual(d.ml, "133", "120 ml snaps to 4 oz, then up half an ounce")
        d.stepTaken(byDelta: 1, unit: .oz); XCTAssertEqual(d.ml, "163")
        d.stepTaken(byDelta: -0.5, unit: .oz); XCTAssertEqual(d.ml, "148")
        d.stepTaken(byDelta: 5, unit: .ml); XCTAssertEqual(d.ml, "150", "ml mode keeps its 5 ml grid")
        d.ml = "1100"
        XCTAssertEqual(d.validationError(now: clockNow, events: []), "The amount must be a number from 0 to 1000 ml.")
        XCTAssertEqual(d.validationError(now: clockNow, events: [], unit: .oz), "The amount must be a number from 0 to 33.5 oz.")
    }

    func testAPredictedBottleOffersAHalfOunceAmount() async throws {
        // LUL-91: pin `now` and pass the test calendar into MockAPIClient at init (with seed: false so no default-timezone
        // seed-bottle from Calendar.current can supersede feed-1 after plan.createdAt), and exercise SGT, UTC and a US zone.
        for tzID in ["Asia/Singapore", "UTC", "America/Los_Angeles"] {
            var tzCal = Calendar(identifier: .gregorian)
            tzCal.timeZone = try XCTUnwrap(TimeZone(identifier: tzID))
            let pinnedNow = try XCTUnwrap(tzCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 15)))
            let dayStart = try XCTUnwrap(tzCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 7, minute: 0)))
            let mock = MockAPIClient(clock: { pinnedNow }, seed: false, calendar: tzCal)
            mock.seedHistory(days: 3)   // LUL-137: >= 3 live bottles in the last 7 days so predicted bottle volumes show
            var row = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: pinnedNow.addingTimeInterval(600), likely: pinnedNow.addingTimeInterval(1500), latest: pinnedNow.addingTimeInterval(2400))
            row.method = "bottle"; row.volumeMl = VolumeRange(min: 110, max: 130)
            mock.usePlan(PlanDTO(rows: [row], dayStart: dayStart, createdAt: pinnedNow.addingTimeInterval(-3600)))
            let (store, _) = try await make(mock: mock, clock: { pinnedNow }, calendar: tzCal)
            XCTAssertEqual(store.feedPredictions.first?.amountMl, 120, tzID)
            store.applyVolumeUnit(.oz)
            let p = try XCTUnwrap(store.feedPredictions.first, tzID)
            XCTAssertEqual(p.amountMl, 118, tzID)
            let card = PredictedFeedCard(prediction: p, now: pinnedNow, suggestedSide: nil, calendar: tzCal)
            XCTAssertTrue(card.summary.contains("for ~4 oz"), "\(tzID): \(card.summary)")
            XCTAssertTrue(card.voiceOver.contains("about 4 fluid ounces"), "\(tzID): \(card.voiceOver)")
            XCTAssertFalse(card.summary.contains(" ml"), "\(tzID): \(card.summary)")
            let e = try XCTUnwrap(store.logPredicted(p), tzID)
            XCTAssertEqual(e.payload["takenMl"], .number(118), "still whole ml (\(tzID))")
        }
    }

    // MARK: Home, History, Stats

    func testTheRingAndTheTimelineSayOunces() {
        let e = bottle(118, at: at(13, 10))
        let ring = DayRingModel.Entry(event: e, events: [e])
        let entry = try! XCTUnwrap(ring)
        XCTAssertEqual(RingEntryText.row(entry, calendar: cal, unit: .oz).detail, "4 oz formula")
        XCTAssertEqual(RingEntryText.row(entry, calendar: cal).detail, "118 ml formula")
        XCTAssertTrue(RingEntryText.label(entry, calendar: cal, unit: .oz).contains("4 fluid ounces"))
        XCTAssertTrue(RingEntryText.label(entry, calendar: cal).contains("118 millilitres"))
        XCTAssertEqual(TodayTimeline.Totals([e]).takenMl, 118)
        XCTAssertEqual(TodayTimeline.summary(TodayTimeline.Totals([e]), unit: .oz), "4 oz taken")
        XCTAssertEqual(TodayTimeline.summary(TodayTimeline.Totals([e])), "118 ml taken")
    }

    func testThePopoverSaysWhatWasOfferedAndTaken() {
        var e = bottle(118, at: at(13, 10))
        e.payload["offeredMl"] = .number(148)
        let entry = try! XCTUnwrap(DayRingModel.Entry(event: e, events: [e]))
        XCTAssertEqual(PadEntryGroup.detail(entry, event: e, unit: .oz), "4 oz formula. Offered 5 oz, took 4 oz.")
        XCTAssertEqual(PadEntryGroup.detail(entry, event: e), "118 ml formula. Offered 148 ml, took 118 ml.")
    }

    func testHistoryDayHeadingTotalsInTheFamilysUnit() {
        let day = at(0, 0)
        let feeds = (0..<5).map { bottle(100, at: at(7 + $0)) } + [bottle(86, at: at(13))]
        let live = HistoryDay.events(on: day, in: feeds, calendar: cal)
        XCTAssertEqual(HistoryDay.counts(live, day: day, allEvents: feeds, plan: nil, calendar: cal), "6 feeds (586 ml)")
        XCTAssertEqual(HistoryDay.counts(live, day: day, allEvents: feeds, plan: nil, calendar: cal, unit: .oz), "6 feeds (19.9 oz)")
        XCTAssertEqual(HistoryRowText.detail(feeds[0], baby: .they, calendar: cal, unit: .oz), "3.4 oz · formula")
    }

    func testStatsLegendTotalsAndKeysInOunces() {
        var d = StatsDay(start: at(0), end: at(0, day: 16), complete: true)
        d.formulaMl = 118; d.breastMilkMl = 133; d.bottles = 2
        let l = StatsSelectionLegend.dayMilk(d, unit: .oz)
        XCTAssertEqual(l.title, "Total 8.5 oz")
        XCTAssertEqual(l.keys.map(\.label), ["Formula 4 oz", "Breast milk 4.5 oz"])
        XCTAssertEqual(StatsSelectionLegend.dayMilk(d).title, "Total 251 ml")
        XCTAssertEqual(StatsSelectionLegend.milkDay(d, date: "Tue 15 Dec", unit: .oz).title, "Tue 15 Dec · 8.5 oz")
        XCTAssertTrue(StatsSelectionLegend.dayMilk(d, unit: .oz).spoken.contains("4.5 oz"))
    }

    // MARK: Widgets

    func widgetBaby(unit: VolumeUnit) -> WidgetBabySnapshot {
        let e = bottle(118, at: at(13, 10))
        return WidgetSnapshotBuilder.baby(info: theo, colorIndex: 2, events: [e], plan: nil, now: at(14, 20), calendar: cal, unit: unit)
    }

    func testTheWidgetsLastFeedReadsInTheFamilysUnit() {
        XCTAssertEqual(widgetBaby(unit: .ml).lastFeedLabel, "Bottle 118 ml")
        let b = widgetBaby(unit: .oz)
        XCTAssertEqual(b.lastFeedLabel, "Bottle 4 oz")
        XCTAssertEqual(WidgetDisplay.feedLine(b), "Bottle 4 oz · 1:10p")
    }

    func testTheSnapshotCarriesTheUnitOnTheAllowList() throws {
        XCTAssertTrue(WidgetSnapshot.allowedTopKeys.contains("volumeUnit"))
        let snap = WidgetSnapshot(updatedAt: 1, activeBabyId: theo.id, babies: [widgetBaby(unit: .oz)], volumeUnit: "oz")
        let data = try XCTUnwrap(WidgetSnapshotStore.encode(snap))
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertTrue(Set(keys).isSubset(of: WidgetSnapshot.allowedTopKeys))
        XCTAssertEqual(WidgetSnapshotStore.decode(data)?.unit, .oz)
    }

    func testAFileWrittenBeforeTheUnitStillReadsAsMillilitres() throws {
        let old = #"{"schemaVersion":1,"updatedAt":1,"activeBabyId":null,"babies":[]}"#
        let s = try XCTUnwrap(WidgetSnapshotStore.decode(Data(old.utf8)))
        XCTAssertNil(s.volumeUnit); XCTAssertEqual(s.unit, .ml)
        let odd = try XCTUnwrap(WidgetSnapshotStore.decode(Data(#"{"schemaVersion":1,"updatedAt":1,"babies":[],"volumeUnit":"cups"}"#.utf8)))
        XCTAssertEqual(odd.unit, .ml, "an unknown unit reads as ml")
        XCTAssertNil(WidgetSnapshotStore.decode(Data(#"{"schemaVersion":1,"updatedAt":1,"babies":[],"babyNotes":"x"}"#.utf8)), "any other key is still refused")
    }

    func testTheBuiltSnapshotHoldsTheStoresUnit() async throws {
        let (store, _) = try await make()
        XCTAssertEqual(WidgetSnapshotBuilder.make(store: store, isFree: false)?.unit, .ml)
        store.applyVolumeUnit(.oz)
        let s = try XCTUnwrap(WidgetSnapshotBuilder.make(store: store, isFree: false))
        XCTAssertEqual(s.volumeUnit, "oz")
    }

    // MARK: Live Activity

    typealias State = LullActivityAttributes.ContentState

    func feedState(unit: String?, ml: Int? = 118, phase: LullActivityPhase = .feedUpcoming) -> State {
        State(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: phase, planRowId: "row-1", feedMethod: "bottle", feedAmountMl: ml,
              targetKind: .feedAt, targetTimeAt: at(14, 40).timeIntervalSince1970, volumeUnit: unit)
    }

    func testTheCardNamesTheFeedAndItsButtonInOunces() {
        let s = feedState(unit: "oz")
        XCTAssertEqual(LullActivityPresentation.feedName(s), "Bottle ~4 oz")
        let p = LullActivityPresentation(babyId: theo.id, style: .full, state: s, now: at(14, 20), calendar: cal)
        let log = try! XCTUnwrap(p.pills.last)
        XCTAssertEqual(log.title, "Log 4 oz")
        XCTAssertEqual(log.request.amountMl, 118, "the tap still sends whole ml")
        XCTAssertTrue(log.accessibilityLabel.contains("4 fluid ounce"), log.accessibilityLabel)
        XCTAssertTrue(p.accessibilityLabel.contains("about 4 fluid ounces"), p.accessibilityLabel)
        XCTAssertFalse(p.accessibilityLabel.contains("ml"))
        let overdue = LullActivityPresentation(babyId: theo.id, style: .full, state: feedState(unit: "oz", phase: .feedOverdue), now: at(15, 0), calendar: cal)
        XCTAssertEqual(overdue.pills.last?.title, "Log 4 oz")
    }

    func testAnMlOrOlderPayloadReadsInMillilitres() throws {
        for unit in [nil, "ml", "gallons"] as [String?] {
            let s = feedState(unit: unit, ml: 120)
            XCTAssertEqual(s.unit, .ml)
            XCTAssertEqual(LullActivityPresentation.feedName(s), "Bottle ~120 ml")
            XCTAssertEqual(LullActivityPresentation(babyId: theo.id, style: .full, state: s, now: at(14, 20), calendar: cal).pills.last?.title, "Log 120 ml")
        }
        let v1 = #"{"schemaVersion":1,"babyName":"Theo","babyColorIndex":2,"showBabyName":false,"phase":"feed_upcoming","feedMethod":"bottle","feedAmountMl":120}"#
        let decoded = try JSONDecoder().decode(State.self, from: Data(v1.utf8))
        XCTAssertNil(decoded.volumeUnit); XCTAssertEqual(decoded.unit, .ml)
        let oz = try JSONDecoder().decode(State.self, from: JSONEncoder().encode(feedState(unit: "oz")))
        XCTAssertEqual(oz.volumeUnit, "oz")
    }

    func testTheLocalProjectionSnapsToHalfOuncesAndLabelsTheState() {
        let now = at(14, 20)
        var row = PlanRow(id: "feed-2", kind: PlanKind.feed, earliest: at(14, 25), likely: at(14, 40), latest: at(14, 55))
        row.method = "bottle"; row.volumeMl = VolumeRange(min: 110, max: 130)
        let history = (1...3).map { bottle(120, at: now.addingTimeInterval(-Double($0) * 86_400)) }
        func project(_ unit: VolumeUnit) -> State? {
            LiveActivityProjection.project(LiveActivityProjection.Input(babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
                                                                         plan: PlanDTO(rows: [row], dayStart: at(7), createdAt: at(7)), events: history, now: now,
                                                                         isNight: false, nightStartedAt: nil, volumeUnit: unit))
        }
        XCTAssertEqual(project(.ml)?.feedAmountMl, 120); XCTAssertNil(project(.ml)?.volumeUnit)
        XCTAssertEqual(project(.oz)?.feedAmountMl, 118, "120 ml would read 4.1 oz"); XCTAssertEqual(project(.oz)?.volumeUnit, "oz")
    }

    func testTheLockScreenUndoSaysWhatWasLoggedInTheUnit() async throws {
        let mock = MockAPIClient(clock: { self.clockNow })
        var row = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: clockNow.addingTimeInterval(600), likely: clockNow.addingTimeInterval(1500), latest: clockNow.addingTimeInterval(2400))
        row.method = "bottle"; row.volumeMl = VolumeRange(min: 110, max: 130)
        mock.usePlan(PlanDTO(rows: [row], dayStart: at(7), createdAt: clockNow.addingTimeInterval(-3600)))
        let (store, _) = try await make(mock: mock)
        store.applyVolumeUnit(.oz)
        let runner = LockScreenActionRunner(store: store)
        guard case .undoable(let label, _, _, _)? = runner.run(LullActivityRequest(babyId: theo.id, action: .logBottle, rowId: "feed-1", amountMl: 118)) else { return XCTFail() }
        XCTAssertEqual(label, "Bottle logged · 4 oz")
    }

    // MARK: The Watch bridge

    func bridge(_ t: FakeWatchTransport, unit: VolumeUnit, signedIn: @escaping () -> Bool = { true }, payload: ComplicationPayload? = nil) -> PhoneWatchBridge {
        PhoneWatchBridge(transport: t, api: MockAPIClient(clock: { Date() }, seed: false), defaults: UserDefaults(suiteName: "lull.lul34.w.\(UUID().uuidString)")!,
                         appBuild: "1.1 (7)", isSignedIn: signedIn,
                         hints: { PhoneWatchBridge.Hints(activeBabyId: self.theo.id, lastMl: 118, lastMilk: "formula", lastLocation: "crib", volumeUnit: unit) },
                         clock: { self.clockNow }, complication: { payload }, wait: { _ in })
    }

    func testTheUnitRidesInTheOneApplicationContext() {
        let t = FakeWatchTransport()
        let b = bridge(t, unit: .oz)
        b.publishHints()
        XCTAssertEqual(t.contexts.last?["volumeUnit"] as? String, "oz")
        XCTAssertEqual(Set(t.contexts.last?.keys ?? [:].keys), ["activeBabyId", "lastMl", "lastMilk", "lastLocation", "signedIn", "snapshotUpdatedAt", "volumeUnit"])
        XCTAssertEqual(bridge(FakeWatchTransport(), unit: .ml).applicationContext()?["volumeUnit"] as? String, "ml")
    }

    func testTheUnitAndTheComplicationNeverClobberEachOther() throws {
        let face = ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: clockNow, phaseLabel: "Nap soon", updatedAt: clockNow, tint: .asleep,
                                        trackStart: clockNow, trackEnd: clockNow.addingTimeInterval(1800))
        let payload = ComplicationPayload(activeBabyId: theo.id, updatedAt: clockNow, babies: [ComplicationBabyEntry(id: theo.id, name: "Theo", snapshot: face)])
        let t = FakeWatchTransport(); t.isActivated = true
        let b = bridge(t, unit: .oz, payload: payload)
        b.publishComplication(); b.publishHints()
        let c = try XCTUnwrap(t.contexts.last)
        XCTAssertEqual(c["volumeUnit"] as? String, "oz")
        XCTAssertNotNil(c["complication"], "hints after the complication keep it")
        // and the complication payload itself holds no volume text
        let data = try XCTUnwrap(ComplicationStore.encodePayload(payload))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).lowercased().contains("volume"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(" oz"))
    }

    func testSignedOutCarriesNoUnit() throws {
        let t = FakeWatchTransport(); t.isActivated = true
        var signedIn = true
        let b = bridge(t, unit: .oz, signedIn: { signedIn })
        signedIn = false
        XCTAssertNil(b.applicationContext(), "no context at all when signed out")
        b.signedOut()
        let c = try XCTUnwrap(t.contexts.last)
        XCTAssertEqual(Set(c.keys), ["signedIn", "snapshotUpdatedAt"])
        XCTAssertNil(c["volumeUnit"])
    }

    func testTheWatchAuthMessageCarriesTheUnitToo() async {
        let t = FakeWatchTransport()
        let b = bridge(t, unit: .oz)
        await b.handle(["type": "requestAuth"])
        XCTAssertEqual(t.messages.first?["volumeUnit"] as? String, "oz")
    }

    // MARK: PR #275 review fixes

    /// R1: a total adds the bottles one by one at 0.1 oz, so it matches the bottles shown singly.
    func testOunceTotalsAddBottleByBottle() {
        XCTAssertEqual(VolumeUnit.sumOz(Array(repeating: 118, count: 6)), 24)
        XCTAssertEqual(VolumeUnit.sumOz(Array(repeating: 89, count: 8)), 24)
        XCTAssertEqual(VolumeUnit.sumOz(Array(repeating: 177, count: 5)), 30)
        XCTAssertEqual(VolumeUnit.oz.formatTotal(Array(repeating: 118, count: 6)), "24 oz")
        XCTAssertEqual(VolumeUnit.ml.formatTotal(Array(repeating: 118, count: 6)), "708 ml", "millilitres still add raw")
        XCTAssertEqual(VolumeUnit.oz.formatTotal([120, 120]), "8.2 oz")
    }

    func testHistoryHeaderAndTimelineSumPerBottle() {
        let day = at(0, 0)
        for (ml, n, text) in [(118.0, 6, "24 oz"), (89, 8, "24 oz"), (177, 5, "30 oz")] {
            let feeds = (0..<n).map { bottle(ml, at: at(6 + $0)) }
            let live = HistoryDay.events(on: day, in: feeds, calendar: cal)
            XCTAssertEqual(HistoryDay.counts(live, day: day, allEvents: feeds, plan: nil, calendar: cal, unit: .oz), "\(n) feeds (\(text))")
            XCTAssertEqual(TodayTimeline.summary(TodayTimeline.Totals(feeds), unit: .oz), "\(text) taken")
        }
    }

    func testStatsDaysAddBottleByBottle() {
        let events = (0..<6).map { bottle(118, at: at(6 + $0)) }
        let w = StatsEngine.window(containing: at(14, 15), boundary: .midnight, events: events, calendar: cal)
        let d = StatsEngine.day(w, events: events, now: at(14, 15), calendar: cal)
        XCTAssertEqual(d.milkMl, 708)
        XCTAssertEqual(d.milk(.oz), 24)
        XCTAssertEqual(d.milk(.ml), 708)
        XCTAssertEqual(StatsSelectionLegend.dayMilk(d, unit: .oz).title, "Total 24 oz")
        XCTAssertEqual(StatsSelectionLegend.dayMilk(d, unit: .oz).keys.map(\.label), ["Formula 24 oz"])
    }

    /// R1b: the Day view's Taken / offered tiles add per bottle too, so they agree with the milk total above them.
    func testTheDayTilesTakenAndOfferedAddBottleByBottle() {
        let events = (0..<6).map { i in
            EventDTO(id: UUID().uuidString.lowercased(), type: EventKind.bottle, start: at(6 + i), end: at(6 + i),
                     payload: ["takenMl": .number(118), "offeredMl": .number(133), "milk": .string("formula")], updatedAt: at(6 + i))
        }
        let w = StatsEngine.window(containing: at(14, 15), boundary: .midnight, events: events, calendar: cal)
        let d = StatsEngine.day(w, events: events, now: at(14, 15), calendar: cal)
        XCTAssertEqual(d.milk(.oz), 24)
        XCTAssertEqual(VolumeUnit.oz.formatShown(d.bottleTaken(.oz)), "24 oz", "708 ml in one go would read 23.9 oz")
        XCTAssertEqual(VolumeUnit.oz.formatShown(d.bottleOffered(.oz)), "27 oz", "6 x 4.5 oz")
        XCTAssertEqual(VolumeUnit.ml.formatShown(d.bottleTaken(.ml)), "708 ml")
        XCTAssertEqual(VolumeUnit.ml.formatShown(d.bottleOffered(.ml)), "798 ml")
        var byHand = StatsDay(start: at(0), end: at(0, day: 16), complete: true)
        byHand.bottleTakenMl = 118; byHand.bottleOfferedMl = 133
        XCTAssertEqual(byHand.bottleTaken(.oz), 4); XCTAssertEqual(byHand.bottleOffered(.oz), 4.5)
    }

    /// R4: a change too small to read in the unit is not shown ("▲ 0 oz").
    func testAnAverageBottleChangeNeverReadsAsZero() {
        XCTAssertNil(StatsCompare.bottleChange(1, unit: .oz))
        XCTAssertNil(StatsCompare.bottleChange(-1, unit: .oz))
        XCTAssertEqual(StatsCompare.bottleChange(15, unit: .oz), "0.5 oz")
        XCTAssertNil(StatsCompare.bottleChange(0.4, unit: .ml))
        XCTAssertEqual(StatsCompare.bottleChange(-12, unit: .ml), "12 ml")
    }

    /// R3: switching the unit rebuilds the prepare alerts that are already scheduled.
    func testAUnitChangeReschedulesThePrepareReminders() {
        let env = AppEnvironment.shared
        let before = env.prepareRescheduleCount
        env.volumeUnitChanged()
        XCTAssertEqual(env.prepareRescheduleCount, before + 1)
    }

    /// S2: "Log a 120 millilitre bottle", not "millilitres bottle".
    func testTheLogButtonLabelUsesTheSingularAdjective() {
        XCTAssertEqual(VolumeUnit.ml.spokenAdjective(120), "120 millilitre")
        XCTAssertEqual(VolumeUnit.oz.spokenAdjective(118), "4 fluid ounce")
        XCTAssertEqual(VolumeUnit.oz.spokenAdjective(133), "4.5 fluid ounce")
    }

    /// S3: stepping up an off-grid value near the top never lowers it.
    func testSteppingUpNearTheCapKeepsTheValue() {
        XCTAssertEqual(VolumeUnit.oz.stepped(996, by: 0.5), 996)
        XCTAssertEqual(VolumeUnit.oz.stepped(1000, by: 1), 1000)
        XCTAssertEqual(VolumeUnit.oz.stepped(495, by: 0.5, maxMl: 500), 495)
        XCTAssertEqual(VolumeUnit.oz.stepped(996, by: -0.5), 976, "stepping down still works")
    }

    /// S4: a plan that snaps to nothing has no amount.
    func testATinyOuncePlanHasNoAmount() {
        XCTAssertNil(VolumeUnit.oz.plannedAmountMl(min: 4, max: 6))
        XCTAssertEqual(VolumeUnit.oz.plannedAmountMl(min: 10, max: 12), 15)
        XCTAssertEqual(VolumeUnit.ml.plannedAmountMl(min: 4, max: 6), 5)
    }
}
