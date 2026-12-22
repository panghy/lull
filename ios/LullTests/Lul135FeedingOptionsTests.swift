import XCTest
import SwiftData
import SwiftUI
@testable import Lull

/// LUL-135 (PR 2 — App): Nursing + Pumped milk feeding chips, default Feed Log tab & bottle milk,
/// night-onboarding seed feed for bottle-only babies, volumeless seed bottle display & BottleFollowUp guard,
/// and `X-Lull-App-Version` HTTP header.
@MainActor final class Lul135FeedingOptionsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()
    var clockNow = Date()
    var containers: [ModelContainer] = []

    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!
    }

    override func setUp() async throws {
        Fmt.use24hOverride = false
    }

    override func tearDown() async throws {
        Fmt.use24hOverride = nil
        HTTPStub.requests = []
        HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (200, "{}") }
    }

    func makeStore(now: Date) throws -> (AppStore, MockAPIClient) {
        clockNow = now
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.lul135.\(UUID().uuidString)")!)
        return (store, mock)
    }

    func makeOnboarding(now: Date, feeding: Set<String>, adding: Bool = false) async throws -> (OnboardingModel, AppStore, MockAPIClient) {
        let (store, mock) = try makeStore(now: now)
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() }, adding: adding)
        m.baby.name = "Milo"; m.baby.pronoun = .he; m.baby.feeding = feeding
        m.baby.birthDate = now.addingTimeInterval(-14 * 86_400)
        m.step = .backfill
        return (m, store, mock)
    }

    func makePrefs() -> LogPrefs {
        LogPrefs(defaults: UserDefaults(suiteName: "lull.lul135.prefs.\(UUID().uuidString)")!)
    }

    // MARK: 1. Feeding chips, legacy round-trip, wrapping layout & MockAPIClient

    func testFeedingChipDefinitionsOrderLabelsAndVoiceOver() {
        let options = BabyCardFields.feedingOptions
        XCTAssertEqual(options, [
            BabyCardFields.FeedingOption(id: "breast", label: "Nursing", spokenLabel: "Nursing"),
            BabyCardFields.FeedingOption(id: "pumped", label: "Pumped milk", spokenLabel: "Pumped milk, by bottle"),
            BabyCardFields.FeedingOption(id: "formula", label: "Formula", spokenLabel: "Formula"),
            BabyCardFields.FeedingOption(id: "solids", label: "Solids", spokenLabel: "Solids"),
        ])
        XCTAssertEqual(BabyCardFields.feedingHint, "Pick all that apply.")
    }

    func testLegacyBreastBabyRoundTripsAsBreastWireID() {
        let now = at(9, 12, 0)
        let legacy = BabyDTO(id: "b-legacy", name: "Milo", birthDate: "2026-09-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
        let draft = BabyDraft(baby: legacy, now: now, calendar: cal)
        XCTAssertEqual(draft.feeding, ["breast"], "legacy ['breast'] shows Nursing checked")
        XCTAssertEqual(draft.fields(calendar: cal).feedingTypes, ["breast"], "saves back as ['breast']")
    }

    func testMockAPIClientAcceptsPumpedAndRejectsUnknown() async throws {
        let mock = MockAPIClient(clock: { self.at(9, 12, 0) }, seed: false)
        let pumpedOnly = try await mock.updateBaby(BabyFields(name: "Milo", birthDate: "2026-09-01", dueDate: nil, feedingTypes: ["pumped"], pronoun: .he))
        XCTAssertEqual(pumpedOnly.feedingTypes, ["pumped"])

        let allFour = try await mock.updateBaby(BabyFields(name: "Milo", birthDate: "2026-09-01", dueDate: nil,
                                                           feedingTypes: ["breast", "pumped", "formula", "solids"], pronoun: .he))
        XCTAssertEqual(Set(allFour.feedingTypes), ["breast", "pumped", "formula", "solids"])

        do {
            _ = try await mock.updateBaby(BabyFields(name: "Milo", birthDate: "2026-09-01", dueDate: nil, feedingTypes: ["juice"], pronoun: .he))
            XCTFail("unknown feeding type must be rejected")
        } catch APIError.server(let code, _) {
            XCTAssertEqual(code, 400)
        }
    }

    func testWrappingLayoutRowsAcrossPhoneIPadAndAX5Widths() {
        let widths: [CGFloat] = [90, 126, 92, 78]
        XCTAssertEqual(StatsFlow.layoutRows(widths: widths, maxWidth: 327, spacing: 10), [[0, 1], [2, 3]], "iPhone SE: 2 rows")
        XCTAssertEqual(StatsFlow.layoutRows(widths: widths, maxWidth: 354, spacing: 10), [[0, 1, 2], [3]], "iPhone 17 Pro: 2 rows")
        XCTAssertEqual(StatsFlow.layoutRows(widths: widths, maxWidth: 600, spacing: 10), [[0, 1, 2, 3]], "iPad: 1 row")
        let ax5Widths: [CGFloat] = [200, 327, 200, 170]
        XCTAssertEqual(StatsFlow.layoutRows(widths: ax5Widths, maxWidth: 327, spacing: 10), [[0], [1], [2], [3]], "AX5 on SE: one chip per row")
    }

    func testStatsFlowLayoutRowsHandlesRetinaFractionalWidthsWithoutRewrapping() {
        let spacing: CGFloat = 10
        let pair: [CGFloat] = [60.333333333333336, 64.33333333333333]
        let pairSum = pair.reduce(0, +) + spacing * CGFloat(pair.count - 1)
        XCTAssertEqual(StatsFlow.layoutRows(widths: pair, maxWidth: pairSum, spacing: spacing), [[0, 1]],
                       "3x Retina fractional pair must stay on 1 row at its summed width")

        let triple: [CGFloat] = [60.0, 64.66666666666667, 60.333333333333336]
        let tripleSum = triple.reduce(0, +) + spacing * CGFloat(triple.count - 1)
        XCTAssertEqual(StatsFlow.layoutRows(widths: triple, maxWidth: tripleSum, spacing: spacing), [[0, 1, 2]],
                       "3x Retina fractional triple must stay on 1 row at its summed width")
    }

    // MARK: 2. Default Log tab & bottle milk

    func testOpeningKindFollowsFeedingTypesAndRunningTimerWins() {
        // Running timer ALWAYS wins
        for types in [[], ["breast"], ["pumped"], ["formula"], ["pumped", "formula"], ["breast", "pumped", "formula"]] {
            XCTAssertEqual(LogPrefs.openingKind(feedRunning: true, last: .bottle, feedingTypes: types), .breast, "running timer wins for \(types)")
            XCTAssertEqual(LogPrefs.openingKind(feedRunning: true, last: .breast, feedingTypes: types), .breast, "running timer wins for \(types)")
        }

        // Nursing only -> .breast (even if last was .bottle)
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .bottle, feedingTypes: ["breast"]), .breast)
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .bottle, feedingTypes: ["breast", "solids"]), .breast)

        // Bottle only -> .bottle (even if last was .breast)
        for types in [["pumped"], ["pumped", "solids"], ["formula"], ["formula", "solids"], ["pumped", "formula"], ["pumped", "formula", "solids"]] {
            XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .breast, feedingTypes: types), .bottle, "bottle-only \(types)")
            XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .bottle, feedingTypes: types), .bottle, "bottle-only \(types)")
        }

        // Mixed, solids-only, or empty -> last
        for types in [["breast", "pumped"], ["breast", "formula"], ["breast", "pumped", "formula"], ["solids"], []] {
            XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .breast, feedingTypes: types), .breast, "last=.breast for \(types)")
            XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .bottle, feedingTypes: types), .bottle, "last=.bottle for \(types)")
        }

        // Backward-compatible 2-arg form
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .bottle), .bottle)
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: .breast), .breast)
    }

    func testOpeningMilkFollowsFeedingTypesAndDistinguishesUnsetPref() {
        let prefs = makePrefs()
        XCTAssertNil(prefs.savedLastMilk, "unset before any bottle is logged")
        XCTAssertEqual(prefs.lastMilk, "formula", "existing fallback unchanged")

        // Pumped only (no formula) -> breast milk
        for types in [["pumped"], ["pumped", "solids"], ["breast", "pumped"]] {
            XCTAssertEqual(LogPrefs.openingMilk(last: nil, feedingTypes: types), "breast milk", "\(types) nil")
            XCTAssertEqual(LogPrefs.openingMilk(last: "formula", feedingTypes: types), "breast milk", "\(types) overrides formula")
            XCTAssertEqual(LogPrefs.openingMilk(last: "breast milk", feedingTypes: types), "breast milk", "\(types) breast milk")
        }

        // Formula only (no pumped) -> formula
        for types in [["formula"], ["formula", "solids"], ["breast", "formula"]] {
            XCTAssertEqual(LogPrefs.openingMilk(last: nil, feedingTypes: types), "formula", "\(types) nil")
            XCTAssertEqual(LogPrefs.openingMilk(last: "breast milk", feedingTypes: types), "formula", "\(types) overrides breast milk")
            XCTAssertEqual(LogPrefs.openingMilk(last: "formula", feedingTypes: types), "formula", "\(types) formula")
        }

        // Both pumped and formula -> saved lastMilk if previously logged, else breast milk
        for types in [["pumped", "formula"], ["breast", "pumped", "formula"]] {
            XCTAssertEqual(LogPrefs.openingMilk(last: nil, feedingTypes: types), "breast milk", "\(types) unset defaults to breast milk")
            XCTAssertEqual(LogPrefs.openingMilk(last: "formula", feedingTypes: types), "formula", "\(types) respects saved formula")
            XCTAssertEqual(LogPrefs.openingMilk(last: "breast milk", feedingTypes: types), "breast milk", "\(types) respects saved breast milk")
        }

        // Neither pumped nor formula -> last ?? "formula"
        for types in [["breast"], ["solids"], []] {
            XCTAssertEqual(LogPrefs.openingMilk(last: nil, feedingTypes: types), "formula", "\(types) unset defaults to formula")
            XCTAssertEqual(LogPrefs.openingMilk(last: "breast milk", feedingTypes: types), "breast milk", "\(types) respects saved breast milk")
            XCTAssertEqual(LogPrefs.openingMilk(last: "formula", feedingTypes: types), "formula", "\(types) respects saved formula")
        }

        // Once saved, savedLastMilk reflects it
        prefs.lastMilk = "formula"
        XCTAssertEqual(prefs.savedLastMilk, "formula")
        XCTAssertEqual(LogPrefs.openingMilk(last: prefs.savedLastMilk, feedingTypes: ["pumped", "formula"]), "formula")
    }

    func testFeedEntryInitialSelectionLetsRunningTimerAndPrefillWin() {
        let prefs = makePrefs()
        let now = at(9, 14, 0)
        let predBottle = FeedPrediction(id: "f1", method: .bottle, earliest: now, likely: now, latest: now, isDueNow: true, at: now)
        let bottlePrefill = FeedPrefill(prediction: predBottle, now: now, lastMilk: "formula", suggestedSide: nil)

        // Running timer beats bottle-only baby and bottle prefill
        let running = FeedEntry.initialSelection(feedRunning: true, prefill: bottlePrefill, prefs: prefs, feedingTypes: ["pumped"])
        XCTAssertEqual(running.kind, .breast)

        // Prefill beats nursing-only baby
        let prefilled = FeedEntry.initialSelection(feedRunning: false, prefill: bottlePrefill, prefs: prefs, feedingTypes: ["breast"])
        XCTAssertEqual(prefilled.kind, .bottle)
        XCTAssertEqual(prefilled.milk, "formula")

        // No running timer, no prefill -> feedingTypes apply
        let pumped = FeedEntry.initialSelection(feedRunning: false, prefill: nil, prefs: prefs, feedingTypes: ["pumped"])
        XCTAssertEqual(pumped.kind, .bottle)
        XCTAssertEqual(pumped.milk, "breast milk")

        let both = FeedEntry.initialSelection(feedRunning: false, prefill: nil, prefs: prefs, feedingTypes: ["pumped", "formula"])
        XCTAssertEqual(both.kind, .bottle)
        XCTAssertEqual(both.milk, "breast milk", "unset lastMilk defaults to breast milk when both pumped and formula")

        prefs.lastMilk = "formula"
        let bothAfterFormula = FeedEntry.initialSelection(feedRunning: false, prefill: nil, prefs: prefs, feedingTypes: ["pumped", "formula"])
        XCTAssertEqual(bothAfterFormula.kind, .bottle)
        XCTAssertEqual(bothAfterFormula.milk, "formula")
    }

    func testOneTapPredictedBottleDefaultsToBreastMilkForPumpedOnlyBaby() throws {
        let now = at(9, 14, 0)
        let pumped = BabyDTO(id: "b-pumped", name: "Milo", birthDate: "2026-11-25", dueDate: nil, feedingTypes: ["pumped"], pronoun: "he")

        // AppStore.logPredicted: current pumped-only baby with no prior bottle logged
        let (store, _) = try makeStore(now: now)
        store.setBaby(pumped)
        XCTAssertNil(store.prefs.savedLastMilk, "no prior bottle logged")
        let pred = FeedPrediction(id: "feed-1", method: .bottle, earliest: at(9, 13, 45), likely: at(9, 14, 0), latest: at(9, 14, 30),
                                  volume: VolumeRange(min: 120, max: 120), isDueNow: true, at: now)
        let logged = try XCTUnwrap(store.logPredicted(pred))
        XCTAssertEqual(logged.type, EventKind.bottle)
        XCTAssertEqual(logged.payload["milk"], .string("breast_milk"), "logPredicted defaults to breast_milk for pumped-only baby")

        // AppStore.logPredictedBottle: current pumped-only baby with no prior bottle logged
        let (scopedStore, _) = try makeStore(now: now)
        scopedStore.setBaby(pumped)
        XCTAssertNil(scopedStore.prefs.savedLastMilk)
        let currentBottle = try XCTUnwrap(scopedStore.logPredictedBottle(rowId: "feed-1", amountMl: 120, forBaby: pumped.id))
        XCTAssertEqual(currentBottle.type, EventKind.bottle)
        XCTAssertEqual(currentBottle.payload["milk"], .string("breast_milk"),
                       "logPredictedBottle defaults to breast_milk for current pumped-only baby")

        // AppStore.logPredictedBottle: non-current pumped-only sibling when active baby is formula-only
        let (multiStore, _) = try makeStore(now: now)
        let formulaBaby = BabyDTO(id: "b-formula", name: "Nora", birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")
        multiStore.applyBabies([formulaBaby, pumped])
        XCTAssertEqual(multiStore.currentBabyID, formulaBaby.id)
        XCTAssertNil(multiStore.prefs.savedLastMilk)
        let siblingBottle = try XCTUnwrap(multiStore.logPredictedBottle(rowId: "feed-2", amountMl: 110, forBaby: pumped.id))
        XCTAssertEqual(siblingBottle.type, EventKind.bottle)
        XCTAssertEqual(siblingBottle.payload["milk"], .string("breast_milk"),
                       "logPredictedBottle uses target baby's feedingTypes for non-current pumped-only sibling")
    }

    // MARK: 3. Night-onboarding seed feed

    func testSeedFeedSpecCoversEveryCombination() {
        // Breast in any combo -> feed_breast, empty payload
        for types in [["breast"], ["breast", "formula"], ["breast", "pumped"], ["breast", "pumped", "formula"], ["breast", "solids"]] {
            let spec = OnboardingModel.seedFeedSpec(for: types)
            XCTAssertEqual(spec.type, EventKind.breast, "\(types)")
            XCTAssertTrue(spec.payload.isEmpty, "\(types) has empty payload")
        }

        // Pumped only -> feed_bottle + breast_milk, no ml
        for types in [["pumped"], ["pumped", "solids"]] {
            let spec = OnboardingModel.seedFeedSpec(for: types)
            XCTAssertEqual(spec.type, EventKind.bottle, "\(types)")
            XCTAssertEqual(spec.payload, ["milk": .string("breast_milk")], "\(types)")
            XCTAssertNil(spec.payload["offeredMl"])
            XCTAssertNil(spec.payload["takenMl"])
        }

        // Formula only -> feed_bottle + formula, no ml
        for types in [["formula"], ["formula", "solids"]] {
            let spec = OnboardingModel.seedFeedSpec(for: types)
            XCTAssertEqual(spec.type, EventKind.bottle, "\(types)")
            XCTAssertEqual(spec.payload, ["milk": .string("formula")], "\(types)")
            XCTAssertNil(spec.payload["offeredMl"])
            XCTAssertNil(spec.payload["takenMl"])
        }

        // Both pumped and formula -> feed_bottle + empty payload (no milk, no ml)
        for types in [["pumped", "formula"], ["pumped", "formula", "solids"]] {
            let spec = OnboardingModel.seedFeedSpec(for: types)
            XCTAssertEqual(spec.type, EventKind.bottle, "\(types)")
            XCTAssertTrue(spec.payload.isEmpty, "\(types) must not guess milk")
        }

        // Neither -> feed_breast, empty payload
        for types in [["solids"], []] {
            let spec = OnboardingModel.seedFeedSpec(for: types)
            XCTAssertEqual(spec.type, EventKind.breast, "\(types)")
            XCTAssertTrue(spec.payload.isEmpty, "\(types)")
        }
    }

    func testNightBackfillWritesSeedFeedMatchingBabyFeedingTypes() async throws {
        let cases: [(feeding: Set<String>, expectedType: String, expectedPayload: [String: JSONValue])] = [
            (["breast"], EventKind.breast, [:]),
            (["breast", "formula"], EventKind.breast, [:]),
            (["breast", "pumped", "formula"], EventKind.breast, [:]),
            (["pumped"], EventKind.bottle, ["milk": .string("breast_milk")]),
            (["formula"], EventKind.bottle, ["milk": .string("formula")]),
            (["pumped", "formula"], EventKind.bottle, [:]),
        ]

        for c in cases {
            let (m, store, _) = try await makeOnboarding(now: at(9, 2, 0), feeding: c.feeding)
            m.chooseNight(.asleep); m.setDownAt(at(9, 1, 30))
            m.setLastFeed(at(9, 1, 10))
            let ok = await m.writeBackfill()
            XCTAssertTrue(ok, "writeBackfill succeeded for \(c.feeding)")
            let feeds = store.events.filter { $0.type == EventKind.breast || $0.type == EventKind.bottle }
            XCTAssertEqual(feeds.count, 1, "one seed feed for \(c.feeding)")
            let f = try XCTUnwrap(feeds.first)
            XCTAssertEqual(f.type, c.expectedType, "type for \(c.feeding)")
            XCTAssertEqual(f.payload, c.expectedPayload, "payload for \(c.feeding)")
            XCTAssertEqual(f.start, at(9, 1, 10))
            XCTAssertEqual(f.end, at(9, 1, 10))
            XCTAssertNil(f.payload["offeredMl"], "never sets offeredMl for \(c.feeding)")
            XCTAssertNil(f.payload["takenMl"], "never sets takenMl for \(c.feeding)")
            XCTAssertNil(store.runningFeedEvent)
        }
    }

    func testNightBackfillFallsBackToStoreBabyFeedingTypesWhenDraftIsEmpty() async throws {
        let (m, store, mock) = try await makeOnboarding(now: at(9, 2, 0), feeding: [])
        store.setBaby(BabyDTO(id: mock.baby.id, name: "Milo", birthDate: "2026-11-25", dueDate: nil, feedingTypes: ["pumped"], pronoun: "he"))
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0))
        m.setLastFeed(at(9, 1, 10))
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        let bottles = store.events.filter { $0.type == EventKind.bottle }
        XCTAssertEqual(bottles.count, 1)
        XCTAssertEqual(bottles.first?.payload, ["milk": .string("breast_milk")])
    }

    func testNightBackfillRestartDedupesSeedBottle() async throws {
        let (m, store, mock) = try await makeOnboarding(now: at(9, 2, 0), feeding: ["pumped", "formula"])
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0))
        m.setLastFeed(at(9, 1, 10))
        _ = await m.writeBackfill()
        store.clearBackfillDoneForTests()

        let registrar = DeviceRegistrar(api: mock)
        let again = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                    registerDevice: { await registrar.registerManifest() })
        again.baby.name = "Milo"; again.baby.pronoun = .he; again.baby.feeding = ["pumped", "formula"]
        again.baby.birthDate = at(9, 2, 0).addingTimeInterval(-14 * 86_400)
        again.step = .backfill
        again.chooseNight(.asleep); again.setDownAt(at(8, 20, 0)); again.setLastFeed(at(9, 1, 10))
        _ = await again.writeBackfill()

        let bottles = store.events.filter { $0.type == EventKind.bottle }
        XCTAssertEqual(bottles.count, 1, "seed bottle must not be duplicated on restart")
    }

    // MARK: 4. BottleFollowUp guard & History row display for seed bottles

    func testBottleFollowUpNeverTriggersForVolumelessSeedBottles() {
        let now = at(9, 2, 0)
        let payloads: [[String: JSONValue]] = [
            [:],
            ["milk": .string("breast_milk")],
            ["milk": .string("formula")],
        ]
        for p in payloads {
            let e = EventDTO(type: EventKind.bottle, start: now, end: now, payload: p, updatedAt: now)
            XCTAssertNil(BottleFollowUp.bottle(events: [e], now: now, loggedHere: { _ in now }),
                         "volumeless seed bottle with payload \(p) must never trigger BottleFollowUp")
        }
    }

    func testHistoryAndRingDisplayVolumelessSeedBottlesCleanly() throws {
        let t = at(9, 1, 10)
        let noMilk = EventDTO(id: "seed-1", type: EventKind.bottle, start: t, end: t, payload: [:], updatedAt: t)
        XCTAssertEqual(EventText.title(noMilk), "Bottle")
        XCTAssertEqual(EventText.detail(noMilk), "", "no-milk, no-ml seed bottle has empty detail so History shows 'Bottle' alone")
        XCTAssertEqual(HistoryRowText.detail(noMilk, baby: .they, calendar: cal), "")
        XCTAssertEqual(HistoryDay.feedSummary([noMilk], day: t, calendar: cal), "1 feed", "no '0 ml' in day summary")
        XCTAssertEqual(WidgetSnapshotBuilder.feedLabel(noMilk), "Bottle")
        let noMilkEntry = try XCTUnwrap(DayRingModel.Entry(event: noMilk))
        let noMilkRow = RingEntryText.row(noMilkEntry, calendar: cal)
        XCTAssertEqual(noMilkRow.title, "Bottle")
        XCTAssertEqual(noMilkRow.detail, "")

        let breastMilk = EventDTO(id: "seed-2", type: EventKind.bottle, start: t, end: t, payload: ["milk": .string("breast_milk")], updatedAt: t)
        XCTAssertEqual(EventText.title(breastMilk), "Bottle")
        XCTAssertEqual(EventText.detail(breastMilk), "breast milk")
        XCTAssertEqual(HistoryRowText.detail(breastMilk, baby: .they, calendar: cal), "breast milk")
        let bmEntry = try XCTUnwrap(DayRingModel.Entry(event: breastMilk))
        XCTAssertEqual(RingEntryText.row(bmEntry, calendar: cal).detail, "breast milk")

        let formula = EventDTO(id: "seed-3", type: EventKind.bottle, start: t, end: t, payload: ["milk": .string("formula")], updatedAt: t)
        XCTAssertEqual(EventText.detail(formula), "formula")
    }

    // MARK: 5. X-Lull-App-Version header

    private func stubbedClient(appVersion: String?) -> HTTPAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStub.self]
        HTTPStub.requests = []; HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (200, Fixtures.syncPage(events: [], cursor: "1", hasMore: false)) }
        return HTTPAPIClient(base: URL(string: "https://lull.test/api")!, session: URLSession(configuration: config),
                             tokenProvider: { "tok" }, appVersion: appVersion)
    }

    func testHTTPAPIClientSendsAppVersionHeaderWhenConfigured() async throws {
        XCTAssertEqual(HTTPAPIClient.appVersionHeader, "X-Lull-App-Version")
        let api = stubbedClient(appVersion: "1.1")
        _ = try await api.sync(since: nil, limit: 10)
        XCTAssertEqual(HTTPStub.requests.first?.request.value(forHTTPHeaderField: "X-Lull-App-Version"), "1.1")

        // Streamed chat also sends X-Lull-App-Version
        HTTPStub.requests = []
        HTTPStub.headers = ["Content-Type": "text/event-stream; charset=utf-8"]
        HTTPStub.respond = { _, _ in (200, "event: done\ndata: {\"turn\":{\"messages\":[]}}\n\n") }
        for try await _ in api.streamChat("hi") {}
        XCTAssertEqual(HTTPStub.requests.first?.request.value(forHTTPHeaderField: "X-Lull-App-Version"), "1.1")
    }

    func testHTTPAPIClientOmitsAppVersionHeaderWhenNilOrBlank() async throws {
        let nilClient = stubbedClient(appVersion: nil)
        _ = try await nilClient.sync(since: nil, limit: 10)
        XCTAssertNil(HTTPStub.requests.first?.request.value(forHTTPHeaderField: HTTPAPIClient.appVersionHeader))

        let blankClient = stubbedClient(appVersion: "   ")
        _ = try await blankClient.sync(since: nil, limit: 10)
        XCTAssertNil(HTTPStub.requests.first?.request.value(forHTTPHeaderField: HTTPAPIClient.appVersionHeader))
    }

    func testHTTPAPIClientOmitsAppVersionHeaderOnTelemetry() async throws {
        let api = stubbedClient(appVersion: "1.1")
        HTTPStub.requests = []
        HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (204, "") }
        let payload = TelemetryPayload(anonId: "anon-1", event: "onboarding_started", properties: [:], appVersion: "1.1", osVersion: "iOS 18.0")
        try await api.sendTelemetry(payload)
        let req = try XCTUnwrap(HTTPStub.requests.first?.request)
        XCTAssertNil(req.value(forHTTPHeaderField: HTTPAPIClient.appVersionHeader))
    }
}
