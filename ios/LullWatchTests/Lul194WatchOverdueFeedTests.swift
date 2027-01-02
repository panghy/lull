import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import LullWatch

/// LUL-194 (Watch): overdue feed shows time since last feed (`fed 3h 40m ago · ~4 oz` / `· start L`),
/// dropping volume/side before `fed …` when tight, preserving due time in VoiceOver, and leaving complications unchanged.
@MainActor final class Lul194WatchOverdueFeedTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUp() async throws {
        Fmt.use24hOverride = false
    }

    override func tearDown() async throws {
        Fmt.use24hOverride = nil
    }

    private func t(_ hour: Int, _ minute: Int = 0, day: Int = 18) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func sleep(_ id: String, start: Date, end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end,
                 payload: ["location": "crib"], source: "tap", updatedAt: end ?? start)
    }

    private func bottle(_ id: String, at start: Date, ml: Double = 118) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: start, end: start,
                 payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"],
                 source: "tap", updatedAt: start)
    }

    private func breast(_ id: String, start: Date, minutes: Double = 15, sides: [String] = ["right"]) -> EventDTO {
        let end = start.addingTimeInterval(minutes * 60)
        return EventDTO(id: id, type: EventKind.breast, start: start, end: end,
                        payload: ["sides": .array(sides.map { .string($0) })],
                        source: "tap", updatedAt: end)
    }

    private func feedRow(_ id: String = "f-over", likely: Date, kind: String = PlanKind.feed, method: String? = "bottle",
                         ml: VolumeRange? = VolumeRange(min: 118, max: 118)) -> PlanRow {
        var r = PlanRow(id: id, kind: kind, earliest: likely.addingTimeInterval(-900), likely: likely,
                        latest: likely.addingTimeInterval(900), hardLimit: nil, why: nil, gradient: nil,
                        sleepEventId: nil, confidence: nil, volumeMl: ml)
        r.method = method
        return r
    }

    // MARK: - 1. Sublines, fallbacks, formatting, asleep, VoiceOver, AOD, Complications

    func testOverdueBottleFeedShowsFedAgoWithVolumeAndFallbackAndVoiceOverDueTime() {
        let now = t(11, 41)
        let events = [
            sleep("s1", start: t(9, 30), end: t(10, 45)),
            bottle("h1", at: t(10, 0, day: 16)),
            bottle("h2", at: t(10, 0, day: 17)),
            bottle("b-today", at: t(8, 1)), // 3h 40m ago
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(11, 5))], createdAt: t(9, 0))
        let state = WatchNowState.compute(events: events, plan: plan, now: now, unit: .oz, calendar: cal)

        XCTAssertEqual(state.phaseLabel, "Feed overdue")
        XCTAssertEqual(state.tint, .overdue)
        XCTAssertTrue(state.isOverdue)
        XCTAssertEqual(state.clock, .countUp(from: t(11, 5)))
        XCTAssertEqual(state.subline, "fed 3h 40m ago · ~4 oz")
        XCTAssertEqual(state.sublineFallback, "fed 3h 40m ago")
        XCTAssertEqual(state.lastFeedAt, t(8, 1))

        let spoken = state.heroAccessibilityLabel(at: now)
        XCTAssertEqual(spoken, "Feed overdue. Last fed 3 hours 40 minutes ago. Was due at 11:05 AM, about 4 fluid ounces.")

        // WatchNowCalmStack carries the overdue feed subline & fallback for NowView
        let calm = WatchNowCalmStack.from(state: state, now: now, calendar: cal)
        XCTAssertEqual(calm.title, "Feed overdue")
        XCTAssertEqual(calm.line2, .emphasisThenMuted(emphasis: "36 min", muted: " late"))
        XCTAssertEqual(calm.subline, "fed 3h 40m ago · ~4 oz")
        XCTAssertEqual(calm.sublineFallback, "fed 3h 40m ago")
        XCTAssertEqual(calm.spoken, spoken)

        // AOD ring keeps "Fed 3h 40m ago · ~4 oz" instead of overwriting with "Awake …"
        let aod = WatchAODRing.Model.from(state: state, now: now)
        XCTAssertEqual(aod.label, "Feed overdue")
        XCTAssertEqual(aod.subline, "Fed 3h 40m ago · ~4 oz")
        XCTAssertTrue(WatchAODRing.isAllowedSubline(aod.subline ?? ""))
        XCTAssertEqual(aod.spoken, spoken)
    }

    func testOverdueBreastWithSideAndNoAmountAndCompactFormatting() {
        let now = t(11, 41)

        // Breast with start side
        let breastEvents = [breast("bf1", start: t(8, 1), sides: ["right"])] // started right -> suggest L
        let breastPlan = PlanDTO(rows: [feedRow(likely: t(11, 5), method: "breast", ml: nil)], createdAt: t(9, 0))
        let sBreast = WatchNowState.compute(events: breastEvents, plan: breastPlan, now: now, feedingTypes: ["breast"], calendar: cal)
        XCTAssertEqual(sBreast.subline, "fed 3h 40m ago · start L")
        XCTAssertEqual(sBreast.sublineFallback, "fed 3h 40m ago")
        XCTAssertEqual(sBreast.heroAccessibilityLabel(at: now),
                       "Feed overdue. Last fed 3 hours 40 minutes ago. Was due at 11:05 AM. Start on the left side.")

        // No volume / no side
        let sPlain = WatchNowState.compute(events: [bottle("b1", at: t(8, 1))],
                                           plan: PlanDTO(rows: [feedRow(likely: t(11, 5), method: nil, ml: nil)], createdAt: t(9, 0)),
                                           now: now, calendar: cal)
        XCTAssertEqual(sPlain.subline, "fed 3h 40m ago")
        XCTAssertNil(sPlain.sublineFallback)

        // Sub-hour ("fed 42m ago") and whole hour ("fed 3h ago")
        let s42m = WatchNowState.compute(events: [bottle("b1", at: t(10, 59))],
                                         plan: PlanDTO(rows: [feedRow(likely: t(11, 23), method: nil, ml: nil)], createdAt: t(11, 10)),
                                         now: now, calendar: cal)
        XCTAssertEqual(s42m.subline, "fed 42m ago")

        let s3h = WatchNowState.compute(events: [bottle("b1", at: t(8, 41))],
                                        plan: PlanDTO(rows: [feedRow(likely: t(11, 5), method: nil, ml: nil)], createdAt: t(9, 0)),
                                        now: now, calendar: cal)
        XCTAssertEqual(s3h.subline, "fed 3h ago")

        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 3h 40m ago · ~4 oz"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 3h 40m ago · start L"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 42m ago"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 3h ago"))
    }

    func testAsleepOverdueDreamFeedShowsFedAgoAndNoLastFeedTodayIsUnchanged() {
        // Asleep overdue dream feed at night (asleep ~L379 branch)
        let nightNow = t(2, 41, day: 19)
        let nightSleep = sleep("n1", start: t(19, 30, day: 18), end: nil)
        let history = [
            bottle("h1", at: t(10, 0, day: 16)),
            bottle("h2", at: t(10, 0, day: 17)),
            bottle("b-eve", at: t(23, 1, day: 18)), // 3h 40m before 2:41 AM
        ]
        let dream = feedRow("df1", likely: t(2, 5, day: 19), kind: PlanKind.dreamFeed, method: "bottle", ml: VolumeRange(min: 118, max: 118))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 15, day: 18), likely: t(19, 30, day: 18), latest: t(19, 45, day: 18),
                          hardLimit: nil, why: nil, gradient: nil, sleepEventId: "n1", confidence: nil, volumeMl: nil)
        let nightPlan = PlanDTO(rows: [bed, dream], createdAt: t(23, 30, day: 18),
                                night: NightDTO(sleepEventId: "n1", startedAt: t(19, 30, day: 18)), nightKnown: true)
        let sAsleep = WatchNowState.compute(events: history + [nightSleep], plan: nightPlan, now: nightNow, unit: .oz, calendar: cal)
        XCTAssertEqual(sAsleep.mode, .asleep)
        XCTAssertEqual(sAsleep.phaseLabel, "Dream feed overdue")
        XCTAssertEqual(sAsleep.subline, "fed 3h 40m ago · ~4 oz")
        XCTAssertEqual(sAsleep.sublineFallback, "fed 3h 40m ago")
        XCTAssertTrue(sAsleep.heroAccessibilityLabel(at: nightNow).contains("Dream feed overdue. Last fed 3 hours 40 minutes ago."))

        // No feed today -> exact today's subline unchanged; complications untouched
        let now = t(11, 41)
        let priorOnly = [
            bottle("h1", at: t(10, 0, day: 15)),
            bottle("h2", at: t(10, 0, day: 16)),
            bottle("h3", at: t(10, 0, day: 17)),
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(11, 5))], createdAt: t(9, 0))
        let sNoFeed = WatchNowState.compute(events: priorOnly, plan: plan, now: now, unit: .oz, calendar: cal)
        XCTAssertNil(sNoFeed.lastFeedAt)
        XCTAssertEqual(sNoFeed.subline, "due 11:05a · ~4 oz")
        XCTAssertEqual(sNoFeed.sublineFallback, "due 11:05a")
        let calmNoFeed = WatchNowCalmStack.from(state: sNoFeed, now: now, calendar: cal)
        XCTAssertNil(calmNoFeed.subline)
        XCTAssertEqual(calmNoFeed.spoken, "Feed overdue, 36 minutes late.")

        // Complications remain untouched (generic "Overdue" label with due targetDate)
        let withFeed = WatchNowState.compute(events: priorOnly + [bottle("b-today", at: t(8, 1))], plan: plan, now: now, unit: .oz, calendar: cal)
        XCTAssertEqual(withFeed.complication(now: now), sNoFeed.complication(now: now))
        XCTAssertEqual(withFeed.complication(now: now).phaseLabel, "Overdue")
    }

    /// SHOULD-1: 41 mm Watch Now screen (176 × 215 pt) with 3rd-line overdue feed subline fits cleanly within 215 pt with zero vertical clipping.
    func test41mmWatchNowWithOverdueFeedSublineFitsWithin215Pt() throws {
        let now = t(11, 41)
        let plan = PlanDTO(rows: [feedRow(likely: t(11, 5))], createdAt: t(9, 0))
        let events = [
            sleep("s1", start: t(9, 30), end: t(10, 45)),
            bottle("h1", at: t(10, 0, day: 16)),
            bottle("h2", at: t(10, 0, day: 17)),
            bottle("b-today", at: t(8, 1)),
        ]
        var snap = Fixture.snapshot(events: [Fixture.baby1: events])
        snap.plans = [Fixture.baby1: PlanUpdate(plan: plan)]
        snap.volumeUnit = .oz
        let store = Fixture.store(snapshot: snap, clock: { now })
        let state = WatchNowState.compute(events: events, plan: plan, now: now, unit: .oz, calendar: cal)

        let gap = NowLayout.sectionSpacing(compact: true, hasHeroSubline: true)
        XCTAssertEqual(gap, 3)

        let column = VStack(spacing: gap) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 5) {
                    BabyHeader(store: store, interactive: false)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, NowLayout.babyToHeroSpacing)
                .frame(height: NowLayout.heroTop(compact: true), alignment: .bottomLeading)
                .padding(.leading, NowLayout.heroInnerLeading)
                .padding(.trailing, NowLayout.heroInnerTrailing)
                WatchHero(state: state, dimmed: false, compact: true, now: now, calendar: cal)
            }
            Color.orange.frame(height: NowLayout.primaryHeight(compact: true))
            VStack(spacing: gap) {
                Color.gray.frame(height: NowLayout.tileHeight(compact: true))
                Color.gray.frame(height: NowLayout.tileHeight(compact: true))
            }
        }
        .padding(.horizontal, NowLayout.horizontalPadding)
        .frame(width: 176)
        .environment(\.dynamicTypeSize, .large)

        let renderer = ImageRenderer(content: column)
        renderer.scale = 1
        let cg = try XCTUnwrap(renderer.cgImage, "41 mm Now column renders")
        XCTAssertLessThanOrEqual(CGFloat(cg.height), 215,
                                 "41 mm Watch Now with overdue feed subline must fit within 215 pt (got \(cg.height) pt)")
    }

    // MARK: - 2. Opt-in rendered Watch snapshot harness (Shots #10–11, LULL_LUL194_SHOTS=1)

    /// Renders Shots #10–11 at 41 mm (176 × 215) and 45 mm (198 × 242) when `LULL_LUL194_SHOTS` is set.
    func testWatchVisualShots() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["LULL_LUL194_SHOTS"] != nil, "LULL_LUL194_SHOTS not set")
        let dirPath = env["LULL_LUL194_SHOT_DIR"] ?? (env["LULL_LUL194_SHOTS"].flatMap { $0.hasPrefix("/") ? $0 : nil })
        let outDir: URL? = dirPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }

        let now = t(11, 41)
        let plan = PlanDTO(rows: [feedRow(likely: t(11, 5))], createdAt: t(9, 0))
        let history = [
            sleep("s1", start: t(9, 30), end: t(10, 45)),
            bottle("h1", at: t(10, 0, day: 16)),
            bottle("h2", at: t(10, 0, day: 17)),
        ]
        let fedEvents = history + [bottle("b-today", at: t(8, 1))]
        let noFeedEvents = history + [bottle("h3", at: t(10, 0, day: 15))]

        func makeStore(events: [EventDTO]) -> (WatchStore, WatchNowState) {
            var snap = Fixture.snapshot(events: [Fixture.baby1: events])
            snap.plans = [Fixture.baby1: PlanUpdate(plan: plan)]
            snap.volumeUnit = .oz
            let store = Fixture.store(snapshot: snap, clock: { now })
            let state = WatchNowState.compute(events: events, plan: plan, now: now, unit: .oz, calendar: cal)
            return (store, state)
        }

        func renderAndSave(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws {
            let renderer = ImageRenderer(content: view.frame(width: width, height: height))
            renderer.scale = 2
            let cg = try XCTUnwrap(renderer.cgImage, name)
            let data = NSMutableData()
            let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, cg, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest), name)
            let png = data as Data
            let att = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            att.name = name
            att.lifetime = .keepAlways
            add(att)
            if let outDir {
                try png.write(to: outDir.appendingPathComponent("\(name).png"))
            }
        }

        @ViewBuilder func nowScene(store: WatchStore, state: WatchNowState, compact: Bool) -> some View {
            let hasHeroSubline = state.isOverdue && state.isFeedPhase && state.lastFeedAt != nil
            let gap = NowLayout.sectionSpacing(compact: compact, hasHeroSubline: hasHeroSubline)
            let action = WatchQuickLog.primary(for: state)
            let fill = state.isAsleep ? LullPalette.lavender : (state.isOverdue ? LullPalette.overdue : LullPalette.sun)
            let slots = WatchQuickLog.slots(for: state, snapshot: store.snapshot, now: now)
            let top = Array(slots.prefix(2))
            let bottom = Array(slots.dropFirst(2))
            ZStack(alignment: .top) {
                WatchBackground(tint: state.tint, dimmed: false)
                VStack(spacing: gap) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .bottom, spacing: 5) {
                            BabyHeader(store: store, interactive: false)
                            Spacer(minLength: 0)
                        }
                        .padding(.bottom, NowLayout.babyToHeroSpacing)
                        .frame(height: NowLayout.heroTop(compact: compact), alignment: .bottomLeading)
                        .padding(.leading, NowLayout.heroInnerLeading)
                        .padding(.trailing, NowLayout.heroInnerTrailing)
                        WatchHero(state: state, dimmed: false, compact: compact, now: now, calendar: cal)
                    }
                    HoldToConfirmButton(title: WatchQuickLog.title(of: action, snapshot: store.snapshot),
                                        symbol: WatchQuickLog.symbol(of: action),
                                        fill: fill,
                                        height: NowLayout.primaryHeight(compact: compact)) {}
                    VStack(spacing: gap) {
                        HStack(spacing: gap) {
                            ForEach(Array(top.enumerated()), id: \.offset) { _, slot in
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Image(systemName: slot.symbol).font(.system(size: 12, weight: .semibold))
                                        Text(slot.title).font(LullActivityFont.ui(14, .semibold)).lineLimit(1)
                                    }
                                    Text(slot.subtitle).font(LullActivityFont.ui(10.5, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                                }
                                .foregroundStyle(LullPalette.text)
                                .frame(maxWidth: .infinity, minHeight: NowLayout.tileHeight(compact: compact), alignment: .leading)
                                .padding(.horizontal, 8)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.10)))
                            }
                        }
                        HStack(spacing: gap) {
                            ForEach(Array(bottom.enumerated()), id: \.offset) { _, slot in
                                HStack(spacing: 6) {
                                    Image(systemName: slot.symbol).font(.system(size: 12, weight: .semibold))
                                    Text(slot.title).font(LullActivityFont.ui(14, .semibold)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(slot.subtitle).font(LullActivityFont.ui(10.5, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                                }
                                .foregroundStyle(LullPalette.text)
                                .frame(maxWidth: .infinity, minHeight: NowLayout.tileHeight(compact: compact), alignment: .leading)
                                .padding(.horizontal, 8)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.10)))
                            }
                        }
                    }
                }
                .padding(.horizontal, NowLayout.horizontalPadding)
            }
        }

        let (fedStore, fedState) = makeStore(events: fedEvents)
        let (noFeedStore, noFeedState) = makeStore(events: noFeedEvents)

        // Shot #10: Watch 41 mm & 45 mm Now (overdue, fed 3h40m ago, bottle ~4 oz) + 41 mm AOD
        try renderAndSave(nowScene(store: fedStore, state: fedState, compact: true),
                          width: 176, height: 215, name: "shot-10-watch-41mm-now-fed-3h40m")
        try renderAndSave(nowScene(store: fedStore, state: fedState, compact: false),
                          width: 198, height: 242, name: "shot-10-watch-45mm-now-fed-3h40m")
        let aodView = ZStack {
            Color.black
            WatchAODRingView(model: .from(state: fedState, now: now), compact: true)
                .padding(.top, NowLayout.heroTop(compact: true))
                .padding(.horizontal, NowLayout.horizontalPadding)
                .padding(.bottom, NowLayout.aodRingBottomPadding(compact: true))
        }
        try renderAndSave(aodView, width: 176, height: 215, name: "shot-10-watch-41mm-aod-fed-3h40m")

        // Shot #11: Watch 41 mm Now (no feed today, unchanged regression)
        try renderAndSave(nowScene(store: noFeedStore, state: noFeedState, compact: true),
                          width: 176, height: 215, name: "shot-11-watch-41mm-now-no-feed")
    }
}
