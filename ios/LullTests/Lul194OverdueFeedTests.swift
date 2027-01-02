import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-194: overdue feed shows time since last feed across Home, Live Activity, Dynamic Island, and Watch Smart Stack.
@MainActor final class Lul194OverdueFeedTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState

    private var harness: LayoutHarness?
    private var priorTint: StateTint = .asleep

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUp() async throws {
        Fmt.use24hOverride = false
        priorTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
    }

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
        TintState.shared.set(priorTint, animated: false)
        Fmt.use24hOverride = nil
    }

    private func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    private func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }

    private func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: end ?? start)
    }

    private func bottle(_ id: String, _ at: Date, ml: Double = 120, end: Date? = nil, useStartAsEnd: Bool = true, deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: id, type: EventKind.bottle, start: at, end: useStartAsEnd ? at : end,
                         payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"], updatedAt: at)
        e.deletedAt = deleted
        return e
    }

    private func breast(_ id: String, _ start: Date, end: Date?, sides: [String] = ["left"]) -> EventDTO {
        EventDTO(id: id, type: EventKind.breast, start: start, end: end,
                 payload: ["sides": .array(sides.map { .string($0) })], updatedAt: end ?? start)
    }

    private func feedRow(_ id: String = "feed-1", likely: Date, kind: String = PlanKind.feed, method: String? = "bottle",
                         ml: VolumeRange? = VolumeRange(min: 110, max: 130)) -> PlanRow {
        var r = PlanRow(id: id, kind: kind, earliest: likely.addingTimeInterval(-900), likely: likely, latest: likely.addingTimeInterval(900))
        r.method = method
        r.volumeMl = ml
        return r
    }

    private func makeCentre(events: [EventDTO], feed: PlanRow, now: Date, extraRows: [PlanRow] = [], planCreated: Date? = nil) -> RingCentre {
        let p = PlanDTO(rows: extraRows + [feed], dayStart: t(7, 0), createdAt: planCreated ?? t(7, 0))
        let h = HomeModel.make(events: events, plan: p, now: now, calendar: cal)
        let feeds = FeedPrediction.list(plan: p, events: events, home: h, now: now)
        return RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: feeds)
    }

    // MARK: - 1. Home RingCentre unit cases

    func testOverdueFeedShowsFedAgoAndShortFormDropIconAndVoiceOver() {
        let now = t(11, 41)
        let wake = sleep("s1", t(9, 30), t(10, 45)) // awake 56m
        let lastFeed = bottle("b1", t(8, 1))        // fed 3h 40m ago
        let feed = feedRow(likely: t(11, 5))
        let p = PlanDTO(rows: [feed], dayStart: t(7, 0), createdAt: t(9, 0))
        let h = HomeModel.make(events: [wake, lastFeed], plan: p, now: now, calendar: cal)
        let feeds = FeedPrediction.list(plan: p, events: [wake, lastFeed], home: h, now: now)
        let c = RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: feeds)

        XCTAssertEqual(c.label, "Feed overdue")
        XCTAssertEqual(c.tone, .overdue)
        XCTAssertEqual(c.seconds, 36 * 60)
        XCTAssertEqual(c.chip, "fed 3h 40m ago · awake 56m")
        XCTAssertEqual(c.chipShort, "fed 3h 40m ago")
        XCTAssertTrue(c.chipShowsLastFeed)
        XCTAssertEqual(DayRingChip.systemImage(for: c, chip: c.chip ?? "", isNight: false), "drop.fill")
        XCTAssertEqual(c.spoken, "Feed, 36 minutes late. Last feed 3 hours 40 minutes ago. Awake for 56 minutes.")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(c))

        // Card headline stays unchanged ("Feed overdue · was due 11:05 AM")
        let headline = h.headline(now: now, calendar: cal, plan: p, feeds: feeds)
        XCTAssertEqual(headline, "Feed overdue · was due 11:05\u{00A0}AM")
    }

    func testOverdueFeedFormatsSubHourWholeHourRunningFeedAndNoElapsed() {
        let now = t(11, 41)
        let wake = sleep("s1", t(9, 30), t(10, 45))

        // 42m ago
        let subHour = makeCentre(events: [wake, bottle("b1", t(10, 59))], feed: feedRow(likely: t(11, 23)), now: now, planCreated: t(11, 10))
        XCTAssertEqual(subHour.chip, "fed 42m ago · awake 56m")
        XCTAssertEqual(subHour.chipShort, "fed 42m ago")
        XCTAssertEqual(subHour.spoken, "Feed, 18 minutes late. Last feed 42 minutes ago. Awake for 56 minutes.")

        // 3h exact
        let exactHour = makeCentre(events: [wake, bottle("b1", t(8, 41))], feed: feedRow(likely: t(11, 5)), now: now, planCreated: t(9, 0))
        XCTAssertEqual(exactHour.chip, "fed 3h ago · awake 56m")
        XCTAssertEqual(exactHour.chipShort, "fed 3h ago")
        XCTAssertEqual(exactHour.spoken, "Feed, 36 minutes late. Last feed 3 hours ago. Awake for 56 minutes.")

        // Running breast feed counts from its start
        let running = makeCentre(events: [wake, breast("bf1", t(8, 1), end: nil)], feed: feedRow(likely: t(11, 5)), now: now, planCreated: t(9, 0))
        XCTAssertEqual(running.chip, "fed 3h 40m ago · awake 56m")

        // No wake / no dayStart (sinceKnown == false) -> no " · awake …" segment
        let pNoDay = PlanDTO(rows: [feedRow(likely: t(11, 5))], dayStart: nil, createdAt: t(9, 0))
        let hNoDay = HomeModel.make(events: [bottle("b1", t(8, 1))], plan: pNoDay, now: now, calendar: cal)
        let cNoDay = RingCentre(home: hNoDay, plan: pNoDay, now: now, calendar: cal,
                                feeds: FeedPrediction.list(plan: pNoDay, events: [bottle("b1", t(8, 1))], home: hNoDay, now: now))
        XCTAssertEqual(cNoDay.chip, "fed 3h 40m ago")
        XCTAssertNil(cNoDay.chipShort)
        XCTAssertEqual(cNoDay.spoken, "Feed, 36 minutes late. Last feed 3 hours 40 minutes ago.")
    }

    func testOverdueFeedWithNoLastFeedTodayFallsBackToWasDueWithClockIcon() {
        let now = t(11, 41)
        let wake = sleep("s1", t(9, 30), t(10, 45))
        let yesterdayBottle = bottle("b-prev", t(22, 0, day: 10))
        let c = makeCentre(events: [wake, yesterdayBottle], feed: feedRow(likely: t(11, 5)), now: now, planCreated: t(9, 0))

        XCTAssertEqual(c.label, "Feed overdue")
        XCTAssertFalse(c.chipShowsLastFeed)
        XCTAssertEqual(c.chip, "was due 11:05 · awake 56m")
        XCTAssertNil(c.chipShort)
        XCTAssertEqual(DayRingChip.systemImage(for: c, chip: c.chip ?? "", isNight: false), "clock")
        XCTAssertEqual(c.spoken, "Feed overdue, 36 minutes late, was due 11:05, awake for 56 minutes")
    }

    func testOverdueDreamFeedWhileAsleepAtNightShowsFedAgoAndAsleepElapsed() {
        let nightNow = t(2, 41, day: 12)
        let nightSleep = sleep("n1", t(1, 31, day: 12), nil) // asleep 1h 10m
        let eveningBottle = bottle("b-eve", t(23, 1, day: 11)) // fed 3h 40m ago
        let dream = feedRow("df-1", likely: t(2, 5, day: 12), kind: PlanKind.dreamFeed)
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 30, day: 11), likely: t(19, 45, day: 11), latest: t(20, 0, day: 11))
        let asleep = makeCentre(events: [eveningBottle, nightSleep], feed: dream, now: nightNow, extraRows: [bed], planCreated: t(23, 30, day: 11))

        XCTAssertEqual(asleep.label, "Dream feed overdue")
        XCTAssertTrue(asleep.chipShowsLastFeed)
        XCTAssertEqual(asleep.chip, "fed 3h 40m ago · asleep 1h 10m")
        XCTAssertEqual(asleep.chipShort, "fed 3h 40m ago")
        XCTAssertEqual(DayRingChip.systemImage(for: asleep, chip: asleep.chip ?? "", isNight: true), "drop.fill")
        XCTAssertEqual(asleep.spoken, "Dream feed, 36 minutes late. Last feed 3 hours 40 minutes ago. Asleep for 1 hour 10 minutes.")
    }

    func testOverdueNapMustWakeAndFeedNowAreUnchanged() {
        let now = t(15, 20)
        let wake = sleep("s1", t(11, 4), t(12, 38))
        let fed = bottle("b1", t(11, 40))

        // Overdue nap unchanged (keeps "was due" + clock icon)
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10),
                          gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), shouldWakeBy: t(15, 45), mustWakeBy: t(16, 0)))
        let pNap = PlanDTO(rows: [nap], dayStart: t(7, 0), createdAt: t(7, 0))
        let hNap = HomeModel.make(events: [wake, fed], plan: pNap, now: now, calendar: cal)
        let cNap = RingCentre(home: hNap, plan: pNap, now: now, calendar: cal)
        XCTAssertEqual(cNap.label, "Nap overdue")
        XCTAssertFalse(cNap.chipShowsLastFeed)
        XCTAssertEqual(cNap.chip, "was due 2:55 · awake 2h 42m")
        XCTAssertEqual(DayRingChip.systemImage(for: cNap, chip: cNap.chip ?? "", isNight: false), "clock")

        // Must wake unchanged
        let openNap = sleep("s2", t(14, 55), nil)
        let hWake = HomeModel.make(events: [wake, fed, openNap], plan: pNap, now: t(16, 20), calendar: cal)
        let cWake = RingCentre(home: hWake, plan: pNap, now: t(16, 20), calendar: cal)
        XCTAssertEqual(cWake.label, "Must wake")
        XCTAssertFalse(cWake.chipShowsLastFeed)
        XCTAssertEqual(cWake.chip, "was due 4:00 · asleep 1h 25m")
        XCTAssertEqual(DayRingChip.systemImage(for: cWake, chip: cWake.chip ?? "", isNight: false), "clock")

        // "Feed now" (first 15 min) regression: still shows "Since last feed" in the centre
        let dueNow = t(11, 15) // 10 min past 11:05 (< 15 min overdue threshold)
        let cDue = makeCentre(events: [sleep("s1", t(9, 30), t(10, 45)), bottle("b1", t(8, 1))], feed: feedRow(likely: t(11, 5)), now: dueNow, planCreated: t(9, 0))
        XCTAssertEqual(cDue.label, "Feed now")
        XCTAssertTrue(cDue.countsSinceLastFeed)
        XCTAssertEqual(cDue.elapsedLabel, "Since last feed")
        XCTAssertFalse(cDue.isOverdue)
        XCTAssertEqual(cDue.chip, "☀ Awake 30m")
    }

    // MARK: - 2. Rendered layout matrix (folded Duo, SE, 17 Pro, iPad right column x default, XXXL, AX5)

    func testOverdueFeedPillFitsWithoutTruncationOrWrapAcrossWidthsAndDynamicType() async throws {
        let now = t(11, 41)
        let ev = [sleep("s1", t(9, 30), t(10, 45)), bottle("b1", t(8, 1))]
        let p = PlanDTO(rows: [feedRow(likely: t(11, 5))], dayStart: t(7, 0), createdAt: t(9, 0))
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        let ring = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)

        let cases: [(name: String, device: LayoutHarness.Device, side: Double)] = [
            ("Folded Duo", .foldedDuo(), RingMetrics(width: 366).side),
            ("iPhone SE", .iPhoneSE, RingMetrics(width: 375).side),
            ("iPhone 17 Pro", .iPhone17Pro, RingMetrics(width: 402).side),
            ("iPad right column", .iPadPro13, RingMetrics.side(mode: .wide, columnWidth: 340, availableHeight: 700)),
        ]
        let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility5]

        for c in cases {
            for typeSize in sizes {
                let metrics = RingMetrics(side: c.side)
                let view = DayRingChip(home: h, ring: ring, palette: .day, now: now, stale: false, metrics: metrics, calendar: cal, plan: p)
                let lh = try LayoutHarness(view, device: c.device, typeSize: typeSize)
                harness = lh
                let settled = await lh.settle(["zoneChip"])
                XCTAssertTrue(settled, "\(c.name) \(typeSize): zoneChip settled")
                let frame = lh.frame("zoneChip")
                let maxAllowedWidth = DayRingChip.maxWidth(side: CGFloat(c.side))
                XCTAssertGreaterThan(frame.width, 20, "\(c.name) \(typeSize): visible width \(frame)")
                XCTAssertLessThanOrEqual(frame.width, maxAllowedWidth + 1.0, "\(c.name) \(typeSize): pill \(frame.width) fits inside \(maxAllowedWidth)")

                let singleLineRef = UIHostingController(
                    rootView: Label("fed 3h 40m ago", systemImage: "drop.fill")
                        .font(Theme.ui(DayRingChip.fontSize(side: CGFloat(c.side)), weight: .medium, relativeTo: DayRingCenter.centerTextStyle))
                        .fixedSize()
                        .environment(\.dynamicTypeSize, typeSize)
                ).sizeThatFits(in: CGSize(width: 2000, height: 400))
                let pad = DayRingChip.padding(layout: metrics.layout)
                let maxSingleLineHeight = singleLineRef.height + 2 * pad.vertical + 6
                XCTAssertLessThanOrEqual(frame.height, maxSingleLineHeight, "\(c.name) \(typeSize): pill must not wrap onto 2 lines (\(frame.height) vs \(maxSingleLineHeight))")

                await lh.close()
                harness = nil
            }
        }

        // Default text size shows the FULL pill across iPhone 17 Pro, iPhone SE, and iPad landscape (day awake + night asleep).
        // At XXXL, phone widths (330/335) and the longer asleep copy at iPad width (450) fall back to short ("fed 3h 40m ago"),
        // while awake at iPad width (450) may fit cleanly as full or short; AX5 always uses short across all sizes.
        XCTAssertTrue(Theme.stacksRows(.accessibility5))
        XCTAssertFalse(Theme.stacksRows(.xxxLarge))
        let awakeFull = "fed 3h 40m ago · awake 56m"
        let asleepFull = "fed 3h 40m ago · asleep 1h 10m"
        let short = "fed 3h 40m ago"
        for side in [CGFloat(330), CGFloat(335), CGFloat(450)] {
            XCTAssertEqual(
                DayRingChip.overdueFeedPillText(full: awakeFull, short: short, side: side, dynamicTypeSize: .large),
                awakeFull,
                "Default text size at side=\(side) must show full awake overdue-feed pill"
            )
            XCTAssertEqual(
                DayRingChip.overdueFeedPillText(full: asleepFull, short: short, side: side, dynamicTypeSize: .large),
                asleepFull,
                "Default text size at side=\(side) must show full asleep overdue-feed pill"
            )
            if side < 450 {
                XCTAssertEqual(
                    DayRingChip.overdueFeedPillText(full: awakeFull, short: short, side: side, dynamicTypeSize: .xxxLarge),
                    short,
                    "XXXL at phone side=\(side) must fall back cleanly to short overdue-feed pill"
                )
            } else {
                let xxxlWide = DayRingChip.overdueFeedPillText(full: awakeFull, short: short, side: side, dynamicTypeSize: .xxxLarge)
                XCTAssertTrue(
                    xxxlWide == awakeFull || xxxlWide == short,
                    "XXXL at iPad side=\(side) may fit cleanly as full or fall back to short (got \(xxxlWide))"
                )
            }
            XCTAssertEqual(
                DayRingChip.overdueFeedPillText(full: asleepFull, short: short, side: side, dynamicTypeSize: .xxxLarge),
                short,
                "XXXL asleep at side=\(side) must fall back cleanly to short overdue-feed pill"
            )
            XCTAssertEqual(
                DayRingChip.overdueFeedPillText(full: awakeFull, short: short, side: side, dynamicTypeSize: .accessibility5),
                short,
                "AX5 at side=\(side) must always use short overdue-feed pill"
            )
        }
    }

    // MARK: - 3. Live Activity ContentState codec & server fixtures

    func testContentStateDecodesWithoutLastFeedAtRoundTripsWithItAndKeepsFixturesValid() throws {
        // Missing key decodes as nil
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "babyName": "Theo",
          "babyColorIndex": 2,
          "showBabyName": true,
          "phase": "feed_overdue",
          "targetKind": "feed_now",
          "targetTimeAt": 1796987100
        }
        """
        let legacy = try JSONDecoder().decode(State.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.schemaVersion, 1)
        XCTAssertNil(legacy.lastFeedAt)
        XCTAssertNil(legacy.lastFeedDate)

        // Round-trip & wire preserve lastFeedAt
        let fedAt = t(8, 1)
        var withFeed = legacy
        withFeed.lastFeedAt = sec(fedAt)
        let roundTripped = try JSONDecoder().decode(State.self, from: JSONEncoder().encode(withFeed))
        XCTAssertEqual(roundTripped.lastFeedAt, sec(fedAt))
        XCTAssertEqual(roundTripped.lastFeedDate, fedAt)
        XCTAssertEqual(roundTripped.wire.lastFeedAt, sec(fedAt))
        XCTAssertEqual(roundTripped.schemaVersion, 1)

        // Existing server fixtures in live-activities.json still decode cleanly
        let fixturePath = #filePath.replacingOccurrences(of: "Lul194OverdueFeedTests.swift", with: "Fixtures/live-activities.json")
        let data = try Data(contentsOf: URL(fileURLWithPath: fixturePath))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let states = try XCTUnwrap(root["states"] as? [String: Any])
        for (name, raw) in states {
            let decoded = try JSONDecoder().decode(State.self, from: JSONSerialization.data(withJSONObject: raw))
            XCTAssertEqual(decoded.schemaVersion, 1, name)
        }
    }

    // MARK: - 4. LiveActivityProjection lastFeedAt parity

    func testLiveActivityProjectionLastFeedAtRulesMatchServerSpec() throws {
        let now = t(11, 41)
        let wake = sleep("s1", t(9, 30), t(10, 45))
        let feed = feedRow(likely: t(11, 5))
        let plan = PlanDTO(rows: [feed], dayStart: t(7, 0), createdAt: t(9, 0))

        func proj(_ events: [EventDTO], at: Date = now) -> State? {
            LiveActivityProjection.project(.init(
                babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: true,
                plan: plan, events: events, now: at, isNight: false, nightStartedAt: nil
            ))
        }

        // Within 24h (3h40m ago): sets lastFeedAt AND preserves awakeSinceAt
        let fed3h40 = bottle("b1", t(8, 1))
        let deletedNewer = bottle("b-del", t(9, 30), deleted: t(9, 35))
        let overdue = try XCTUnwrap(proj([wake, fed3h40, deletedNewer]))
        XCTAssertEqual(overdue.phaseKind, .feedOverdue)
        XCTAssertEqual(overdue.lastFeedAt, sec(t(8, 1)))
        XCTAssertEqual(overdue.awakeSinceAt, sec(t(10, 45)))

        // Running bottle (end == nil) counts
        let running = bottle("b-run", t(8, 1), end: nil, useStartAsEnd: false)
        XCTAssertEqual(proj([wake, running])?.lastFeedAt, sec(t(8, 1)))

        // 25h ago -> omitted
        let old25h = bottle("b-old", now.addingTimeInterval(-25 * 3600))
        XCTAssertNil(proj([wake, old25h])?.lastFeedAt)

        // Exact 24h boundary -> included
        let exact24h = bottle("b-24h", now.addingTimeInterval(-24 * 3600))
        XCTAssertEqual(proj([wake, exact24h])?.lastFeedAt, sec(exact24h.start))

        // No feed -> omitted
        XCTAssertNil(proj([wake])?.lastFeedAt)

        // feed_due & feed_upcoming -> omitted
        let due = try XCTUnwrap(proj([wake, fed3h40], at: t(11, 10)))
        XCTAssertEqual(due.phaseKind, .feedDue)
        XCTAssertNil(due.lastFeedAt)

        let upcoming = try XCTUnwrap(proj([wake, fed3h40], at: t(10, 45)))
        XCTAssertEqual(upcoming.phaseKind, .feedUpcoming)
        XCTAssertNil(upcoming.lastFeedAt)
    }

    // MARK: - 5. LullActivityPresentation ("Fed … ago", candidate drop order, DI, Smart Stack, VoiceOver)

    func testLiveActivityPresentationFedElapsedCandidateOrderAsleepAndFallback() {
        let now = t(11, 41)
        let dueAt = t(11, 5)
        let fedAt = t(8, 1)
        let wakeAt = t(10, 45)

        var state = State(
            babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .feedOverdue,
            planRowId: "feed-1", feedMethod: "bottle", feedAmountMl: 118,
            targetKind: .feedNow, targetTimeAt: sec(dueAt), volumeUnit: "oz", lastFeedAt: sec(fedAt)
        )
        state.awakeSinceAt = sec(wakeAt)

        let p = LullActivityPresentation(babyId: "b", style: .full, state: state, now: now, calendar: cal)
        XCTAssertEqual(p.elapsed, LullActivityPresentation.Elapsed(word: "Fed", since: fedAt, suffix: " ago"))
        XCTAssertEqual(p.lockScreenTargetCandidates, [
            .init(includeElapsed: true, label: "Bottle · was due 11:05 AM · ~4 oz"),
            .init(includeElapsed: true, label: "was due 11:05 AM"),
            .init(includeElapsed: true, label: ""),
        ])
        XCTAssertEqual(LullIslandExpandedBottomLine.orderedTargets(for: p), [
            "Bottle · was due 11:05 AM · ~4 oz",
            "Bottle · was due 11:05 AM",
            "was due 11:05 AM",
        ])
        XCTAssertEqual(
            p.accessibilityLabel,
            "Theo, Feed overdue, 36 minutes. Last fed 3 hours 40 minutes ago. Bottle, was due at 11:05 AM, about 4 fluid ounces."
        )

        // Watch Smart Stack (.compact) receives "Fed" elapsed automatically
        let compact = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: now, calendar: cal)
        XCTAssertEqual(LullWatchCard.elapsedLine(compact), LullActivityPresentation.Elapsed(word: "Fed", since: fedAt, suffix: " ago"))

        // Asleep (night feed overdue with asleepSinceAt): keeps today's behaviour
        var asleep = state
        asleep.isNight = true
        asleep.asleepSinceAt = sec(t(10, 31))
        let pAsleep = LullActivityPresentation(babyId: "b", style: .full, state: asleep, now: now, calendar: cal)
        XCTAssertNil(pAsleep.elapsed)
        XCTAssertEqual(pAsleep.asleepSince, t(10, 31))
        XCTAssertTrue(pAsleep.lockScreenTargetCandidates.isEmpty)

        // Segmented-night awake feed_overdue keeps "Fed …" candidate drop order (never falls back to empty candidates)
        var segAwake = state
        segAwake.isNight = true
        segAwake.segmentedNight = true
        let pSegAwake = LullActivityPresentation(babyId: "b", style: .full, state: segAwake, now: now, calendar: cal)
        XCTAssertEqual(pSegAwake.elapsed, LullActivityPresentation.Elapsed(word: "Fed", since: fedAt, suffix: " ago"))
        XCTAssertEqual(pSegAwake.lockScreenTargetCandidates, [
            .init(includeElapsed: true, label: "Bottle · was due 11:05 AM · ~4 oz"),
            .init(includeElapsed: true, label: "was due 11:05 AM"),
            .init(includeElapsed: true, label: ""),
        ])

        // Missing lastFeedAt: regression keeps "Awake" elapsed and today's candidate order
        var noFeed = state
        noFeed.lastFeedAt = nil
        let pNoFeed = LullActivityPresentation(babyId: "b", style: .full, state: noFeed, now: now, calendar: cal)
        XCTAssertEqual(pNoFeed.elapsed, LullActivityPresentation.Elapsed(word: "Awake", since: wakeAt, suffix: nil))
        XCTAssertEqual(pNoFeed.lockScreenTargetCandidates.last?.includeElapsed, false)
    }

    // MARK: - 6. Opt-in rendered snapshot harness (Shots #12–16, LULL_LUL194_SHOTS=1)

    /// Captures Shots #12–16 when `LULL_LUL194_SHOTS` is set (optional output dir via `LULL_LUL194_SHOT_DIR`).
    func testLiveActivityAndDynamicIslandVisualShots() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["LULL_LUL194_SHOTS"] != nil, "LULL_LUL194_SHOTS not set")
        let dir = env["LULL_LUL194_SHOT_DIR"] ?? (env["LULL_LUL194_SHOTS"].flatMap { $0.hasPrefix("/") ? $0 : nil })
        if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }

        let now = Date()
        let dueAt = now.addingTimeInterval(-36 * 60)
        let fedAt = now.addingTimeInterval(-(3 * 3600 + 40 * 60))
        let wakeAt = now.addingTimeInterval(-56 * 60)

        var fedState = State(
            babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .feedOverdue,
            planRowId: "feed-1", feedMethod: "bottle", feedAmountMl: 118,
            targetKind: .feedNow, targetTimeAt: sec(dueAt), volumeUnit: "oz", lastFeedAt: sec(fedAt)
        )
        fedState.awakeSinceAt = sec(wakeAt)

        var noFeedState = fedState
        noFeedState.lastFeedAt = nil

        let pFed = LullActivityPresentation(babyId: "00000000-0000-4000-8000-000000000001", style: .full, state: fedState, now: now, calendar: cal)
        let pIsland = LullActivityPresentation(babyId: "00000000-0000-4000-8000-000000000001", style: .full, state: fedState, now: now, calendar: cal, includeSide: false)
        let pNoFeed = LullActivityPresentation(babyId: "00000000-0000-4000-8000-000000000001", style: .full, state: noFeedState, now: now, calendar: cal)

        func save(_ image: UIImage, name: String) throws {
            let png = try XCTUnwrap(image.pngData())
            let att = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            att.name = name
            att.lifetime = .keepAlways
            add(att)
            if let dir { try png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png")) }
        }

        // Shot #12: Lock Screen Live Activity (iPhone 17 Pro width 370 pt)
        let lockPro = LullLockScreenCard(p: pFed)
            .frame(width: 370)
            .background(LullPalette.bg)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        try save(try await renderInWindow(lockPro, width: 370), name: "shot-12-lockscreen-17pro-fed-3h40m")

        // Shot #13: Lock Screen Live Activity (iPhone SE width 343 pt)
        let lockSE = LullLockScreenCard(p: pFed)
            .frame(width: 343)
            .background(LullPalette.bg)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        try save(try await renderInWindow(lockSE, width: 343), name: "shot-13-lockscreen-se-fed-3h40m")

        // Shot #14: Dynamic Island expanded (overdue, fed 3h40m ago)
        let expandedDI = VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: pIsland.symbol).foregroundStyle(pIsland.tint.color)
                    if let name = pIsland.babyName {
                        LullBabyDot(index: pIsland.babyColorIndex)
                        Text(name).font(LullActivityFont.ui(13, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(pIsland.phaseLabel).font(LullActivityFont.ui(15, .semibold)).foregroundStyle(LullPalette.text).lineLimit(1)
                Spacer(minLength: 4)
                LullActivityClockText(clock: pIsland.clock, countUpStyle: .minutesOnly)
                    .font(LullActivityFont.display(20, .semibold))
                    .foregroundStyle(pIsland.tint.color)
                    .lineLimit(1)
            }
            LullIslandExpandedBottomLine(p: pIsland)
            HStack(spacing: 8) {
                ForEach(Array(pIsland.pills.enumerated()), id: \.offset) { LullActivityPillButton(pill: $0.element) }
            }
        }
        .padding(16)
        .frame(width: 370)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        try save(try await renderInWindow(expandedDI, width: 370), name: "shot-14-island-expanded-fed-3h40m")

        // Shot #15: Dynamic Island compact (unchanged regression)
        let compactDI = HStack(spacing: 16) {
            LullIslandCompactLeading(p: pIsland)
            Spacer(minLength: 48)
            LullIslandCompactTrailing(p: pIsland)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(width: 210)
        .background(Color.black)
        .clipShape(Capsule())
        try save(try await renderInWindow(compactDI, width: 210), name: "shot-15-island-compact-regression")

        // Shot #16: Lock Screen Live Activity with no lastFeedAt (regression)
        let lockNoFeed = LullLockScreenCard(p: pNoFeed)
            .frame(width: 370)
            .background(LullPalette.bg)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        try save(try await renderInWindow(lockNoFeed, width: 370), name: "shot-16-lockscreen-no-lastfeed-regression")
    }

    private func renderInWindow(_ view: some View, width: CGFloat, scale: CGFloat = 2) async throws -> UIImage {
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
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
    }
}
