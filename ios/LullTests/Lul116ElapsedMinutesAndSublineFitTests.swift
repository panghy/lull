import SwiftUI
import XCTest
@testable import Lull

/// LUL-116: Live Activity minutes-only elapsed timers (abbreviated on Lock Screen + expanded Dynamic Island,
/// compact narrow `"0m"` / `"47m"` / `"1h 5m"` on Watch Smart Stack),
/// Lock Screen subline `< 90%` compaction (drop `"Awake …"` first; never drop item or due time),
/// and Watch Smart Stack subline fit (wrap cleanly or drop `"~120 ml"` rather than shrinking tiny).
/// Compact Dynamic Island (`m:ss`), past-must-wake `"6:00 late"` (LUL-138), and countdowns stay unchanged.
@MainActor final class Lul116ElapsedMinutesAndSublineFitTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul116ElapsedMinutesAndSublineFitTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let enUS = Locale(identifier: "en_US")

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    func base(_ phase: LullActivityPhase) -> State {
        State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: phase)
    }

    private func measureWidth(_ view: some View) -> CGFloat {
        UIHostingController(rootView: AnyView(view)).sizeThatFits(in: CGSize(width: 2000, height: 200)).width
    }

    // MARK: 1. Minutes-only elapsed formatting (under 1m, 14m, 1h05m, 12h & 24h)

    func testElapsedMinutesFormattingHasNoSecondsIn12hAnd24h() {
        for use24h in [false, true] {
            Fmt.use24hOverride = use24h
            let tag = use24h ? "24h" : "12h"

            // Under 1 minute: "<1 min" or "0 min", never blank, never seconds, never digital clock m:ss
            for seconds in [-5.0, 0.0, 15.0, 30.0, 59.0] {
                let s = Fmt.elapsedMinutes(seconds, locale: enUS, calendar: cal)
                XCTAssertFalse(s.isEmpty, "\(tag) \(seconds)s must never be blank")
                XCTAssertTrue(s == "0 min" || s == "<1 min", "\(tag) \(seconds)s got \"\(s)\"")
                XCTAssertFalse(s.contains(":"), "\(tag) \(seconds)s must not look like clock time: \"\(s)\"")
                XCTAssertFalse(s.contains("sec"), "\(tag) \(seconds)s must not show seconds: \"\(s)\"")
                XCTAssertFalse(s.hasPrefix("-") || s.hasPrefix("+") || s.hasPrefix("−"), "\(tag) \(seconds)s must be unsigned: \"\(s)\"")
            }

            // Under 1 hour: "1 min", "14 min" (even at 14:02 / 14:59), "59 min" — no seconds
            XCTAssertEqual(Fmt.elapsedMinutes(60, locale: enUS, calendar: cal), "1 min", tag)
            XCTAssertEqual(Fmt.elapsedMinutes(14 * 60, locale: enUS, calendar: cal), "14 min", tag)
            XCTAssertEqual(Fmt.elapsedMinutes(14 * 60 + 2, locale: enUS, calendar: cal), "14 min", "\(tag) 14:02 drops seconds")
            XCTAssertEqual(Fmt.elapsedMinutes(14 * 60 + 59, locale: enUS, calendar: cal), "14 min", "\(tag) 14:59 drops seconds")
            XCTAssertEqual(Fmt.elapsedMinutes(59 * 60 + 59, locale: enUS, calendar: cal), "59 min", tag)

            // From 1 hour: system abbreviated ("1 hr", "1 hr, 5 min" / "1 hr 5 min", "2 hr, 14 min") — no seconds
            let oneHour = Fmt.elapsedMinutes(3600, locale: enUS, calendar: cal)
            XCTAssertEqual(oneHour, "1 hr", tag)
            let oneHourFive = Fmt.elapsedMinutes(3600 + 5 * 60 + 2, locale: enUS, calendar: cal)
            XCTAssertTrue(oneHourFive == "1 hr, 5 min" || oneHourFive == "1 hr 5 min", "\(tag) 1h05m got \"\(oneHourFive)\"")
            XCTAssertFalse(oneHourFive.contains(":"), tag)
            XCTAssertFalse(oneHourFive.contains("sec"), tag)
            let twoFourteen = Fmt.elapsedMinutes(2 * 3600 + 14 * 60 + 35, locale: enUS, calendar: cal)
            XCTAssertTrue(twoFourteen.contains("2 hr") && twoFourteen.contains("14 min"), "\(tag) 2h14m got \"\(twoFourteen)\"")
            XCTAssertFalse(twoFourteen.contains("sec"), tag)
        }

        // Shared live Date.ComponentsFormatStyle matches expected fields and abbreviated output directly (Darwin Foundation)
        let origin = t(14, 0, 0)
        XCTAssertEqual(Fmt.elapsedMinutesStyle.fields, [.hour, .minute])
        var liveStyle = Fmt.elapsedMinutesStyle
        liveStyle.locale = enUS
        liveStyle.calendar = cal
        for subMin: TimeInterval in [0, 30, 59] {
            let live = liveStyle.format(origin..<origin.addingTimeInterval(subMin))
            XCTAssertFalse(live.isEmpty, "live style at \(Int(subMin))s must never be blank")
            XCTAssertTrue(live == "0 min" || live == "<1 min", "live style at \(Int(subMin))s got \"\(live)\"")
            XCTAssertFalse(live.contains(":"), "live style at \(Int(subMin))s must not look like clock time: \"\(live)\"")
            XCTAssertFalse(live.contains("sec"), "live style at \(Int(subMin))s must not show seconds: \"\(live)\"")
            let defaultLocale = Fmt.elapsedMinutesStyle.format(origin..<origin.addingTimeInterval(subMin))
            XCTAssertFalse(defaultLocale.isEmpty, "default-locale live style at \(Int(subMin))s must never be blank")
            XCTAssertFalse(defaultLocale.contains(":"), "default-locale live style at \(Int(subMin))s: \"\(defaultLocale)\"")
        }
        XCTAssertEqual(liveStyle.format(origin..<origin.addingTimeInterval(14 * 60 + 2)), "14 min")
        XCTAssertEqual(liveStyle.format(origin..<origin.addingTimeInterval(14 * 60 + 59)), "14 min", "14:59 floors cleanly without seconds")
        let h1m5 = liveStyle.format(origin..<origin.addingTimeInterval(3600 + 5 * 60 + 2))
        XCTAssertTrue(h1m5 == "1 hr, 5 min" || h1m5 == "1 hr 5 min", h1m5)
        XCTAssertFalse(h1m5.contains(":") || h1m5.contains("sec"), h1m5)
    }

    // MARK: 2. Presentation classification: count-up elapsed vs LUL-138 late vs countdowns

    func testUsesMinutesOnlyClockAppliesOnlyToCountUpElapsedAndPausedNeverLateOrCountdown() {
        let now = t(14, 14, 2)

        // Nursing (running and paused) -> minutes-only
        var nursing = base(.feedBreast)
        nursing.openEventId = "f1"; nursing.startedAt = sec(t(14, 0, 0))
        let pNursing = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: now, calendar: cal)
        XCTAssertEqual(pNursing.clock, .countUp(from: t(14, 0, 0)))
        XCTAssertNil(pNursing.clockSuffix)
        XCTAssertTrue(pNursing.usesMinutesOnlyClock, "running nursing uses minutes-only")

        var paused = nursing
        paused.localFeedPausedSec = 14 * 60 + 2
        let pPaused = LullActivityPresentation(babyId: "b", style: .full, state: paused, now: now, calendar: cal)
        XCTAssertEqual(pPaused.clock, .paused(seconds: 842))
        XCTAssertTrue(pPaused.usesMinutesOnlyClock, "paused nursing stays minutes-only")

        // Plain sleep (Asleep) -> minutes-only
        var nap = base(.nap)
        nap.openEventId = "s1"; nap.startedAt = sec(t(13, 9, 0))
        let pNap = LullActivityPresentation(babyId: "b", style: .full, state: nap, now: now, calendar: cal)
        XCTAssertEqual(pNap.clock, .countUp(from: t(13, 9, 0)))
        XCTAssertTrue(pNap.usesMinutesOnlyClock, "plain asleep count-up uses minutes-only")

        // Awake / overdue prompt count-ups -> minutes-only
        var feedOverdue = base(.feedOverdue)
        feedOverdue.targetKind = LullActivityTargetKind.feedNow.rawValue
        feedOverdue.targetTimeAt = sec(t(14, 0, 0))
        let pFeedOverdue = LullActivityPresentation(babyId: "b", style: .full, state: feedOverdue, now: now, calendar: cal)
        XCTAssertEqual(pFeedOverdue.clock, .countUp(from: t(14, 0, 0)))
        XCTAssertTrue(pFeedOverdue.usesMinutesOnlyClock)

        var putDownOverdue = base(.putDownOverdue)
        putDownOverdue.targetKind = LullActivityTargetKind.napOverdue.rawValue
        putDownOverdue.targetTimeAt = sec(t(14, 0, 0))
        let pPutDownOverdue = LullActivityPresentation(babyId: "b", style: .full, state: putDownOverdue, now: now, calendar: cal)
        XCTAssertTrue(pPutDownOverdue.usesMinutesOnlyClock)

        // Out of scope / UNCHANGED: past-must-wake "6:00 late" (LUL-138) keeps m:ss
        var mustWake = base(.napMustWake)
        mustWake.openEventId = "s1"; mustWake.startedAt = sec(t(12, 30, 0))
        mustWake.targetKind = LullActivityTargetKind.wakeNow.rawValue
        mustWake.targetTimeAt = sec(t(14, 8, 2))
        let pLate = LullActivityPresentation(babyId: "b", style: .full, state: mustWake, now: now, calendar: cal)
        XCTAssertEqual(pLate.clock, .countUp(from: t(14, 8, 2)))
        XCTAssertEqual(pLate.clockSuffix, "late")
        XCTAssertFalse(pLate.usesMinutesOnlyClock, "LUL-138 past-must-wake '6:00 late' must keep m:ss")

        // Out of scope / UNCHANGED: countdowns keep m:ss
        var wakeSoon = base(.napWakeSoon)
        wakeSoon.startedAt = sec(t(13, 0, 0))
        wakeSoon.windowStartAt = sec(t(14, 0, 0)); wakeSoon.windowEndAt = sec(t(14, 30, 0))
        wakeSoon.targetKind = LullActivityTargetKind.wakeIn.rawValue; wakeSoon.targetTimeAt = sec(t(14, 30, 0))
        let pCountdown = LullActivityPresentation(babyId: "b", style: .full, state: wakeSoon, now: now, calendar: cal)
        XCTAssertEqual(pCountdown.clock, .countDown(to: t(14, 30, 0)))
        XCTAssertFalse(pCountdown.usesMinutesOnlyClock, "countdowns must stay m:ss")

        var putDownSoon = base(.putDownSoon)
        putDownSoon.windowStartAt = sec(t(14, 0, 0)); putDownSoon.windowEndAt = sec(t(14, 35, 0))
        putDownSoon.targetKind = LullActivityTargetKind.idealDown.rawValue; putDownSoon.targetTimeAt = sec(t(14, 35, 0))
        XCTAssertFalse(LullActivityPresentation(babyId: "b", style: .full, state: putDownSoon, now: now, calendar: cal).usesMinutesOnlyClock)
    }

    // MARK: 3. Lock Screen & Expanded DI wire minutes-only; Compact DI & LUL-138 late stay m:ss

    func testLockScreenAndExpandedDIWireMinutesOnlyWhileCompactDIAndLateKeepDigital() throws {
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let widgets = try source("LullWidgets/LullWidgets.swift")
        let fmt = try source("LullLiveActivityShared/Fmt.swift")

        XCTAssertTrue(fmt.contains("Date.ComponentsFormatStyle(style: .abbreviated, fields: [.hour, .minute])"))
        XCTAssertTrue(fmt.contains("TimeDataSource<Range<Date>>.dateRange(startingAt: since)"))
        XCTAssertTrue(views.contains("countUpStyle: .minutesOnly"), "Lock Screen clock uses minutes-only")
        XCTAssertTrue(views.contains("Fmt.elapsedMinutesText(since: from)"), "LullActivityClockText uses live minutes-only text")
        XCTAssertTrue(views.contains("Text(\"Asleep · \") + Fmt.elapsedMinutesText(since: since)"), "Night feed asleep subline also drops seconds")
        XCTAssertTrue(widgets.contains("countUpStyle: .minutesOnly"), "Expanded Dynamic Island trailing clock uses minutes-only")

        // Compact Dynamic Island (`LullIslandTimerText`) stays completely unchanged on live m:ss / h:mm:ss
        XCTAssertEqual(LullIslandTimerText.shortPlaceholder, "00:00")
        XCTAssertEqual(LullIslandTimerText.widest, "0:00:00")
        XCTAssertEqual(LullIslandTimerText.label(seconds: 14 * 60 + 2), "14:02")
        XCTAssertEqual(LullIslandTimerText.label(seconds: 3600 + 5 * 60), "1:05:00")

        // Lock Screen card & clock text render cleanly across 12h/24h at 14m, 1h05m, <1m, paused, and LUL-138 late
        let now = Date()
        for use24h in [false, true] {
            Fmt.use24hOverride = use24h
            for elapsed in [30.0, 14 * 60 + 2, 3600 + 5 * 60 + 2] as [TimeInterval] {
                var s = base(.feedBreast)
                s.openEventId = "f1"; s.feedSide = "left"; s.startedAt = sec(now.addingTimeInterval(-elapsed))
                let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: now, calendar: cal)
                let size = UIHostingController(rootView: AnyView(LullLockScreenCard(p: p).frame(width: 343)))
                    .sizeThatFits(in: CGSize(width: 343, height: 2000))
                XCTAssertGreaterThan(size.height, 0, "Lock Screen renders at \(elapsed)s (24h=\(use24h))")

                let wClock = measureWidth(LullActivityClockText(clock: p.clock, countUpStyle: .minutesOnly)
                    .font(LullActivityFont.display(28, .semibold, relativeTo: .title)))
                XCTAssertGreaterThan(wClock, 0)
            }

            // Paused nursing renders minutes-only width matching Fmt.elapsedMinutes (never "14:02")
            let wPausedMin = measureWidth(LullActivityClockText(clock: .paused(seconds: 14 * 60 + 2), countUpStyle: .minutesOnly)
                .font(LullActivityFont.display(28, .semibold, relativeTo: .title)))
            let wExpectedMin = measureWidth(Text(Fmt.elapsedMinutes(14 * 60 + 2)).monospacedDigit()
                .font(LullActivityFont.display(28, .semibold, relativeTo: .title)))
            XCTAssertEqual(wPausedMin, wExpectedMin, accuracy: 0.5)
        }
    }

    // MARK: 4. VoiceOver for Lock Screen and Expanded Dynamic Island

    func testVoiceOverReadsFeedingAndAsleepMinutesMatchingDisplayIn12hAnd24h() throws {
        let start = t(14, 0, 0)

        // Nursing without side at 14m 0s, 14m 02s, 14m 59s -> "Feeding for 14 minutes" (both 12h and 24h)
        var nursing = base(.feedBreast)
        nursing.openEventId = "f1"; nursing.startedAt = sec(start)
        for secOffset in [0, 2, 59] {
            let now = t(14, 14, secOffset)
            Fmt.use24hOverride = false
            let lock12 = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: now, calendar: cal)
            let di12 = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: now, calendar: cal, includeSide: false)
            XCTAssertEqual(lock12.accessibilityLabel, "Theo, Feeding for 14 minutes, Started 2:00 PM", "\(secOffset)s 12h")
            XCTAssertEqual(di12.accessibilityLabel, lock12.accessibilityLabel, "Expanded DI matches Lock Screen VO")

            Fmt.use24hOverride = true
            let lock24 = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: now, calendar: cal)
            let di24 = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: now, calendar: cal, includeSide: false)
            XCTAssertEqual(lock24.accessibilityLabel, "Theo, Feeding for 14 minutes, Started 14:00", "\(secOffset)s 24h")
            XCTAssertEqual(di24.accessibilityLabel, lock24.accessibilityLabel)
        }

        // Nursing at 1 h 05 (1h 05m 02s) -> "Feeding for 1 hour 5 minutes"
        Fmt.use24hOverride = false
        let p1h05 = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: t(15, 5, 2), calendar: cal)
        XCTAssertEqual(p1h05.accessibilityLabel, "Theo, Feeding for 1 hour 5 minutes, Started 2:00 PM")

        // Nursing under 1 min (30 s) -> "Feeding for under a minute"
        let pUnder1 = LullActivityPresentation(babyId: "b", style: .full, state: nursing, now: t(14, 0, 30), calendar: cal)
        XCTAssertEqual(pUnder1.accessibilityLabel, "Theo, Feeding for under a minute, Started 2:00 PM")

        // Nursing with side
        var leftNursing = nursing; leftNursing.feedSide = "left"
        let pLeft = LullActivityPresentation(babyId: "b", style: .full, state: leftNursing, now: t(14, 14, 2), calendar: cal)
        XCTAssertEqual(pLeft.accessibilityLabel, "Theo, Feeding, Left for 14 minutes, Started 2:00 PM")

        // Asleep for 14 minutes / 1 hour 5 minutes
        var nap = base(.nap)
        nap.openEventId = "s1"; nap.startedAt = sec(start)
        let pAsleep14 = LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(14, 14, 2), calendar: cal)
        XCTAssertEqual(pAsleep14.accessibilityLabel, "Theo, Asleep for 14 minutes")
        let pAsleep1h05 = LullActivityPresentation(babyId: "b", style: .full, state: nap, now: t(15, 5, 2), calendar: cal)
        XCTAssertEqual(pAsleep1h05.accessibilityLabel, "Theo, Asleep for 1 hour 5 minutes")

        // Past-must-wake LUL-138 VoiceOver stays unchanged
        var mustWake = base(.napMustWake)
        mustWake.openEventId = "s1"; mustWake.startedAt = sec(t(9, 20))
        mustWake.targetKind = LullActivityTargetKind.wakeNow.rawValue; mustWake.targetTimeAt = sec(t(10, 56))
        let pLate = LullActivityPresentation(babyId: "b", style: .full, state: mustWake, now: t(11, 2), calendar: cal)
        XCTAssertEqual(pLate.accessibilityLabel, "Theo, Wake now, 6 minutes late, was due at 10:56 AM.")

        // Expanded DI center exposes accessibilityLabel and trailing clock is hidden from VO
        let widgets = try source("LullWidgets/LullWidgets.swift")
        XCTAssertTrue(widgets.contains(".accessibilityLabel(p.accessibilityLabel)"))
    }

    // MARK: 5. Lock Screen subline overflow compaction (< 90% drops "Awake …" first)

    func testLockScreenSublineDropsAwakeFirstWhenScaleWouldFallBelow90PercentAndNeverDropsItemOrDueTime() throws {
        XCTAssertEqual(LullLockScreenCard.sublineMinScaleBeforeCompaction, 0.9, accuracy: 1e-9)
        XCTAssertTrue(LullLockScreenCard.shouldDropElapsed(fullWidth: 377, availableWidth: 311), "82.5% < 90% drops Awake …")
        XCTAssertTrue(LullLockScreenCard.shouldDropElapsed(fullWidth: 346, availableWidth: 311), "89.9% < 90% drops Awake …")
        XCTAssertFalse(LullLockScreenCard.shouldDropElapsed(fullWidth: 345, availableWidth: 311), "90.1% >= 90% keeps Awake …")
        XCTAssertFalse(LullLockScreenCard.shouldDropElapsed(fullWidth: 300, availableWidth: 311), "100% keeps Awake …")

        let roomSE: CGFloat = 375 - 2 * 16 - 2 * 16   // 311 pt
        func measureCandidate(_ c: LullActivityPresentation.LockScreenTargetCandidate, elapsedText: String) -> CGFloat {
            let line = c.includeElapsed ? "\(elapsedText) · \(c.label)" : c.label
            return measureWidth(Text(line)
                .font(LullActivityFont.ui(LullLockScreenCard.sublineFontSize, .medium))
                .monospacedDigit().fixedSize().environment(\.dynamicTypeSize, .large))
        }
        /// Simulates `LullLockScreenCard.targetRow` `ViewThatFits(in: .horizontal)` with `>= 90%` threshold per non-final candidate.
        func pickCandidate(for p: LullActivityPresentation, elapsedText: String, room: CGFloat) -> (candidate: LullActivityPresentation.LockScreenTargetCandidate, scale: CGFloat) {
            for c in p.lockScreenTargetCandidates.dropLast() {
                let w = measureCandidate(c, elapsedText: elapsedText)
                if w <= room { return (c, 1.0) }
                if w * LullLockScreenCard.sublineMinScaleBeforeCompaction <= room { return (c, LullLockScreenCard.sublineMinScaleBeforeCompaction) }
            }
            let last = p.lockScreenTargetCandidates.last!
            let w = measureCandidate(last, elapsedText: elapsedText)
            return (last, min(1.0, room / max(1, w)))
        }

        // Exact SE widest subline from spec: Dream feed overdue with Awake 2 hr, 5 min, ~120 ml, was due 12:58 PM
        var dream = base(.feedOverdue)
        dream.isDreamFeed = true
        dream.feedMethod = "bottle"
        dream.feedAmountMl = 120
        dream.targetKind = LullActivityTargetKind.feedNow.rawValue
        dream.targetTimeAt = sec(t(12, 58))
        dream.awakeSinceAt = sec(Date().addingTimeInterval(-(2 * 3600 + 5 * 60)))

        Fmt.use24hOverride = false
        let pDream = LullActivityPresentation(babyId: "b", style: .full, state: dream, now: Date(), calendar: cal)
        XCTAssertEqual(pDream.targetLabel, "Dream feed · was due 12:58 PM · ~120 ml")
        XCTAssertEqual(pDream.lockScreenTargetCandidates.count, 3, "no duplicate final candidate: full+elapsed, full, method+time")
        XCTAssertEqual(pDream.lockScreenTargetCandidates, [
            .init(includeElapsed: true, label: "Dream feed · was due 12:58 PM · ~120 ml"),
            .init(includeElapsed: false, label: "Dream feed · was due 12:58 PM · ~120 ml"),
            .init(includeElapsed: false, label: "Dream feed · was due 12:58 PM"),
        ])

        var dreamNoVol = dream
        dreamNoVol.feedMethod = "breast"
        dreamNoVol.feedAmountMl = nil
        let pDreamNoVol = LullActivityPresentation(babyId: "b", style: .full, state: dreamNoVol, now: Date(), calendar: cal)
        XCTAssertEqual(pDreamNoVol.lockScreenTargetCandidates, [
            .init(includeElapsed: true, label: "Dream feed · was due 12:58 PM"),
            .init(includeElapsed: false, label: "Dream feed · was due 12:58 PM"),
        ], "no duplicate final candidate when dream feed has no suffix")

        // Candidate 0 includes Awake … and overflows SE (< 90%); Candidate 1 drops Awake … first and keeps Dream feed + ~120 ml + 12:58 PM at >= 90%!
        let c0 = pDream.lockScreenTargetCandidates[0]
        XCTAssertTrue(c0.includeElapsed)
        let wC0 = measureCandidate(c0, elapsedText: "Awake 2 hr, 5 min")
        XCTAssertTrue(LullLockScreenCard.shouldDropElapsed(fullWidth: wC0, availableWidth: roomSE),
                      "full Dream feed line (\(wC0) pt) needs < 90% on SE (\(roomSE) pt)")

        let chosenSE = pickCandidate(for: pDream, elapsedText: "Awake 2 hr, 5 min", room: roomSE)
        XCTAssertFalse(chosenSE.candidate.includeElapsed, "Awake … must drop first on SE")
        XCTAssertTrue(chosenSE.candidate.label.contains("Dream feed"), "item must never be dropped: \(chosenSE.candidate.label)")
        XCTAssertTrue(chosenSE.candidate.label.contains("12:58 PM"), "due time must never be dropped: \(chosenSE.candidate.label)")
        XCTAssertTrue(chosenSE.candidate.label.contains("~120 ml"), "amount stays once Awake drops: \(chosenSE.candidate.label)")
        XCTAssertGreaterThanOrEqual(chosenSE.scale, 0.9, "remaining subline fits at >= 90% on SE")

        // Even at extreme narrow width (e.g. 200 pt), item + due time are NEVER dropped
        let chosenExtreme = pickCandidate(for: pDream, elapsedText: "Awake 2 hr, 5 min", room: 200)
        XCTAssertFalse(chosenExtreme.candidate.includeElapsed)
        XCTAssertTrue(chosenExtreme.candidate.label.contains("Dream feed"), "item never dropped: \(chosenExtreme.candidate.label)")
        XCTAssertTrue(chosenExtreme.candidate.label.contains("12:58 PM"), "due time never dropped: \(chosenExtreme.candidate.label)")

        // Non-feed-prompt Lock Screen subline (e.g. putDownSoon / snoozed) also wires 90% ViewThatFits dropping Awake … first
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        XCTAssertTrue(views.contains("Self.sublineMinScaleBeforeCompaction"), "Lock Screen targetRow enforces 90% threshold")
    }

    // MARK: 6. Smart Stack subline fit (152 / 170 / 188 pt wraps cleanly or drops "~120 ml")

    func testSmartStackSublineWrapsOrDropsAmountRatherThanShrinkingBelowMinimumLegibleScale() {
        XCTAssertEqual(LullWatchCard.smartStackWidths, [152, 170, 188])
        XCTAssertGreaterThanOrEqual(LullWatchCard.sublineLegibleMinScale, 0.85)

        // Amount stripping works for both orderings and both ml & oz, and preserves due time
        XCTAssertEqual(LullWatchCard.sublineWithoutAmount("~120 ml · was due 1:29a"), "was due 1:29a")
        XCTAssertEqual(LullWatchCard.sublineWithoutAmount("was due 1:29a · ~120 ml"), "was due 1:29a")
        XCTAssertEqual(LullWatchCard.sublineWithoutAmount("was due 12:58p · ~4 oz"), "was due 12:58p")
        XCTAssertEqual(LullWatchCard.sublineWithoutAmount("~10:30p · ~115 ml"), "~10:30p")
        XCTAssertEqual(LullWatchCard.sublineWithoutAmount("~3.5 oz · due 1:29a"), "due 1:29a")
        XCTAssertNil(LullWatchCard.sublineWithoutAmount("Paused"))
        XCTAssertNil(LullWatchCard.sublineWithoutAmount("Ideal 2:30p"))
        XCTAssertNil(LullWatchCard.sublineWithoutAmount("Was due 12:58p"))
        XCTAssertNil(LullWatchCard.sublineWithoutAmount("~10:30p"), "approximate time is NOT an amount")

        // Clean 2-line wrapping splits at " · " cleanly
        XCTAssertEqual(LullWatchCard.wrappedSubline("was due 1:29a · ~120 ml"), "was due 1:29a\n~120 ml")
        XCTAssertEqual(LullWatchCard.wrappedSubline("~120 ml · was due 1:29a"), "~120 ml\nwas due 1:29a")
        XCTAssertEqual(LullWatchCard.wrappedSubline("Was due 12:58p"), "Was due\n12:58p")

        // Simulate `LullWatchSublineFitText` selection at 152, 170, and 188 pt
        func measureLines(_ text: String, scale: CGFloat) -> CGFloat {
            let font = LullActivityFont.ui(LullWatchCard.sublineFontSize * scale, .medium)
            return measureWidth(Text(text).font(font).multilineTextAlignment(.leading).fixedSize())
        }
        func pickSmartStackSubline(_ sub: String, cardWidth: CGFloat) -> (text: String, scale: CGFloat, wrapped: Bool, droppedAmount: Bool) {
            let room = LullWatchCard.columnWidth(cardWidth: cardWidth)
            let oneLine = LullWatchCard.phaseText(sub)
            for k in LullWatchCard.sublineLegibleScales {
                if measureLines(oneLine, scale: k) <= room { return (oneLine, k, false, false) }
            }
            if let twoLine = LullWatchCard.wrappedSubline(sub) {
                for k in LullWatchCard.sublineLegibleScales {
                    if measureLines(twoLine, scale: k) <= room { return (twoLine, k, true, false) }
                }
            }
            if let fb = LullWatchCard.sublineWithoutAmount(sub) {
                let fbOne = LullWatchCard.phaseText(fb)
                for k in LullWatchCard.sublineLegibleScales {
                    if measureLines(fbOne, scale: k) <= room { return (fbOne, k, false, true) }
                }
                if let fbTwo = LullWatchCard.wrappedSubline(fb) {
                    for k in LullWatchCard.sublineLegibleScales {
                        if measureLines(fbTwo, scale: k) <= room { return (fbTwo, k, true, true) }
                    }
                }
                return (fbOne, LullWatchCard.sublineMinScale, true, true)
            }
            return (oneLine, LullWatchCard.sublineMinScale, true, false)
        }

        // Dream feed overdue at 1:29a and 12:58p, both orderings, across 152 / 170 / 188 pt
        var dream = base(.feedOverdue)
        dream.isDreamFeed = true; dream.feedMethod = "bottle"; dream.feedAmountMl = 120
        dream.targetKind = LullActivityTargetKind.feedNow.rawValue; dream.targetTimeAt = sec(t(1, 29))
        let pDreamCompact = LullActivityPresentation(babyId: "b", style: .compact, state: dream, now: t(1, 37), calendar: cal)
        XCTAssertEqual(pDreamCompact.phaseLabel, "Dream feed overdue")
        let subFromPresentation = LullWatchCard.subline(pDreamCompact) ?? ""
        XCTAssertEqual(subFromPresentation, "was due 1:29a · ~120 ml")
        XCTAssertEqual(LullWatchCard.sublineFallback(pDreamCompact), "was due 1:29a")

        for sub in [subFromPresentation, "~120 ml · was due 1:29a", "was due 12:58p · ~120 ml"] {
            let expectedTime = sub.contains("1:29a") ? "1:29a" : "12:58p"
            for width in LullWatchCard.smartStackWidths {
                let picked = pickSmartStackSubline(sub, cardWidth: width)
                XCTAssertGreaterThanOrEqual(picked.scale, LullWatchCard.sublineLegibleMinScale,
                                            "\(Int(width)) pt \"\(sub)\" must never shrink below \(LullWatchCard.sublineLegibleMinScale): picked \(picked)")
                XCTAssertTrue(picked.wrapped || picked.droppedAmount,
                              "\(Int(width)) pt \"\(sub)\" wraps or drops amount rather than shrinking tiny on 1 line: \(picked)")
                XCTAssertTrue(picked.text.contains(expectedTime),
                              "\(Int(width)) pt \"\(sub)\" must never drop due time \(expectedTime): \(picked.text)")
                if picked.droppedAmount {
                    XCTAssertFalse(picked.text.contains("120 ml"), "amount cleanly dropped: \(picked.text)")
                }
            }
        }

        // Render LullWatchCard at 152, 170, and 188 pt to confirm layout builds cleanly
        for width in LullWatchCard.smartStackWidths {
            let size = UIHostingController(rootView: AnyView(LullWatchCard(p: pDreamCompact).frame(width: width)))
                .sizeThatFits(in: CGSize(width: width, height: 2000))
            XCTAssertGreaterThan(size.height, 0, "Smart Stack renders at \(Int(width)) pt")
        }
    }

    // MARK: 7. Smart Stack compact narrow minutes-only count-up timers ("0m", "47m", "1h 5m")

    func testCompactElapsedMinutesFormattingForSmartStackIn12hAnd24h() {
        for use24h in [false, true] {
            Fmt.use24hOverride = use24h
            let tag = use24h ? "24h" : "12h"

            for seconds in [-5.0, 0.0, 15.0, 30.0, 59.0] as [TimeInterval] {
                let s = Fmt.compactElapsedMinutes(seconds, locale: enUS, calendar: cal)
                XCTAssertFalse(s.isEmpty, "\(tag) \(seconds)s must never be blank")
                XCTAssertTrue(s == "0m" || s == "<1m", "\(tag) \(seconds)s got \"\(s)\"")
                XCTAssertFalse(s.contains(":"), "\(tag) \(seconds)s must not look like clock time: \"\(s)\"")
                XCTAssertFalse(s.contains("s"), "\(tag) \(seconds)s must not show seconds: \"\(s)\"")
                XCTAssertFalse(s.hasPrefix("-") || s.hasPrefix("+") || s.hasPrefix("−"), "\(tag) \(seconds)s must be unsigned: \"\(s)\"")
            }

            XCTAssertEqual(Fmt.compactElapsedMinutes(60, locale: enUS, calendar: cal), "1m", tag)
            XCTAssertEqual(Fmt.compactElapsedMinutes(14 * 60 + 2, locale: enUS, calendar: cal), "14m", tag)
            XCTAssertEqual(Fmt.compactElapsedMinutes(47 * 60 + 11, locale: enUS, calendar: cal), "47m", "\(tag) 47:11 drops seconds")
            XCTAssertEqual(Fmt.compactElapsedMinutes(59 * 60 + 59, locale: enUS, calendar: cal), "59m", tag)
            XCTAssertEqual(Fmt.compactElapsedMinutes(3600, locale: enUS, calendar: cal), "1h", tag)
            XCTAssertEqual(Fmt.compactElapsedMinutes(3600 + 5 * 60 + 2, locale: enUS, calendar: cal), "1h 5m", "\(tag) 1h05m02s")
            XCTAssertEqual(Fmt.compactElapsedMinutes(2 * 3600 + 14 * 60 + 35, locale: enUS, calendar: cal), "2h 14m", "\(tag) 2h14m35s")
        }

        let origin = t(14, 0, 0)
        XCTAssertEqual(Fmt.compactElapsedMinutesStyle.fields, [.hour, .minute])
        var liveStyle = Fmt.compactElapsedMinutesStyle
        liveStyle.locale = enUS
        liveStyle.calendar = cal
        for subMin: TimeInterval in [0, 30, 59] {
            let live = liveStyle.format(origin..<origin.addingTimeInterval(subMin))
            XCTAssertFalse(live.isEmpty, "compact live style at \(Int(subMin))s must never be blank")
            XCTAssertTrue(live == "0m" || live == "<1m", "compact live style at \(Int(subMin))s got \"\(live)\"")
            XCTAssertFalse(live.contains(":"), "compact live style at \(Int(subMin))s must not look like clock time: \"\(live)\"")
            XCTAssertFalse(live.contains("s"), "compact live style at \(Int(subMin))s must not show seconds: \"\(live)\"")
            let defaultLocale = Fmt.compactElapsedMinutesStyle.format(origin..<origin.addingTimeInterval(subMin))
            XCTAssertFalse(defaultLocale.isEmpty, "default-locale compact live style at \(Int(subMin))s must never be blank")
            XCTAssertFalse(defaultLocale.contains(":"), "default-locale compact live style at \(Int(subMin))s: \"\(defaultLocale)\"")
        }
        XCTAssertEqual(liveStyle.format(origin..<origin.addingTimeInterval(47 * 60 + 11)), "47m")
        XCTAssertEqual(liveStyle.format(origin..<origin.addingTimeInterval(14 * 60 + 59)), "14m")
        XCTAssertEqual(liveStyle.format(origin..<origin.addingTimeInterval(3600)), "1h")
        XCTAssertEqual(liveStyle.format(origin..<origin.addingTimeInterval(3600 + 5 * 60 + 2)), "1h 5m")
    }

    func testSmartStackCountUpUsesCompactMinutesOnlyWhileCountdownsAndLateStayDigital() throws {
        let fmt = try source("LullLiveActivityShared/Fmt.swift")
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        XCTAssertTrue(fmt.contains("Date.ComponentsFormatStyle(style: .narrow, fields: [.hour, .minute])"),
                      "Smart Stack uses compact narrow Date.ComponentsFormatStyle")
        XCTAssertTrue(views.contains("Fmt.compactElapsedMinutesText(since: from)"),
                      "LullActivityClockText renders compact live minutes-only text")
        XCTAssertTrue(views.contains("countUpStyle: Self.clockCountUpStyle(for: p)"),
                      "LullWatchCard wires compact minutes-only count-up style")

        let now = t(14, 47, 11)

        for use24h in [false, true] {
            Fmt.use24hOverride = use24h
            let tag = use24h ? "24h" : "12h"

            // Dream feed overdue across <1m, 47m11s, and 1h05m02s -> .compactMinutesOnly
            for elapsed in [30.0, 47 * 60 + 11, 3600 + 5 * 60 + 2] as [TimeInterval] {
                var dream = base(.feedOverdue)
                dream.isDreamFeed = true; dream.feedMethod = "bottle"; dream.feedAmountMl = 120
                dream.targetKind = LullActivityTargetKind.feedNow.rawValue
                dream.targetTimeAt = sec(now.addingTimeInterval(-elapsed))
                let pDream = LullActivityPresentation(babyId: "b", style: .compact, state: dream, now: now, calendar: cal)
                XCTAssertEqual(LullWatchCard.clockCountUpStyle(for: pDream), .compactMinutesOnly,
                               "\(tag) Dream feed overdue at \(Int(elapsed))s uses compact minutes-only")

                for width in LullWatchCard.smartStackWidths {
                    let size = UIHostingController(rootView: AnyView(LullWatchCard(p: pDream).frame(width: width)))
                        .sizeThatFits(in: CGSize(width: width, height: 2000))
                    XCTAssertGreaterThan(size.height, 0, "\(tag) Smart Stack renders at \(Int(width)) pt (\(Int(elapsed))s)")
                }
            }

            // Plain sleep, running/paused nursing, and nap overdue -> .compactMinutesOnly
            var nap = base(.nap)
            nap.openEventId = "s1"; nap.startedAt = sec(t(13, 42, 9))
            XCTAssertEqual(
                LullWatchCard.clockCountUpStyle(for: LullActivityPresentation(babyId: "b", style: .compact, state: nap, now: now, calendar: cal)),
                .compactMinutesOnly, tag
            )

            var nursing = base(.feedBreast)
            nursing.openEventId = "f1"; nursing.startedAt = sec(t(14, 0, 0))
            XCTAssertEqual(
                LullWatchCard.clockCountUpStyle(for: LullActivityPresentation(babyId: "b", style: .compact, state: nursing, now: now, calendar: cal)),
                .compactMinutesOnly, tag
            )
            nursing.localFeedPausedSec = 47 * 60 + 11
            XCTAssertEqual(
                LullWatchCard.clockCountUpStyle(for: LullActivityPresentation(babyId: "b", style: .compact, state: nursing, now: now, calendar: cal)),
                .compactMinutesOnly, "\(tag) paused nursing"
            )

            var putDownOverdue = base(.putDownOverdue)
            putDownOverdue.targetKind = LullActivityTargetKind.napOverdue.rawValue
            putDownOverdue.targetTimeAt = sec(t(14, 0, 0))
            XCTAssertEqual(
                LullWatchCard.clockCountUpStyle(for: LullActivityPresentation(babyId: "b", style: .compact, state: putDownOverdue, now: now, calendar: cal)),
                .compactMinutesOnly, tag
            )

            // UNCHANGED: LUL-138 past-must-wake ("6:00 late") and countdowns keep .digital (m:ss)
            var mustWake = base(.napMustWake)
            mustWake.openEventId = "s1"; mustWake.startedAt = sec(t(12, 30, 0))
            mustWake.targetKind = LullActivityTargetKind.wakeNow.rawValue
            mustWake.targetTimeAt = sec(t(14, 41, 11))
            let pLate = LullActivityPresentation(babyId: "b", style: .compact, state: mustWake, now: now, calendar: cal)
            XCTAssertEqual(pLate.clockSuffix, "late", tag)
            XCTAssertEqual(LullWatchCard.clockCountUpStyle(for: pLate), .digital, "\(tag) LUL-138 late stays digital m:ss")

            var wakeSoon = base(.napWakeSoon)
            wakeSoon.startedAt = sec(t(13, 0, 0))
            wakeSoon.windowStartAt = sec(t(14, 30, 0)); wakeSoon.windowEndAt = sec(t(15, 0, 0))
            wakeSoon.targetKind = LullActivityTargetKind.wakeIn.rawValue; wakeSoon.targetTimeAt = sec(t(15, 0, 0))
            XCTAssertEqual(
                LullWatchCard.clockCountUpStyle(for: LullActivityPresentation(babyId: "b", style: .compact, state: wakeSoon, now: now, calendar: cal)),
                .digital, "\(tag) wakeSoon countdown stays digital m:ss"
            )

            var putDownSoon = base(.putDownSoon)
            putDownSoon.windowStartAt = sec(t(14, 30, 0)); putDownSoon.windowEndAt = sec(t(15, 10, 0))
            putDownSoon.targetKind = LullActivityTargetKind.idealDown.rawValue; putDownSoon.targetTimeAt = sec(t(15, 10, 0))
            XCTAssertEqual(
                LullWatchCard.clockCountUpStyle(for: LullActivityPresentation(babyId: "b", style: .compact, state: putDownSoon, now: now, calendar: cal)),
                .digital, "\(tag) putDownSoon countdown stays digital m:ss"
            )

            // Paused .compactMinutesOnly renders narrow minutes-only width (never "47:11" or "1 hr, 5 min")
            let timerFont = LullActivityFont.display(LullWatchCard.timerSize, LullWatchCard.timerWeight, relativeTo: .title2)
            for sampleSec in [30, 47 * 60 + 11, 3600 + 5 * 60 + 2] {
                let wCompact = measureWidth(LullActivityClockText(clock: .paused(seconds: sampleSec), countUpStyle: .compactMinutesOnly).font(timerFont))
                let wExpected = measureWidth(Text(Fmt.compactElapsedMinutes(TimeInterval(sampleSec))).monospacedDigit().font(timerFont))
                XCTAssertEqual(wCompact, wExpected, accuracy: 0.5, "\(tag) paused compact \(sampleSec)s matches Fmt.compactElapsedMinutes")
            }

            // Fit guard on 152 pt Smart Stack right column (~63 pt): "0m", "47m", and "1h 5m" all fit at >= 0.6x with zero truncation
            let rightCol152 = LullWatchCard.columnWidth(cardWidth: 152)
            for label in ["0m", "47m", "1h 5m"] {
                let fullW = measureWidth(Text(label).monospacedDigit().font(timerFont).fixedSize())
                XCTAssertLessThanOrEqual(fullW * 0.6, rightCol152,
                                         "\(tag) \"\(label)\" (\(fullW) pt) must fit 152 pt Smart Stack column (\(rightCol152) pt) at >= 0.6x without truncation")
            }
        }
    }
}
