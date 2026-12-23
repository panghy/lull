import SwiftData
import SwiftUI
import XCTest
@testable import Lull

/// LUL-141: Baby details polish (pronoun note wording, legacy nil-pronoun chip highlight,
/// AX5 onboarding Birth date / Choose row) and iPad AX5 History sidebar & Log menu row icons.
@MainActor final class Lul141PolishTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 1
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

    func makeStore(baby: BabyDTO, seed: Bool = false) async throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: seed)
        mock.calendar = cal
        mock.baby = baby
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul141.\(UUID().uuidString)")))
        await store.refresh()
        return (store, mock)
    }

    // MARK: 1. Pronoun note wording

    func testPronounCurrentNoteUsesCallsWordingForAllPronounsAndLegacyNil() async throws {
        let cases: [(name: String?, pronoun: String?, expected: String)] = [
            ("Theo", "he", "Lull calls Theo \"he\" in its lines and alerts."),
            ("Mia", "she", "Lull calls Mia \"she\" in its lines and alerts."),
            ("Mika", "they", "Lull calls Mika \"they\" in its lines and alerts."),
            ("Mika", nil, "Lull calls Mika \"they\" in its lines and alerts."),
            (nil, nil, "Lull calls this baby \"they\" in its lines and alerts."),
        ]
        for c in cases {
            let baby = BabyDTO(id: "b-\(c.name ?? "none")-\(c.pronoun ?? "nil")", name: c.name, birthDate: "2026-05-12", dueDate: nil,
                               feedingTypes: ["breast"], pronoun: c.pronoun)
            let (store, mock) = try await makeStore(baby: baby)
            let card = BabyCardModel(baby: baby, store: store, api: mock, calendar: cal)
            XCTAssertEqual(card.currentNote, c.expected, "name=\(c.name ?? "nil") pronoun=\(c.pronoun ?? "nil")")
        }
    }

    // MARK: 2. Legacy nil pronoun chip highlight without dirtying changed

    func testLegacyNilPronounBabyHighlightsTheyWithoutMarkingChanged() async throws {
        let legacy = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Mika", birthDate: "2026-05-12", dueDate: nil,
                             feedingTypes: ["breast"], pronoun: nil)
        let (store, mock) = try await makeStore(baby: legacy)
        let card = BabyCardModel(baby: legacy, store: store, api: mock, calendar: cal)

        XCTAssertEqual(card.draft.pronoun, .they, "legacy baby with nil pronoun highlights the They chip to match what Lull uses")
        XCTAssertFalse(card.changed, "Save must stay off on initial open for a legacy baby")

        card.draft.pronoun = .he
        XCTAssertTrue(card.changed, "tapping another pronoun enables Save")
        card.draft.pronoun = .they
        XCTAssertFalse(card.changed, "tapping They back restores the unchanged state")

        // Editing another field without touching pronouns must save cleanly rather than failing pronoun validation.
        card.draft.name = "Mika Rose"
        XCTAssertTrue(card.changed)
        let ok = await card.save()
        XCTAssertTrue(ok, "saving a name edit on a legacy baby must succeed (error: \(card.error ?? "none"))")
        XCTAssertNil(card.error)
        XCTAssertEqual(mock.baby.name, "Mika Rose")
        XCTAssertEqual(mock.baby.pronoun, "they")
    }

    func testOnboardingAndAddBabyStillRequireExplicitPronounChoice() async throws {
        let legacy = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Mika", birthDate: "2026-05-12", dueDate: nil,
                             feedingTypes: ["breast"], pronoun: nil)
        let (store, mock) = try await makeStore(baby: legacy)

        let fresh = BabyDraft(now: clockNow, calendar: cal)
        XCTAssertNil(fresh.pronoun, "a new draft starts with no pronoun chosen")

        let onboarding = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true })
        await onboarding.loadExistingBaby()
        XCTAssertNil(onboarding.baby.pronoun, "onboarding keeps nil pronoun unselected so the parent chooses explicitly")
        XCTAssertEqual(onboarding.baby.validationError(now: clockNow, calendar: cal), OnboardingText.choosePronoun)

        let adding = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true }, adding: true)
        XCTAssertNil(adding.baby.pronoun, "Add baby keeps pronoun unselected at start")
    }

    // MARK: 3. AX5 onboarding Birth date / Choose row

    func testBirthDateChooseRowStacksAtAccessibilitySizes() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul141PolishTests.swift", with: "")
        let source = try String(contentsOfFile: root + "Lull/Onboarding/OnboardingView.swift", encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "struct BabyCardFields"))
        let end = try XCTUnwrap(source.range(of: "private struct KeyStep"))
        let body = String(source[start.lowerBound..<end.lowerBound])

        XCTAssertFalse(body.contains("Field { HStack { Text(\"Birth date\"); Spacer(); Text(\"Choose\")"),
                       "Birth date / Choose must not use an unconditional horizontal HStack that splits \"Choose\" mid-word at AX5")
        XCTAssertTrue(body.contains("LabelValueRow") || body.contains("isAccessibilitySize") || body.contains("Theme.stacksRows"),
                      "Birth date / Choose must stack label above value at accessibility Dynamic Type sizes")
    }

    // MARK: 4. iPad AX5 History sidebar & Log menu row icons

    func testIPadHistorySidebarBabyChipShowsFullNameAndWrapsUpToTwoLinesAtAX5() async throws {
        let fullBabyWidth = UIHostingController(
            rootView: Text("Baby").font(Theme.ui(15, weight: .semibold)).fixedSize().environment(\.dynamicTypeSize, .accessibility1)
        ).sizeThatFits(in: CGSize(width: 1000, height: 200)).width

        let shortBaby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: nil, birthDate: "2026-05-12", dueDate: nil,
                                feedingTypes: ["breast"], pronoun: "he")
        let (shortStore, _) = try await makeStore(baby: shortBaby, seed: true)
        let shortRoot = RootView(store: shortStore) { _, _ in .done }.environment(\.layoutInitialTab, .history)
        let shortHarness = try LayoutHarness(shortRoot, device: .iPadPro13, typeSize: .accessibility5)
        harness = shortHarness
        let shortSettled = await shortHarness.settle(["historyChip", "historyChip.avatar", "historyChip.name"])
        XCTAssertTrue(shortSettled, "iPad History settled: \(shortHarness.frames)")
        let shortChip = shortHarness.frame("historyChip")
        let shortAvatar = shortHarness.frame("historyChip.avatar")
        let shortName = shortHarness.frame("historyChip.name")
        await shortHarness.close()
        harness = nil

        let sidebarMaxX = CGFloat(LayoutMode.railWidth + LayoutMode.secondaryPaneWidth) + 2
        XCTAssertGreaterThanOrEqual(shortName.width, fullBabyWidth - 1.5,
                                    "iPad History sidebar baby picker must show \"Baby\" whole instead of \"B…\" (got \(shortName.width) vs \(fullBabyWidth))")
        XCTAssertLessThanOrEqual(shortChip.maxX, sidebarMaxX, "baby picker stays inside the iPad History sidebar")
        XCTAssertLessThanOrEqual(shortAvatar.maxX, shortName.minX + 0.5, "avatar and name do not overlap")

        let longName = "Maximiliana Wolfeschlegelsteinhausen"
        let longBaby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: longName, birthDate: "2026-05-12", dueDate: nil,
                               feedingTypes: ["breast"], pronoun: "she")
        let (longStore, _) = try await makeStore(baby: longBaby, seed: true)
        let longRoot = RootView(store: longStore) { _, _ in .done }.environment(\.layoutInitialTab, .history)
        let longHarness = try LayoutHarness(longRoot, device: .iPadPro13, typeSize: .accessibility5)
        harness = longHarness
        let longSettled = await longHarness.settle(["historyChip", "historyChip.avatar", "historyChip.name"])
        XCTAssertTrue(longSettled, "iPad History long name settled: \(longHarness.frames)")
        let longChip = longHarness.frame("historyChip")
        let longAvatar = longHarness.frame("historyChip.avatar")
        let longLabel = longHarness.frame("historyChip.name")
        await longHarness.close()
        harness = nil

        XCTAssertGreaterThan(longLabel.height, shortName.height * 1.4,
                             "long baby name in iPad History sidebar wraps up to 2 lines at AX5 (\(longLabel) vs \(shortName))")
        XCTAssertLessThan(longLabel.height, shortName.height * 2.6,
                          "baby name wrap is capped at 2 lines (\(longLabel) vs \(shortName))")
        XCTAssertLessThanOrEqual(longChip.maxX, sidebarMaxX, "wrapped baby picker stays inside the iPad History sidebar")
        XCTAssertLessThanOrEqual(longAvatar.maxX, longLabel.minX + 0.5, "avatar and wrapped name do not overlap")
    }

    func testHistoryWeekLabelWrapsToTwoLinesInNarrowSidebarAtAX5AndStaysOneLineAtDefault() async throws {
        // Sunday-first week spanning Nov/Dec -> "29 Nov – 5 Dec"
        let nov29 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12)))
        let sel = HistorySelection(today: nov29, calendar: cal)

        func measureWeekLabel(width: CGFloat, typeSize: DynamicTypeSize) async throws -> CGRect {
            let view = HistoryWeekRow(selection: sel, today: nov29, calendar: cal, marked: [], showCalendar: .constant(false),
                                      calendarIsPopover: true) { EmptyView() }
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
            let h = try LayoutHarness(view, device: .iPadPro13, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["weekLabel"])
            XCTAssertTrue(settled, "weekLabel settled at width \(width), \(typeSize)")
            let rect = h.frame("weekLabel")
            await h.close()
            harness = nil
            return rect
        }

        func measureSingleLineBaseline(width: CGFloat, typeSize: DynamicTypeSize) async throws -> CGRect {
            let view = Text(HistoryWeek.label(sel.weekStart, calendar: cal))
                .font(Theme.ui(15, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .layoutProbe("singleLine")
            let h = try LayoutHarness(view, device: .iPadPro13, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["singleLine"])
            XCTAssertTrue(settled, "singleLine settled at width \(width), \(typeSize)")
            let rect = h.frame("singleLine")
            await h.close()
            harness = nil
            return rect
        }

        // Exact iPad History sidebar inner width: 340 - 12 gutter - 32 horizontal padding = 296 pt.
        // Compare wrapped weekLabel against a 1-line baseline at the exact same narrow width so scaled 2-line heights pass on both iOS 26.5 and 27.3.
        let narrowAX5 = try await measureWeekLabel(width: 296, typeSize: .accessibility5)
        let singleLineAX5 = try await measureSingleLineBaseline(width: narrowAX5.width, typeSize: .accessibility5)
        XCTAssertGreaterThan(narrowAX5.height, singleLineAX5.height * 1.4,
                             "weekLabel wraps to 2 lines in the narrow iPad sidebar at AX5 instead of shrinking onto 1 line (wrapped=\(narrowAX5), singleLine=\(singleLineAX5))")

        // At non-AX sizes, weekLabel stays on 1 line (may scale slightly narrower on iOS 26.5, so height <= wide 1-line height).
        let narrowDefault = try await measureWeekLabel(width: 296, typeSize: .large)
        let wideDefault = try await measureWeekLabel(width: 700, typeSize: .large)
        XCTAssertGreaterThan(narrowDefault.height, 0)
        XCTAssertLessThanOrEqual(narrowDefault.height, wideDefault.height + 1.0,
                                 "weekLabel keeps a 1-line layout at non-AX sizes (narrow=\(narrowDefault), wide=\(wideDefault))")
    }

    func testLogMenuRowIconsScaleWithDynamicType() async throws {
        let baby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil,
                           feedingTypes: ["breast"], pronoun: "he")
        let (store, _) = try await makeStore(baby: baby, seed: false)

        func measurePanelHeight(typeSize: DynamicTypeSize) async throws -> CGFloat {
            // externalWidth: 266 forces row mode at both .large and .accessibility1 so both render the row layout.
            // With empty events (no subtitle), title height at .accessibility1 (~38 pt) is still <= 44 pt, so any row
            // height increase comes directly from the @ScaledMetric row icon container scaling up.
            let view = LogTilesPanel(store: store, externalWidth: 266) { _ in }
                .frame(width: 266)
                .fixedSize(horizontal: false, vertical: true)
                .layoutProbe("test.logPanel")
            let h = try LayoutHarness(view, device: .iPhoneSE, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["test.logPanel"])
            XCTAssertTrue(settled, "logPanel settled at \(typeSize)")
            let height = h.frame("test.logPanel").height
            await h.close()
            harness = nil
            return height
        }

        let largeHeight = try await measurePanelHeight(typeSize: .large)
        let ax1Height = try await measurePanelHeight(typeSize: .accessibility1)
        XCTAssertGreaterThan(ax1Height, largeHeight + 30,
                             "Log menu row icons must scale with @ScaledMetric at AX sizes (large=\(largeHeight), ax1=\(ax1Height))")
    }

    func testBirthDateChooseRowRendersHorizontallyAtDefaultAndStacksWithoutMidWordSplitAtAX5() async throws {
        let draft = BabyDraft(now: clockNow, calendar: cal)
        let singleLineChooseHeight = UIHostingController(
            rootView: Text("Choose").font(Theme.ui(17)).fixedSize().environment(\.dynamicTypeSize, .accessibility5)
        ).sizeThatFits(in: CGSize(width: 1000, height: 400)).height

        for device in [LayoutHarness.Device.iPhoneSE, .iPhone17Pro] {
            let defaultView = ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    BabyCardFields(draft: .constant(draft), showsDreamFeed: false)
                }
                .padding(.horizontal, 24)
            }
            let hDefault = try LayoutHarness(defaultView, device: device, typeSize: .large)
            harness = hDefault
            let defaultSettled = await hDefault.settle(["birthDateChoose.label", "birthDateChoose.value"])
            XCTAssertTrue(defaultSettled, "\(device.name) default settled: \(hDefault.frames)")
            let defLabel = hDefault.frame("birthDateChoose.label")
            let defValue = hDefault.frame("birthDateChoose.value")
            await hDefault.close()
            harness = nil

            XCTAssertGreaterThan(defValue.minX, defLabel.maxX - 1.0, "\(device.name) default: Choose sits to the right of Birth date")
            XCTAssertEqual(defValue.midY, defLabel.midY, accuracy: 4.0, "\(device.name) default: horizontal HStack row")

            let ax5View = ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    BabyCardFields(draft: .constant(draft), showsDreamFeed: false)
                }
                .padding(.horizontal, 24)
            }
            let hAX5 = try LayoutHarness(ax5View, device: device, typeSize: .accessibility5)
            harness = hAX5
            let ax5Settled = await hAX5.settle(["birthDateChoose.label", "birthDateChoose.value"])
            XCTAssertTrue(ax5Settled, "\(device.name) AX5 settled: \(hAX5.frames)")
            let axLabel = hAX5.frame("birthDateChoose.label")
            let axValue = hAX5.frame("birthDateChoose.value")
            await hAX5.close()
            harness = nil

            XCTAssertGreaterThanOrEqual(axValue.minY, axLabel.maxY - 1.0,
                                        "\(device.name) AX5: Choose stacks below Birth date (label=\(axLabel), value=\(axValue))")
            XCTAssertEqual(axValue.minX, axLabel.minX, accuracy: 2.0,
                           "\(device.name) AX5: stacked row is leading-aligned")
            XCTAssertLessThanOrEqual(axValue.height, singleLineChooseHeight + 2.0,
                                     "\(device.name) AX5: Choose stays on one line and never splits mid-word (got \(axValue.height) vs \(singleLineChooseHeight))")
        }
    }

    func testHistorySidebarAndLogMenuLayoutHelpers() async throws {
        // BabyChip line limits
        XCTAssertEqual(BabyChip.nameLineLimit(for: .large, allowsAccessibilityWrap: false), 1)
        XCTAssertEqual(BabyChip.nameLineLimit(for: .accessibility5, allowsAccessibilityWrap: false), 1, "Home/iPhone chips stay 1 line")
        XCTAssertEqual(BabyChip.nameLineLimit(for: .large, allowsAccessibilityWrap: true), 1, "non-AX stays 1 line")
        XCTAssertEqual(BabyChip.nameLineLimit(for: .xxxLarge, allowsAccessibilityWrap: true), 1, "xxxLarge is non-AX")
        XCTAssertEqual(BabyChip.nameLineLimit(for: .accessibility1, allowsAccessibilityWrap: true), 2)
        XCTAssertEqual(BabyChip.nameLineLimit(for: .accessibility5, allowsAccessibilityWrap: true), 2)

        // LogListView sidebar header placement
        XCTAssertFalse(LogListView.showsBabyChipInHeader(mode: .compact, contentWidth: 375, dynamicTypeSize: .accessibility5))
        XCTAssertFalse(LogListView.showsBabyChipInHeader(mode: .wide, contentWidth: 1200, dynamicTypeSize: .large))
        XCTAssertFalse(LogListView.showsBabyChipInHeader(mode: .rail, contentWidth: 500, dynamicTypeSize: .accessibility5))
        XCTAssertTrue(LogListView.showsBabyChipInHeader(mode: .rail, contentWidth: 934, dynamicTypeSize: .accessibility1))
        XCTAssertTrue(LogListView.showsBabyChipInHeader(mode: .wide, contentWidth: 1200, dynamicTypeSize: .accessibility5))

        // HistoryWeekRow weekLabel line limits
        XCTAssertEqual(HistoryWeekRow<EmptyView>.weekLabelLineLimit(for: .large), 1)
        XCTAssertEqual(HistoryWeekRow<EmptyView>.weekLabelLineLimit(for: .xxxLarge), 1)
        XCTAssertEqual(HistoryWeekRow<EmptyView>.weekLabelLineLimit(for: .accessibility1), 2)
        XCTAssertEqual(HistoryWeekRow<EmptyView>.weekLabelLineLimit(for: .accessibility5), 2)

        // LogTiles scaled row icon clamping
        XCTAssertEqual(LogTiles.clampedRowIconSize(28), LogTiles.baseRowIconSize)
        XCTAssertEqual(LogTiles.clampedRowIconSize(48), 48)
        XCTAssertEqual(LogTiles.clampedRowIconSize(100), LogTiles.maxRowIconSize)
        XCTAssertEqual(LogTiles.clampedRowIconFrame(36), LogTiles.baseRowIconFrame)
        XCTAssertEqual(LogTiles.clampedRowIconFrame(60), 60)
        XCTAssertEqual(LogTiles.clampedRowIconFrame(120), LogTiles.maxRowIconFrame)
        XCTAssertEqual(LogTiles.clampedRowChevronSize(10), LogTiles.baseRowChevronSize)
        XCTAssertEqual(LogTiles.clampedRowChevronSize(20), 20)
        XCTAssertEqual(LogTiles.clampedRowChevronSize(40), LogTiles.maxRowChevronSize)

        // Live rendered icon probe frames on iPad at .large vs .accessibility5
        let baby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil,
                           feedingTypes: ["breast"], pronoun: "he")
        let (store, _) = try await makeStore(baby: baby, seed: true)
        let ids = ["tile.icon.feed", "tile.icon.sleep", "tile.icon.diaper"]

        let hLarge = try LayoutHarness(
            LogTilesPanel(store: store, externalWidth: 266) { _ in }.frame(width: 266),
            device: .iPadPro13, typeSize: .large
        )
        harness = hLarge
        let largeSettled = await hLarge.settle(ids)
        XCTAssertTrue(largeSettled, "LogTilesPanel large settled: \(hLarge.frames)")
        let largeIcons = ids.map { hLarge.frame($0) }
        await hLarge.close()
        harness = nil

        let hAX5 = try LayoutHarness(
            LogTilesPanel(store: store, externalWidth: 428) { _ in }.frame(width: 428),
            device: .iPadPro13, typeSize: .accessibility5
        )
        harness = hAX5
        let ax5Settled = await hAX5.settle(ids)
        XCTAssertTrue(ax5Settled, "LogTilesPanel AX5 settled: \(hAX5.frames)")
        let ax5Icons = ids.map { hAX5.frame($0) }
        await hAX5.close()
        harness = nil

        for (id, (small, big)) in zip(ids, zip(largeIcons, ax5Icons)) {
            XCTAssertEqual(small.width, LogTiles.baseRowIconFrame, accuracy: 1.0, "\(id) at .large")
            XCTAssertEqual(big.width, LogTiles.maxRowIconFrame, accuracy: 1.0, "\(id) scales up at AX5")
            XCTAssertGreaterThan(big.width, small.width + 20, "\(id) grows substantially at AX5")
        }
    }
}
