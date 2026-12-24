import SwiftData
import SwiftUI
import XCTest
@testable import Lull

/// LUL-173: Bottle sheet Option A ("He/She/They didn't finish" moves into the Amount card with
/// Breast milk | Formula at top, width-adaptive compact Offered + drank rows directly together
/// with >= 44×44 pt hit areas on 17 Pro, SE, and Folded Duo, presets setting Offered when ON,
/// and xxxLarge / AX stacked fallback) and Edit sheet parity.
@MainActor final class Lul173BottleSheetOptionATests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul173BottleSheetOptionATests.swift", with: "")
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var clockNow = Date()
    var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOfFile: Self.root + path, encoding: .utf8)
    }

    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    private func eventFormBottleSection(_ eventForm: String) throws -> String {
        let fields = try section(eventForm, from: "@ViewBuilder private var fields", to: "private func minutesRow")
        return try section(fields, from: "case EventKind.bottle:", to: "case EventKind.breast:")
    }

    private func makeStore(pronoun: String = "he", unit: VolumeUnit = .ml) async throws -> AppStore {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        mock.volumeUnit = unit
        mock.baby = BabyDTO(
            id: "9b1d2c3e-0000-4000-8000-0000000000b1",
            name: "Theo",
            birthDate: "2026-05-12",
            dueDate: nil,
            feedingTypes: ["breast", "formula"],
            pronoun: pronoun
        )
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul173.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    private func render(
        _ view: some View,
        settled ids: [String],
        device: LayoutHarness.Device,
        typeSize: DynamicTypeSize? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> LayoutHarness {
        let h = try LayoutHarness(view, device: device, typeSize: typeSize)
        harness = h
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "\(device.name) settled with \(ids): \(h.frames)", file: file, line: line)
        return h
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    private struct EventFormHost: View {
        @State var draft: EventDraft
        let now: Date
        var unit: VolumeUnit = .ml

        var body: some View {
            EventForm(draft: $draft, now: now, allowTypeChange: false, unit: unit)
        }
    }

    private func unfinishedBottleEvent(taken: Double = 120, offered: Double = 150, milk: String = "formula") -> EventDTO {
        EventDTO(
            id: "b0000000-0000-4000-8000-000000000173",
            type: EventKind.bottle,
            start: clockNow.addingTimeInterval(-3600),
            end: clockNow.addingTimeInterval(-3600),
            payload: ["milk": .string(milk), "offeredMl": .number(offered), "takenMl": .number(taken)],
            updatedAt: clockNow.addingTimeInterval(-3600)
        )
    }

    // MARK: 1. Toggle ON geometry: Offered sits directly above drank, nothing between them (Log + Edit)

    func testLogSheetToggleOnPlacesOfferedDirectlyAboveDrankInCompactRows() async throws {
        let store = try await makeStore(pronoun: "he", unit: .ml)
        let view = FeedEntry(store: store, close: {}, debugBottleMl: 130, debugOffered: 150, debugUnfinished: true, debugMilk: "breast milk")
        let h = try await render(
            view,
            settled: ["card.content.feed", "bottle.milk", "bottle.offered", "bottle.drank", "bottle.presets", "bottle.didntFinish", "bottle.when",
                      "offered.minus", "offered.plus", "ml.minus", "ml.plus"],
            device: .iPhone17Pro,
            typeSize: .large
        )
        let card = h.frame("card.content.feed")
        let milk = h.frame("bottle.milk")
        let offered = h.frame("bottle.offered")
        let drank = h.frame("bottle.drank")
        let presets = h.frame("bottle.presets")
        let toggle = h.frame("bottle.didntFinish")
        let when = h.frame("bottle.when")
        let offeredMinus = h.frame("offered.minus")
        let offeredPlus = h.frame("offered.plus")
        let mlMinus = h.frame("ml.minus")
        let mlPlus = h.frame("ml.plus")
        let offeredTitle = h.frames["offered.title"]
        let offeredValue = h.frames["offered.value"]
        let drankTitle = h.frames["ml.title"]
        let drankValue = h.frames["ml.value"]
        let leftover = h.frames["bottle.leftover"]
        await closeHarness()

        XCTAssertLessThan(milk.maxY, offered.minY + 1, "Breast milk | Formula must sit above Offered (milk=\(milk), offered=\(offered))")
        XCTAssertLessThanOrEqual(offered.maxY, drank.minY + 1, "Offered must sit directly above drank (offered=\(offered), drank=\(drank))")
        XCTAssertLessThan(drank.minY - offered.maxY, 24, "Nothing may sit between Offered and drank (gap=\(drank.minY - offered.maxY))")
        XCTAssertLessThanOrEqual(drank.maxY, presets.minY + 1, "Presets must sit below drank (drank=\(drank), presets=\(presets))")
        XCTAssertLessThanOrEqual(presets.maxY, toggle.minY + 1, "Didn't-finish toggle must sit at the bottom of the Amount card (presets=\(presets), toggle=\(toggle))")
        XCTAssertLessThanOrEqual(toggle.maxY, when.minY + 1, "When card must sit below the Amount card's toggle (toggle=\(toggle), when=\(when))")

        // Compact side-by-side rows on iPhone 17 Pro default size: label and value sit on the same row.
        let oTitle = try XCTUnwrap(offeredTitle, "Offered row must expose offered.title")
        let oValue = try XCTUnwrap(offeredValue, "Offered row must expose offered.value")
        let dTitle = try XCTUnwrap(drankTitle, "Drank row must expose ml.title")
        let dValue = try XCTUnwrap(drankValue, "Drank row must expose ml.value")
        XCTAssertEqual(oTitle.midY, oValue.midY, accuracy: 8, "Offered compact row puts label beside value (title=\(oTitle), value=\(oValue))")
        XCTAssertLessThan(oTitle.maxX, oValue.minX, "Offered label stays left of value")
        XCTAssertEqual(dTitle.midY, dValue.midY, accuracy: 8, "Drank compact row puts label beside value (title=\(dTitle), value=\(dValue))")
        XCTAssertLessThan(dTitle.maxX, dValue.minX, "Drank label stays left of value")

        // iPhone 17 Pro (322 pt inner) uses 46–48 pt compact circles (strictly >= 44×44 pt hit area, matching mockup)
        // and roomy readout width (>= 110 pt) so 32 pt serif does not shrink.
        for (name, btn) in [("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
            XCTAssertGreaterThanOrEqual(btn.width, 46, "17 Pro \(name) width >= 46 pt (got \(btn))")
            XCTAssertLessThanOrEqual(btn.width, 50, "17 Pro \(name) stays compact circle <= 50 pt (got \(btn))")
            XCTAssertGreaterThanOrEqual(btn.height, 46, "17 Pro \(name) height >= 46 pt (got \(btn))")
            XCTAssertLessThanOrEqual(btn.height, 50, "17 Pro \(name) stays compact circle <= 50 pt (got \(btn))")
        }
        XCTAssertGreaterThanOrEqual(oValue.width, 110, "17 Pro Offered readout gets >= 110 pt for 32 pt serif (got \(oValue))")
        XCTAssertGreaterThanOrEqual(dValue.width, 110, "17 Pro Drank readout gets >= 110 pt for 32 pt serif (got \(dValue))")

        // Leftover caption sits directly beneath drank and above presets when offered > ml.
        let caption = try XCTUnwrap(leftover, "Leftover caption must show when offered > ml")
        XCTAssertLessThanOrEqual(drank.maxY, caption.minY + 1, "Leftover caption sits below drank")
        XCTAssertLessThanOrEqual(caption.maxY, presets.minY + 1, "Leftover caption sits above presets")

        // Zero horizontal clipping inside the card.
        for (name, rect) in [("milk", milk), ("offered", offered), ("drank", drank), ("presets", presets), ("toggle", toggle), ("leftover", caption),
                             ("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
            XCTAssertGreaterThanOrEqual(rect.minX, card.minX - 1, "\(name) clips leading edge: \(rect) vs \(card)")
            XCTAssertLessThanOrEqual(rect.maxX, card.maxX + 1, "\(name) clips trailing edge: \(rect) vs \(card)")
        }
    }

    func testEditSheetToggleOnPlacesOfferedDirectlyAboveDrankWithMilkTopAndToggleBottom() async throws {
        let draft = EventDraft(event: unfinishedBottleEvent(taken: 120, offered: 150, milk: "breast_milk"))
        let h = try await render(
            EventFormHost(draft: draft, now: clockNow, unit: .ml),
            settled: ["editBottle.milk", "editBottle.offered", "editBottle.drank", "editBottle.didntFinish"],
            device: .iPhone17Pro,
            typeSize: .large
        )
        let milk = h.frame("editBottle.milk")
        let offered = h.frame("editBottle.offered")
        let drank = h.frame("editBottle.drank")
        let toggle = h.frame("editBottle.didntFinish")
        await closeHarness()

        XCTAssertLessThan(milk.maxY, offered.minY + 1, "Edit sheet: Milk must sit at top above Offered (milk=\(milk), offered=\(offered))")
        XCTAssertLessThanOrEqual(offered.maxY, drank.minY + 1, "Edit sheet: Offered must sit directly above drank (offered=\(offered), drank=\(drank))")
        XCTAssertLessThanOrEqual(drank.maxY, toggle.minY + 1, "Edit sheet: Didn't-finish toggle must sit at the bottom below drank (drank=\(drank), toggle=\(toggle))")
    }

    // MARK: 2. Bidirectional drank <= offered clamp on BOTH screens (stepping + presets)

    func testEditDraftClampsBidirectionallyInMlAndOz() {
        var mlDraft = EventDraft(event: unfinishedBottleEvent(taken: 145, offered: 150))
        mlDraft.stepTaken(by: 1)
        XCTAssertEqual(mlDraft.ml, "150", "Stepping taken up reaches offered")
        mlDraft.stepTaken(by: 1)
        XCTAssertEqual(mlDraft.ml, "150", "Stepping taken up must clamp at offered (150 ml)")
        mlDraft.stepTaken(byDelta: 5, unit: .ml)
        XCTAssertEqual(mlDraft.ml, "150", "stepTaken(byDelta:unit:) must clamp at offered")

        mlDraft.ml = "120"
        mlDraft.offered = "125"
        mlDraft.stepOffered(by: -1)
        XCTAssertEqual(mlDraft.offered, "120", "Stepping offered down reaches taken")
        mlDraft.stepOffered(by: -1)
        XCTAssertEqual(mlDraft.offered, "120", "Stepping offered down must clamp at taken (120 ml)")
        mlDraft.stepOffered(byDelta: -5, unit: .ml)
        XCTAssertEqual(mlDraft.offered, "120", "stepOffered(byDelta:unit:) must clamp at taken")

        // Ounces (half-ounce and 1-ounce deltas)
        var ozDraft = EventDraft(event: unfinishedBottleEvent(taken: 118, offered: 133)) // 4 oz / 4.5 oz
        ozDraft.stepTaken(byDelta: 1, unit: .oz)
        XCTAssertEqual(ozDraft.ml, "133", "Stepping taken up +1 oz must clamp at offered (133 ml)")
        ozDraft.ml = "118"
        ozDraft.stepOffered(byDelta: -1, unit: .oz)
        XCTAssertEqual(ozDraft.offered, "118", "Stepping offered down -1 oz must clamp at taken (118 ml)")
    }

    func testLogSheetClampsBidirectionallyInSourceWiring() throws {
        let logSheet = try source("Lull/Log/LogSheet.swift")
        let bottle = try section(logSheet, from: "// MARK: Bottle", to: "struct BottleStepper")
        XCTAssertFalse(bottle.contains("Button { ml = p; if offered < p { offered = p } }"), "Presets must route through Option A state (sets offered & clamps drank when ON)")
        XCTAssertTrue(bottle.contains("stepOffered") && bottle.contains("stepDrank"), "Log sheet bottle must clamp offered and drank via dedicated step methods")
    }

    // MARK: 3. Turning toggle ON moves existing amount to Offered and starts drank equal to Offered

    func testTurningToggleOnMovesExistingAmountToOfferedOnBothScreens() throws {
        let logSheet = try source("Lull/Log/LogSheet.swift")
        let bottle = try section(logSheet, from: "// MARK: Bottle", to: "struct BottleStepper")
        XCTAssertFalse(bottle.contains("offered = max(offered, ml)"), "Turning toggle ON must move existing amount to Offered (not keep stale higher offered)")
        XCTAssertTrue(bottle.contains("toggleUnfinished"), "Log sheet toggle must delegate to toggleUnfinished(on:)")

        let eventForm = try source("Lull/Log/EventForm.swift")
        let bottleSection = try eventFormBottleSection(eventForm)
        XCTAssertFalse(bottleSection.contains("draft.offered.trimmingCharacters(in: .whitespaces).isEmpty"), "Edit sheet turning toggle ON must unconditionally set offered = ml")
        XCTAssertTrue(bottleSection.contains("setUnfinished"), "Edit sheet toggle must delegate to EventDraft.setUnfinished(_:)")
    }

    // MARK: 4. Presets set Offered (and clamp drank) when ON, set amount when OFF

    func testLogSheetPresetsHighlightAndTargetOfferedWhenOnAndAmountWhenOff() throws {
        let logSheet = try source("Lull/Log/LogSheet.swift")
        let bottle = try section(logSheet, from: "// MARK: Bottle", to: "struct BottleStepper")
        XCTAssertTrue(bottle.contains("applyPreset"), "Presets must call applyPreset(_:)")
        XCTAssertTrue(bottle.contains("isPresetSelected"), "Preset highlight must reflect offered when ON and ml when OFF")
        XCTAssertFalse(bottle.contains(".glassButton(ml == p ? .selected(Theme.mint)"), "Preset highlight must not stay pinned to ml when unfinished is ON")
    }

    // MARK: 5. Pronoun labels (he, she, they) on BOTH Log sheet and Edit sheet

    func testPronounLabelsForHeSheTheyOnBothLogSheetAndEditSheet() throws {
        let he = BabyRef(name: "Theo", pronoun: .he)
        let she = BabyRef(name: "Mia", pronoun: .she)
        let they = BabyRef(name: "Mika", pronoun: .they)

        XCTAssertEqual(LogText.drank(he), "He drank")
        XCTAssertEqual(LogText.drank(she), "She drank")
        XCTAssertEqual(LogText.drank(they), "They drank")
        XCTAssertEqual(LogText.didntFinish(he), "He didn't finish")
        XCTAssertEqual(LogText.didntFinish(she), "She didn't finish")
        XCTAssertEqual(LogText.didntFinish(they), "They didn't finish")

        // Log sheet keeps card title "Amount" and uses LogText.drank + LogText.didntFinish
        let logSheet = try source("Lull/Log/LogSheet.swift")
        let bottle = try section(logSheet, from: "// MARK: Bottle", to: "struct BottleStepper")
        XCTAssertTrue(bottle.contains("GlassSection(title: \"Amount\")"), "Amount card title must always be \"Amount\"")
        XCTAssertFalse(bottle.contains("unfinished ? LogText.drank(store.ref) : \"Amount\""), "Amount card title must not swap to He drank")
        XCTAssertTrue(bottle.contains("LogText.drank(store.ref)"))
        XCTAssertTrue(bottle.contains("LogText.didntFinish(store.ref)"))

        // Edit sheet accepts BabyRef and passes store.ref from EventEditor
        let eventForm = try source("Lull/Log/EventForm.swift")
        let bottleSection = try eventFormBottleSection(eventForm)
        XCTAssertTrue(eventForm.contains("var ref: BabyRef = .they"), "EventForm must accept ref: BabyRef = .they")
        XCTAssertTrue(bottleSection.contains("LogText.drank(ref)"), "Edit sheet unfinished drank stepper must use LogText.drank(ref)")
        XCTAssertTrue(bottleSection.contains("LogText.didntFinish(ref)"), "Edit sheet toggle must use LogText.didntFinish(ref)")
        XCTAssertFalse(bottleSection.contains("\"Taken\""), "Edit sheet must not show hardcoded \"Taken\"")
        XCTAssertFalse(bottleSection.contains("\"They didn't finish\""), "Edit sheet must not hardcode \"They didn't finish\"")

        let logViews = try source("Lull/Log/LogViews.swift")
        let editor = try section(logViews, from: "struct EventEditor:", to: "struct LogListView:")
        XCTAssertTrue(editor.contains("ref: store.ref"), "EventEditor must pass ref: store.ref to EventForm")
    }

    // MARK: 6. Milk order is Breast milk | Formula (sentence case) on BOTH screens

    func testMilkOrderIsBreastMilkThenFormulaInSentenceCaseOnBothScreens() throws {
        let logSheet = try source("Lull/Log/LogSheet.swift")
        let bottle = try section(logSheet, from: "// MARK: Bottle", to: "struct BottleStepper")
        XCTAssertTrue(bottle.contains(#"[("breast milk", "Breast milk"), ("formula", "Formula")]"#), "Log sheet milk order must be Breast milk | Formula")

        let eventForm = try source("Lull/Log/EventForm.swift")
        let bottleSection = try eventFormBottleSection(eventForm)
        XCTAssertTrue(bottleSection.contains(#"[("breast milk", "Breast milk"), ("formula", "Formula")]"#), "Edit sheet milk must be Breast milk | Formula in sentence case")
        XCTAssertFalse(bottleSection.contains(#"["formula", "breast milk"]"#), "Edit sheet must not use Formula | Breast Milk order")
    }

    // MARK: 7. Saved payload unchanged

    func testSavedPayloadRemainsUnchangedForFinishedUnfinishedAndPrefill() async throws {
        let store = try await makeStore(pronoun: "he", unit: .ml)

        // Finished bottle (no prefill): offered == taken
        let finished = store.logBottle(ml: 130, milk: "breast milk", offered: nil, at: clockNow, note: "")
        XCTAssertEqual(finished.payload["takenMl"], .number(130))
        XCTAssertEqual(finished.payload["offeredMl"], .number(130))
        XCTAssertEqual(finished.payload["milk"], .string("breast_milk"))

        // Unfinished bottle: offered > taken
        let unfinished = store.logBottle(ml: 130, milk: "formula", offered: 150, at: clockNow, note: "")
        XCTAssertEqual(unfinished.payload["takenMl"], .number(130))
        XCTAssertEqual(unfinished.payload["offeredMl"], .number(150))
        XCTAssertEqual(unfinished.payload["milk"], .string("formula"))

        // Safety clamp: offered < taken still stores offered >= taken
        let clamped = AppStore.bottlePayload(ml: 130, milk: "breast milk", offered: 90)
        XCTAssertEqual(clamped["takenMl"], .number(130))
        XCTAssertEqual(clamped["offeredMl"], .number(130))

        // Edit draft payload parity
        var draft = EventDraft(event: unfinishedBottleEvent(taken: 120, offered: 150, milk: "breast_milk"))
        let editedUnfinished = draft.event(id: "b0000000-0000-4000-8000-000000000173")
        XCTAssertEqual(editedUnfinished.payload["takenMl"], .number(120))
        XCTAssertEqual(editedUnfinished.payload["offeredMl"], .number(150))
        XCTAssertEqual(editedUnfinished.payload["milk"], .string("breast_milk"))

        draft.unfinished = false
        let editedFinished = draft.event(id: "b0000000-0000-4000-8000-000000000173")
        XCTAssertEqual(editedFinished.payload["takenMl"], .number(120))
        XCTAssertEqual(editedFinished.payload["offeredMl"], .number(120))
    }

    // MARK: 8. Folded Duo & iPhone SE compact rows (>= 44×44 hit areas) + xxxLarge / AX3 stacked fallback

    func testFoldedDuoAndSEDefaultRenderCompactRowsWith44PtHitAreasAndZeroClipping() async throws {
        // Use "they" ("They drank", longest pronoun) and 1000 ml (widest readout) to stress-test horizontal fit.
        let store = try await makeStore(pronoun: "they", unit: .ml)
        let duo = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, height: 678)
        let scenarios: [(name: String, device: LayoutHarness.Device, maxSafeX: CGFloat)] = [
            ("Folded Duo (286 pt inner)", duo, duo.size.width - duo.safeArea.right - ActionCardLayout.horizontalPadding),
            ("iPhone SE (295 pt inner)", .iPhoneSE, LayoutHarness.Device.iPhoneSE.size.width - ActionCardLayout.horizontalPadding),
        ]

        for scenario in scenarios {
            let view = FeedEntry(store: store, close: {}, debugBottleMl: 950, debugOffered: 1000, debugUnfinished: true, debugMilk: "breast milk")
            let h = try await render(
                view,
                settled: ["card.content.feed", "bottle.milk", "bottle.offered", "bottle.drank", "bottle.presets", "bottle.didntFinish", "bottle.when",
                          "offered.minus", "offered.plus", "ml.minus", "ml.plus"],
                device: scenario.device,
                typeSize: .large
            )
            let card = h.frame("card.content.feed")
            let milk = h.frame("bottle.milk")
            let offered = h.frame("bottle.offered")
            let drank = h.frame("bottle.drank")
            let presets = h.frame("bottle.presets")
            let toggle = h.frame("bottle.didntFinish")
            let when = h.frame("bottle.when")
            let offeredMinus = h.frame("offered.minus")
            let offeredPlus = h.frame("offered.plus")
            let mlMinus = h.frame("ml.minus")
            let mlPlus = h.frame("ml.plus")
            let offeredTitle = h.frames["offered.title"]
            let offeredValue = h.frames["offered.value"]
            let drankTitle = h.frames["ml.title"]
            let drankValue = h.frames["ml.value"]
            let leftover = h.frames["bottle.leftover"]
            await closeHarness()

            // Compact side-by-side rows keep everything on screen including on Folded Duo.
            let oTitle = try XCTUnwrap(offeredTitle, "\(scenario.name): missing offered.title")
            let oValue = try XCTUnwrap(offeredValue, "\(scenario.name): missing offered.value")
            let dTitle = try XCTUnwrap(drankTitle, "\(scenario.name): missing ml.title")
            let dValue = try XCTUnwrap(drankValue, "\(scenario.name): missing ml.value")
            XCTAssertEqual(oTitle.midY, oValue.midY, accuracy: 8, "\(scenario.name): Offered stays compact side-by-side (title=\(oTitle), value=\(oValue))")
            XCTAssertLessThan(oTitle.maxX, oValue.minX, "\(scenario.name): Offered label stays clear of value")
            XCTAssertEqual(dTitle.midY, dValue.midY, accuracy: 8, "\(scenario.name): Drank stays compact side-by-side (title=\(dTitle), value=\(dValue))")
            XCTAssertLessThan(dTitle.maxX, dValue.minX, "\(scenario.name): Drank label stays clear of value")

            // Every − and + button MUST keep >= 44×44 pt hit area (within @3x float epsilon) and roomy >= 92 pt readout on Folded Duo and SE.
            let minHit: CGFloat = 44 - 0.01
            for (name, btn) in [("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
                XCTAssertGreaterThanOrEqual(btn.width, minHit, "\(scenario.name) \(name) width >= 44 pt (got \(btn))")
                XCTAssertGreaterThanOrEqual(btn.height, minHit, "\(scenario.name) \(name) height >= 44 pt (got \(btn))")
            }
            XCTAssertGreaterThanOrEqual(oValue.width, 92, "\(scenario.name): Offered readout >= 92 pt so 26 pt serif stays readable (got \(oValue))")
            XCTAssertGreaterThanOrEqual(dValue.width, 92, "\(scenario.name): Drank readout >= 92 pt so 26 pt serif stays readable (got \(dValue))")

            // Exact vertical order inside Amount card + When card below.
            XCTAssertLessThan(milk.maxY, offered.minY + 1, "\(scenario.name): milk above Offered")
            XCTAssertLessThanOrEqual(offered.maxY, drank.minY + 1, "\(scenario.name): Offered directly above drank")
            XCTAssertLessThan(drank.minY - offered.maxY, 24, "\(scenario.name): nothing between Offered and drank")
            XCTAssertLessThanOrEqual(drank.maxY, presets.minY + 1, "\(scenario.name): drank above presets")
            XCTAssertLessThanOrEqual(presets.maxY, toggle.minY + 1, "\(scenario.name): presets above toggle")
            XCTAssertLessThanOrEqual(toggle.maxY, when.minY + 1, "\(scenario.name): When card below Amount toggle")

            let caption = try XCTUnwrap(leftover, "\(scenario.name): leftover caption visible")
            XCTAssertLessThanOrEqual(card.maxX, scenario.maxSafeX + 1, "\(scenario.name): card stays inside safe area (\(card.maxX) vs \(scenario.maxSafeX))")
            for (label, rect) in [("milk", milk), ("offered", offered), ("drank", drank), ("presets", presets), ("toggle", toggle), ("leftover", caption),
                                  ("oTitle", oTitle), ("oValue", oValue), ("dTitle", dTitle), ("dValue", dValue),
                                  ("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
                XCTAssertGreaterThanOrEqual(rect.minX, card.minX - 1, "\(scenario.name) \(label) clips leading edge: \(rect) vs \(card)")
                XCTAssertLessThanOrEqual(rect.maxX, card.maxX + 1, "\(scenario.name) \(label) clips trailing edge: \(rect) vs \(card)")
            }
        }
    }

    func testXXXLargeAndAX3FallBackToStackedRowsWithZeroClippingOnSEAnd17Pro() async throws {
        let store = try await makeStore(pronoun: "they", unit: .ml)
        let scenarios: [(name: String, device: LayoutHarness.Device, typeSize: DynamicTypeSize)] = [
            ("iPhone 17 Pro xxxLarge", .iPhone17Pro, .xxxLarge),
            ("iPhone SE AX3", .iPhoneSE, .accessibility3),
            ("iPhone 17 Pro AX3", .iPhone17Pro, .accessibility3),
        ]

        for scenario in scenarios {
            let view = FeedEntry(store: store, close: {}, debugBottleMl: 130, debugOffered: 150, debugUnfinished: true, debugMilk: "breast milk")
            let h = try await render(
                view,
                settled: ["card.content.feed", "bottle.milk", "bottle.offered", "bottle.drank", "bottle.presets", "bottle.didntFinish",
                          "offered.minus", "offered.plus", "ml.minus", "ml.plus"],
                device: scenario.device,
                typeSize: scenario.typeSize
            )
            let card = h.frame("card.content.feed")
            let milk = h.frame("bottle.milk")
            let offered = h.frame("bottle.offered")
            let drank = h.frame("bottle.drank")
            let presets = h.frame("bottle.presets")
            let toggle = h.frame("bottle.didntFinish")
            let offeredMinus = h.frame("offered.minus")
            let offeredPlus = h.frame("offered.plus")
            let mlMinus = h.frame("ml.minus")
            let mlPlus = h.frame("ml.plus")
            let offeredTitle = h.frames["offered.title"]
            let offeredValue = h.frames["offered.value"]
            let drankTitle = h.frames["ml.title"]
            let drankValue = h.frames["ml.value"]
            let leftover = h.frames["bottle.leftover"]
            await closeHarness()

            // Stacked fallback: each row's title sits ABOVE its stepper readout, with >= 44×44 pt buttons.
            let oTitle = try XCTUnwrap(offeredTitle, "\(scenario.name): missing offered.title")
            let oValue = try XCTUnwrap(offeredValue, "\(scenario.name): missing offered.value")
            let dTitle = try XCTUnwrap(drankTitle, "\(scenario.name): missing ml.title")
            let dValue = try XCTUnwrap(drankValue, "\(scenario.name): missing ml.value")
            XCTAssertLessThanOrEqual(oTitle.maxY, oValue.minY + 1, "\(scenario.name): Offered title must stack above value (title=\(oTitle), value=\(oValue))")
            XCTAssertLessThanOrEqual(dTitle.maxY, dValue.minY + 1, "\(scenario.name): Drank title must stack above value (title=\(dTitle), value=\(dValue))")
            let minHit: CGFloat = 44 - 0.01
            for (name, btn) in [("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
                XCTAssertGreaterThanOrEqual(btn.width, minHit, "\(scenario.name) \(name) width >= 44 pt")
                XCTAssertGreaterThanOrEqual(btn.height, minHit, "\(scenario.name) \(name) height >= 44 pt")
            }

            // Exact vertical order inside Amount card.
            XCTAssertLessThan(milk.maxY, offered.minY + 1, "\(scenario.name): milk above Offered")
            XCTAssertLessThanOrEqual(offered.maxY, drank.minY + 1, "\(scenario.name): Offered directly above drank")
            XCTAssertLessThanOrEqual(drank.maxY, presets.minY + 1, "\(scenario.name): drank above presets")
            XCTAssertLessThanOrEqual(presets.maxY, toggle.minY + 1, "\(scenario.name): presets above toggle")

            let caption = try XCTUnwrap(leftover, "\(scenario.name): leftover caption visible")
            for (label, rect) in [("milk", milk), ("offered", offered), ("drank", drank), ("presets", presets), ("toggle", toggle), ("leftover", caption),
                                  ("oValue", oValue), ("dValue", dValue), ("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
                XCTAssertGreaterThanOrEqual(rect.minX, card.minX - 1, "\(scenario.name) \(label) clips leading edge: \(rect) vs \(card)")
                XCTAssertLessThanOrEqual(rect.maxX, card.maxX + 1, "\(scenario.name) \(label) clips trailing edge: \(rect) vs \(card)")
            }
        }
    }

    // MARK: 9. Pure BottleAmountState unit tests (toggle, presets, clamp, leftover, width-adaptive compact metrics)

    func testBottleAmountStateTogglePresetsClampLeftoverAndLayoutRules() {
        var state = BottleAmountState(ml: 130)
        XCTAssertFalse(state.unfinished)
        XCTAssertEqual(state.ml, 130)
        XCTAssertEqual(state.offered, 130)
        XCTAssertNil(state.leftoverText(unit: .ml), "no leftover caption while toggle is OFF")
        XCTAssertNil(state.payloadOffered(hasPrefill: false))
        XCTAssertEqual(state.payloadOffered(hasPrefill: true), 130)

        // Presets while OFF target ml and highlight ml
        state.applyPreset(90)
        XCTAssertEqual(state.ml, 90)
        XCTAssertTrue(state.isPresetSelected(90))
        XCTAssertFalse(state.isPresetSelected(120))

        // Turning toggle ON moves existing amount to Offered and starts drank == Offered
        state.ml = 130
        state.offered = 180 // stale higher value must be replaced by existing amount
        state.toggleUnfinished(on: true)
        XCTAssertTrue(state.unfinished)
        XCTAssertEqual(state.offered, 130)
        XCTAssertEqual(state.ml, 130)
        XCTAssertNil(state.leftoverText(unit: .ml), "leftover caption hidden when offered == ml")
        XCTAssertFalse(state.canDecrementOffered, "offered.minus disabled at offered == ml")
        XCTAssertFalse(state.canIncrementDrank, "ml.plus disabled at ml == offered")

        // Presets while ON target Offered, highlight Offered, and clamp drank <= Offered
        state.applyPreset(150)
        XCTAssertEqual(state.offered, 150)
        XCTAssertEqual(state.ml, 130)
        XCTAssertTrue(state.isPresetSelected(150))
        XCTAssertFalse(state.isPresetSelected(130))
        XCTAssertEqual(state.leftoverText(unit: .ml), "20 ml left over")
        XCTAssertTrue(state.canDecrementOffered)
        XCTAssertTrue(state.canIncrementDrank)
        XCTAssertEqual(state.payloadOffered(hasPrefill: false), 150)

        // Preset lower than current drank clamps drank down to the new Offered
        state.applyPreset(90)
        XCTAssertEqual(state.offered, 90)
        XCTAssertEqual(state.ml, 90)
        XCTAssertNil(state.leftoverText(unit: .ml))

        // Bidirectional stepping clamps in ml
        state.stepOffered(by: 5, unit: .ml) // 95
        XCTAssertEqual(state.offered, 95)
        XCTAssertEqual(state.leftoverText(unit: .ml), "5 ml left over")
        state.stepDrank(by: 5, unit: .ml) // 95
        state.stepDrank(by: 5, unit: .ml) // clamped at 95
        XCTAssertEqual(state.ml, 95)
        state.stepOffered(by: -5, unit: .ml) // clamped at 95
        XCTAssertEqual(state.offered, 95)

        // Bidirectional stepping clamps in oz + oz leftover caption + sub-0.05 oz zero-suppression guard
        var ozState = BottleAmountState(ml: 118, offered: 148, unfinished: true) // 4 oz / 5 oz
        XCTAssertEqual(ozState.leftoverText(unit: .oz), "1 oz left over")
        let tinyOffGrid = BottleAmountState(ml: 118, offered: 119, unfinished: true)
        XCTAssertNil(tinyOffGrid.leftoverText(unit: .oz), "1 ml off-grid difference in oz must never render \"0 oz left over\"")
        XCTAssertEqual(tinyOffGrid.leftoverText(unit: .ml), "1 ml left over")
        ozState.stepDrank(by: 1, unit: .oz) // 5 oz (148)
        XCTAssertEqual(ozState.ml, 148)
        ozState.stepDrank(by: 0.5, unit: .oz) // clamped at 148
        XCTAssertEqual(ozState.ml, 148)
        ozState.stepOffered(by: -1, unit: .oz) // clamped at 148
        XCTAssertEqual(ozState.offered, 148)
        XCTAssertNil(ozState.leftoverText(unit: .oz))

        // Turning toggle OFF preserves drank
        state.stepOffered(by: 5, unit: .ml) // offered 100, ml 95
        state.toggleUnfinished(on: false)
        XCTAssertFalse(state.unfinished)
        XCTAssertEqual(state.ml, 95)
        XCTAssertNil(state.leftoverText(unit: .ml))
        XCTAssertNil(state.payloadOffered(hasPrefill: false))

        // Width-adaptive compact metrics & stacked fallback threshold rules (LUL-173 r3):
        // - Standard (>= 310 pt, e.g. iPhone 17 Pro 322 pt): 48 pt circles + 32 pt serif
        // - Narrow (276..<310 pt, e.g. Folded Duo 286 pt, iPhone SE 295 pt): 44 pt circles + 26 pt serif (>= 22 pt min scaled)
        // - Below 276 pt or >= .xxxLarge: fall back to stacked BottleStepper rows
        let wideMetrics = BottleAmountState.compactMetrics(for: 322)
        XCTAssertEqual(wideMetrics, .standard)
        XCTAssertGreaterThanOrEqual(wideMetrics.buttonSize, 46)
        XCTAssertLessThanOrEqual(wideMetrics.buttonSize, 48)
        XCTAssertGreaterThanOrEqual(wideMetrics.amountFontSize, 30)
        XCTAssertLessThanOrEqual(wideMetrics.amountFontSize, 34)

        let duoMetrics = BottleAmountState.compactMetrics(for: 286)
        let seMetrics = BottleAmountState.compactMetrics(for: 295)
        XCTAssertEqual(duoMetrics, .narrow)
        XCTAssertEqual(seMetrics, .narrow)
        XCTAssertGreaterThanOrEqual(duoMetrics.buttonSize, 44)
        XCTAssertGreaterThanOrEqual(duoMetrics.amountFontSize, 24)
        XCTAssertLessThanOrEqual(duoMetrics.amountFontSize, 26)
        XCTAssertGreaterThanOrEqual(duoMetrics.amountFontSize * duoMetrics.amountMinScaleFactor, 22, "min scaled serif >= 22 pt")

        XCTAssertFalse(BottleAmountState.usesStackedRows(availableWidth: 276, dynamicTypeSize: .large), "276 pt floor uses compact rows")
        XCTAssertFalse(BottleAmountState.usesStackedRows(availableWidth: 286, dynamicTypeSize: .large), "Folded Duo inner width (286 pt) uses compact rows")
        XCTAssertFalse(BottleAmountState.usesStackedRows(availableWidth: 295, dynamicTypeSize: .large), "iPhone SE inner width (295 pt) uses compact rows")
        XCTAssertFalse(BottleAmountState.usesStackedRows(availableWidth: 322, dynamicTypeSize: .large), "iPhone 17 Pro inner width (322 pt) uses compact rows")
        XCTAssertTrue(BottleAmountState.usesStackedRows(availableWidth: 275, dynamicTypeSize: .large), "Below 276 pt falls back to stacked rows")
        XCTAssertTrue(BottleAmountState.usesStackedRows(availableWidth: 260, dynamicTypeSize: .large), "Ultra-narrow (260 pt) falls back to stacked rows")
        XCTAssertTrue(BottleAmountState.usesStackedRows(availableWidth: 322, dynamicTypeSize: .xxxLarge), "xxxLarge always stacks")
        XCTAssertTrue(BottleAmountState.usesStackedRows(availableWidth: 322, dynamicTypeSize: .accessibility1), "AX1+ always stacks")
        XCTAssertTrue(BottleAmountState.usesStackedRows(availableWidth: 286, dynamicTypeSize: .accessibility3), "Folded Duo AX3 always stacks")
    }

    func testEditDraftSetUnfinishedMovesAmountToOfferedAndUpdatesStepAvailability() {
        var draft = EventDraft(event: unfinishedBottleEvent(taken: 130, offered: 180))
        draft.setUnfinished(false)
        XCTAssertFalse(draft.showsUnfinished)
        XCTAssertEqual(draft.ml, "130")

        // Turning back ON resets offered to current ml (130), not stale 180
        draft.setUnfinished(true)
        XCTAssertTrue(draft.showsUnfinished)
        XCTAssertEqual(draft.offered, "130")
        XCTAssertEqual(draft.ml, "130")
        XCTAssertFalse(draft.canDecrementOffered)
        XCTAssertFalse(draft.canIncrementTaken)

        draft.stepOffered(by: 1) // 135
        XCTAssertEqual(draft.offered, "135")
        XCTAssertTrue(draft.canDecrementOffered)
        XCTAssertTrue(draft.canIncrementTaken)
    }

    func testLogSheetHiddenLeftoverWhenEqualAndOuncesZeroClipping() async throws {
        // Hidden leftover when offered == ml
        let mlStore = try await makeStore(pronoun: "she", unit: .ml)
        let equalView = FeedEntry(store: mlStore, close: {}, debugBottleMl: 120, debugOffered: 120, debugUnfinished: true, debugMilk: "formula")
        let hEqual = try await render(
            equalView,
            settled: ["bottle.offered", "bottle.drank", "bottle.presets", "bottle.didntFinish"],
            device: .iPhone17Pro,
            typeSize: .large
        )
        let equalLeftover = hEqual.frames["bottle.leftover"]
        await closeHarness()
        XCTAssertNil(equalLeftover, "Leftover caption must be hidden when offered == ml")

        // Ounces mode on iPhone 17 Pro, Folded Duo, and iPhone SE (compact with ±1 oz): >= 44 pt buttons and zero clipping
        let ozStore = try await makeStore(pronoun: "they", unit: .oz)
        let duo = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, height: 678)
        for device in [LayoutHarness.Device.iPhone17Pro, duo, .iPhoneSE] {
            let ozView = FeedEntry(store: ozStore, close: {}, debugBottleMl: 118, debugOffered: 148, debugUnfinished: true, debugMilk: "breast milk")
            let hOz = try await render(
                ozView,
                settled: ["card.content.feed", "bottle.milk", "bottle.offered", "bottle.drank", "bottle.presets", "bottle.didntFinish",
                          "offered.minus", "offered.plus", "ml.minus", "ml.plus"],
                device: device,
                typeSize: .large
            )
            let card = hOz.frame("card.content.feed")
            let offered = hOz.frame("bottle.offered")
            let drank = hOz.frame("bottle.drank")
            let presets = hOz.frame("bottle.presets")
            let offeredMinus = hOz.frame("offered.minus")
            let offeredPlus = hOz.frame("offered.plus")
            let mlMinus = hOz.frame("ml.minus")
            let mlPlus = hOz.frame("ml.plus")
            let leftover = hOz.frames["bottle.leftover"]
            await closeHarness()

            XCTAssertNotNil(leftover, "\(device.name) oz mode shows leftover caption")
            let minHit: CGFloat = 44 - 0.01
            for (name, btn) in [("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
                XCTAssertGreaterThanOrEqual(btn.width, minHit, "\(device.name) oz \(name) width >= 44 pt")
                XCTAssertGreaterThanOrEqual(btn.height, minHit, "\(device.name) oz \(name) height >= 44 pt")
            }
            for (label, rect) in [("offered", offered), ("drank", drank), ("presets", presets),
                                  ("offered.minus", offeredMinus), ("offered.plus", offeredPlus), ("ml.minus", mlMinus), ("ml.plus", mlPlus)] {
                XCTAssertGreaterThanOrEqual(rect.minX, card.minX - 1, "\(device.name) oz \(label) clips leading: \(rect) vs \(card)")
                XCTAssertLessThanOrEqual(rect.maxX, card.maxX + 1, "\(device.name) oz \(label) clips trailing: \(rect) vs \(card)")
            }
        }
    }
}
