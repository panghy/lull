import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-168: Apple Watch Smart Stack (`LullWatchCard`) past-must-wake `"late"` suffix.
/// - Same condition as LUL-138 (`LullActivityPresentation.clockSuffix`): `nil` before must-wake (and on-time countdowns),
///   `"late"` past must-wake (`+1 s`, `+6 min`, `+1 h 12 min`, daytime nap and morning wake).
/// - Keeps the exact existing 50/50 `HStack` column split so the left column (`"Wake now"`, `"Was due …"`, baby name)
///   is 100% identical to `BEFORE` across `[152, 170, 188]`.
/// - Always stacks `"late"` (`10.5 pt` Inter medium, `LullWatchCard.sublineFont`, unscaled, in `p.clockColor`) cleanly
///   under the live digital timer (`Fmt.digitalElapsedText(since:)` / `TimeDataSource<Range<Date>>.dateRange(startingAt:)`
///   with `.timeDuration`) right-aligned at every width (`152`, `170`, `188 pt`) and every duration (`+6 min`, `+1 h 12 min`).
/// - Keeps `.digital` live timer (`m:ss` under 1 h, `h:mm:ss` past 59:59) bounded inside the right half with zero pre-shrink,
///   zero ellipsis, and zero gutter bleed on live rollover (`+1 h 12 min`, `+2 h 00 min`).
/// - Lock Screen, Dynamic Island, and VoiceOver (`"Wake now, 6 minutes late, was due at 2:28 AM."`) stay untouched.
@MainActor final class Lul168SmartStackLateTimerTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul168SmartStackLateTimerTests.swift", with: "")

    private func source(_ relativePath: String) throws -> String {
        let path = Self.root + relativePath
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "source tree not available on this runner")
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    private func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    private func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }

    private func sleep(_ id: String, _ s: Date, _ e: Date? = nil) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s)
    }

    private func ev(_ type: String, _ at: Date, _ p: [String: JSONValue] = [:]) -> EventDTO {
        EventDTO(type: type, start: at, end: at, payload: p, updatedAt: at)
    }

    private func napRow(
        _ id: String = "n1",
        ideal: Date,
        must: Date?,
        should: Date? = nil,
        mustWake: Date? = nil,
        canWake: Date? = nil,
        kind: String = PlanKind.nap
    ) -> PlanRow {
        PlanRow(
            id: id,
            kind: kind,
            earliest: ideal.addingTimeInterval(-600),
            likely: ideal,
            latest: ideal.addingTimeInterval(900),
            gradient: Lull.Gradient(
                cueFrom: ideal.addingTimeInterval(-900),
                idealDown: ideal,
                mustDownBy: must,
                canWakeFrom: canWake,
                shouldWakeBy: should,
                mustWakeBy: mustWake
            )
        )
    }

    private func project(
        _ rows: [PlanRow],
        _ events: [EventDTO],
        at now: Date,
        isNight: Bool = false,
        nightStartedAt: Date? = nil
    ) -> State? {
        LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo",
            colorIndex: 2,
            babyCount: 1,
            dreamFeedOn: true,
            plan: PlanDTO(rows: rows, dayStart: t(7), createdAt: t(7)),
            events: events,
            now: now,
            isNight: isNight,
            nightStartedAt: nightStartedAt,
            calendar: cal
        ))
    }

    private func mustWakeState(mustWake: Date, sleepStart: Date, isNight: Bool = false) -> State {
        var s = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .napMustWake)
        s.openEventId = "s1"
        s.planRowId = isNight ? "bed" : "nap-1"
        s.isNight = isNight ? true : nil
        s.startedAt = sec(sleepStart)
        s.targetKind = LullActivityTargetKind.wakeNow.rawValue
        s.targetTimeAt = sec(mustWake)
        return s
    }

    private func measureWidth(_ view: some View) -> CGFloat {
        UIHostingController(rootView: AnyView(view))
            .sizeThatFits(in: CGSize(width: 2000, height: 200))
            .width
    }

    private func renderInWindow(_ view: some View, width: CGFloat, scale: CGFloat = 2) async throws -> UIImage {
        let window = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
                .map { UIWindow(windowScene: $0) }
        )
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

    private func rgbaPixels(_ image: UIImage) throws -> (width: Int, height: Int, data: [UInt8]) {
        let cg = try XCTUnwrap(image.cgImage)
        let w = cg.width
        let h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &data,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, data)
    }

    private func brightPixels(_ image: UIImage, fromX: CGFloat, toX: CGFloat) throws -> Int {
        let (w, h, data) = try rgbaPixels(image)
        let xStart = max(0, min(w, Int(floor(fromX * image.scale))))
        let xEnd = max(xStart, min(w, Int(ceil(toX * image.scale))))
        var n = 0
        for y in 0..<h {
            for x in xStart..<xEnd {
                let i = (y * w + x) * 4
                if max(data[i], data[i + 1], data[i + 2]) > 140 { n += 1 }
            }
        }
        return n
    }

    /// Separate horizontal text-line bands (heights in points, top to bottom) inside `[fromX, toX]`.
    /// Stacked timer-over-"late" renders 2 bands (`bands[0]` = timer digits, `bands[1]` = `"late"`).
    private func verticalInkBands(_ image: UIImage, fromX: CGFloat, toX: CGFloat) throws -> [CGFloat] {
        let (w, h, data) = try rgbaPixels(image)
        let xStart = max(0, min(w, Int(floor(fromX * image.scale))))
        let xEnd = max(xStart, min(w, Int(ceil(toX * image.scale))))
        var rowHasInk = [Bool](repeating: false, count: h)
        for y in 0..<h {
            for x in xStart..<xEnd {
                let i = (y * w + x) * 4
                if max(data[i], data[i + 1], data[i + 2]) > 140 {
                    rowHasInk[y] = true
                    break
                }
            }
        }
        let maxMergeGapPx = max(1, Int(round(image.scale))) // merge <= 1 pt internal anti-aliasing gaps
        var ranges: [(start: Int, end: Int)] = []
        var y = 0
        while y < h {
            guard rowHasInk[y] else { y += 1; continue }
            let start = y
            var end = y
            var gap = 0
            y += 1
            while y < h {
                if rowHasInk[y] {
                    end = y
                    gap = 0
                } else {
                    gap += 1
                    if gap > maxMergeGapPx { break }
                }
                y += 1
            }
            ranges.append((start, end))
        }
        return ranges.map { CGFloat($0.end - $0.start + 1) / image.scale }
    }

    // MARK: 1. Suffix condition (before must-wake / on-time vs +1 s, +6 min, +1 h 12 min) & wiring

    func testSmartStackLateSuffixConditionAndWiring() throws {
        let sleepStart = t(9, 20)
        let shouldWake = t(10, 36)
        let mustWake = t(10, 56)
        let row = napRow(ideal: t(9, 15), must: t(9, 30), should: shouldWake, mustWake: mustWake, canWake: t(10, 15))
        let nap = sleep("s1", sleepStart)

        // Before must-wake: plain nap, wake soon, time to wake (-11 min and -1 s), and on-time (0 s remaining countdown) -> nil
        let calmState = try XCTUnwrap(project([row], [nap], at: t(9, 25)))
        let calm = LullActivityPresentation(babyId: "b", style: .compact, state: calmState, now: t(9, 25), calendar: cal)
        XCTAssertNil(calm.clockSuffix, "plain nap has no late suffix")

        let soonState = try XCTUnwrap(project([row], [nap], at: t(10, 10)))
        let soon = LullActivityPresentation(babyId: "b", style: .compact, state: soonState, now: t(10, 10), calendar: cal)
        XCTAssertNil(soon.clockSuffix, "wake soon has no late suffix")

        let shouldState = try XCTUnwrap(project([row], [nap], at: t(10, 45)))
        let should = LullActivityPresentation(babyId: "b", style: .compact, state: shouldState, now: t(10, 45), calendar: cal)
        XCTAssertNil(should.clockSuffix, "time to wake (-11 min) has no late suffix")

        let oneSecBeforeState = try XCTUnwrap(project([row], [nap], at: mustWake.addingTimeInterval(-1)))
        let oneSecBefore = LullActivityPresentation(babyId: "b", style: .compact, state: oneSecBeforeState, now: mustWake.addingTimeInterval(-1), calendar: cal)
        XCTAssertEqual(oneSecBeforeState.phaseKind, .napShouldWake)
        XCTAssertNil(oneSecBefore.clockSuffix, "-1 s before must-wake has no late suffix")

        // On-time (0 s remaining on a countdown to must-wake before transitioning past must-wake) -> nil
        let onTimeCountdown = LullActivityPresentation(babyId: "b", style: .compact, state: shouldState, now: mustWake, calendar: cal)
        XCTAssertEqual(onTimeCountdown.clock, .countDown(to: mustWake))
        XCTAssertNil(onTimeCountdown.clockSuffix, "0 s on-time countdown has no late suffix")

        // Snoozed past must-wake -> countdown, no late suffix
        let snooze = ev(EventKind.decision, t(10, 57), ["choice": "ten_more", "sleepId": "s1"])
        let snoozedState = try XCTUnwrap(project([row], [nap, snooze], at: t(11, 2)))
        let snoozed = LullActivityPresentation(babyId: "b", style: .compact, state: snoozedState, now: t(11, 2), calendar: cal)
        XCTAssertNil(snoozed.clockSuffix, "snoozed past must-wake has no late suffix")

        // Non-must-wake overdue prompts stay free of "late" suffix
        var putDownOverdue = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .putDownOverdue)
        putDownOverdue.targetKind = LullActivityTargetKind.napOverdue.rawValue
        putDownOverdue.targetTimeAt = sec(t(10, 50))
        XCTAssertNil(LullActivityPresentation(babyId: "b", style: .compact, state: putDownOverdue, now: t(11, 2), calendar: cal).clockSuffix)

        var feedOverdue = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .feedOverdue)
        feedOverdue.targetKind = LullActivityTargetKind.feedNow.rawValue
        feedOverdue.targetTimeAt = sec(t(10, 50))
        XCTAssertNil(LullActivityPresentation(babyId: "b", style: .compact, state: feedOverdue, now: t(11, 2), calendar: cal).clockSuffix)

        // Defensive: napMustWake without targetTimeAt -> nil
        var missingTarget = State(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .napMustWake)
        missingTarget.startedAt = sec(sleepStart)
        missingTarget.targetKind = LullActivityTargetKind.wakeNow.rawValue
        XCTAssertNil(LullActivityPresentation(babyId: "b", style: .compact, state: missingTarget, now: t(11, 2), calendar: cal).clockSuffix)

        // Past must-wake: +1 s, +6 min, +1 h 12 min -> "late" and .digital
        for (label, offset) in [("+1 s", 1.0), ("+6 min", 6 * 60 + 4.0), ("+1 h 12 min", 72 * 60 + 4.0)] {
            let now = mustWake.addingTimeInterval(offset)
            let state = try XCTUnwrap(project([row], [nap], at: now), label)
            XCTAssertEqual(state.phaseKind, .napMustWake, label)

            let compact = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: now, calendar: cal)
            XCTAssertEqual(compact.phaseLabel, "Wake now", label)
            XCTAssertEqual(compact.tint, .overdue, label)
            XCTAssertEqual(compact.clockColor, LullPalette.overdue, label)
            XCTAssertEqual(compact.clock, .countUp(from: mustWake), label)
            XCTAssertEqual(compact.clockSuffix, "late", "\(label): Smart Stack past must-wake has 'late' suffix")
            XCTAssertEqual(LullWatchCard.clockCountUpStyle(for: compact), .digital, "\(label): keeps .digital live timer")

            // Lock Screen and Dynamic Island presentation fields remain untouched
            let full = LullActivityPresentation(babyId: "b", style: .full, state: state, now: now, calendar: cal)
            XCTAssertEqual(full.clock, .countUp(from: mustWake), label)
            XCTAssertEqual(full.clockSuffix, "late", label)
            XCTAssertEqual(full.islandTimer, .countUp(from: mustWake), label)
            XCTAssertEqual(full.targetLabel, "Was due 10:56 AM", label)
            XCTAssertEqual(full.islandTargetLabel, "Was due 10:56 AM", label)
            XCTAssertEqual(compact.targetLabel, "Was due 10:56a", label)
        }

        // Morning wake past must-wake (+1 s and +1 h 12 min) -> "late" and .digital
        let nightStart = t(19, 5, day: 11)
        let morningMust = t(7, 0, day: 12)
        let bed = napRow(
            "bed",
            ideal: t(19, 0, day: 11),
            must: t(19, 15, day: 11),
            should: t(6, 30, day: 12),
            mustWake: morningMust,
            canWake: t(6, 0, day: 12),
            kind: PlanKind.bedtime
        )
        let night = sleep("n1", nightStart)
        for offset in [1.0, 72 * 60 + 4.0] {
            let now = morningMust.addingTimeInterval(offset)
            let state = try XCTUnwrap(project([bed], [night], at: now, isNight: true, nightStartedAt: nightStart))
            let compact = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: now, calendar: cal)
            XCTAssertEqual(compact.clock, .countUp(from: morningMust))
            XCTAssertEqual(compact.clockSuffix, "late")
            XCTAssertEqual(LullWatchCard.clockCountUpStyle(for: compact), .digital)
        }

        // Source wiring guards:
        // - Fmt provides live .timeDuration digital elapsed text via TimeDataSource<Range<Date>>.dateRange(startingAt:).
        // - LullWatchCard keeps the exact 50/50 HStack (NO LullWatchSplitRow) and always stacks "late" cleanly under
        //   Fmt.digitalElapsedText(since: from) in VStack(alignment: .trailing, spacing: 1) at unscaled 10.5 pt sublineFont.
        // - Lock Screen and Dynamic Island stay completely untouched.
        let fmt = try source("LullLiveActivityShared/Fmt.swift")
        XCTAssertTrue(
            fmt.contains("digitalElapsedStyle") && fmt.contains(".timeDuration"),
            "LUL-168: Fmt must expose live .timeDuration digital elapsed format style"
        )
        XCTAssertTrue(
            fmt.contains("TimeDataSource<Range<Date>>.dateRange(startingAt: since), format: digitalElapsedStyle"),
            "LUL-168: Fmt.digitalElapsedText(since:) must use TimeDataSource<Range<Date>>.dateRange(startingAt:)"
        )

        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let watchCard = try section(views, from: "struct LullWatchCard: View {", to: "/// A Watch label")
        XCTAssertTrue(
            watchCard.contains("Self.clockSuffix(for: p)"),
            "LUL-168: LullWatchCard must read the late suffix via Self.clockSuffix(for: p)"
        )
        XCTAssertTrue(
            watchCard.contains("Fmt.digitalElapsedText(since: from)"),
            "LUL-168: LullWatchCard must use live Fmt.digitalElapsedText(since:) so < 1 h never pre-shrinks"
        )
        XCTAssertTrue(
            watchCard.contains("VStack(alignment: .trailing, spacing: 1)"),
            "LUL-168: LullWatchCard must always stack 'late' cleanly under the timer, trailing-aligned"
        )
        XCTAssertFalse(
            watchCard.contains("LullWatchSplitRow"),
            "LUL-168: LullWatchCard must keep the exact 50/50 HStack split so left column matches BEFORE"
        )

        // Lock Screen and Dynamic Island wiring stay completely untouched
        let lockCard = try section(views, from: "struct LullLockScreenCard: View {", to: "/// LUL-70:")
        XCTAssertTrue(lockCard.contains("suffix: p.clockSuffix"))
        let islandTrailing = try section(views, from: "struct LullIslandCompactTrailing: View {", to: "/// Minimal:")
        XCTAssertTrue(islandTrailing.contains("LullIslandTimerText(timer: p.islandTimer, suffix: p.clockSuffix)"))
    }

    // MARK: 2. Stacked layout, digit height (>= 15.5 pt at +6 min), crisp 10.5 pt "late", and left-column parity across [152, 170, 188]

    func testSmartStackLateTimerStackedLayoutAndFitAcrossWidths() async throws {
        XCTAssertEqual(LullWatchCard.smartStackWidths, [152, 170, 188])
        XCTAssertEqual(LullWatchCard.timerSize, 26)
        XCTAssertEqual(LullWatchCard.timerWeight, .bold)
        XCTAssertEqual(LullWatchCard.sublineFontSize, 10.5)

        let timerFont = LullActivityFont.display(LullWatchCard.timerSize, LullWatchCard.timerWeight, relativeTo: .title2)
        let lateOnlyWidth = measureWidth(Text("late").font(LullWatchCard.sublineFont).lineLimit(1).fixedSize())
        let timer6mWidth = measureWidth(Text("6:04").monospacedDigit().font(timerFont).lineLimit(1).fixedSize())
        let timer59mWidth = measureWidth(Text("59:59").monospacedDigit().font(timerFont).lineLimit(1).fixedSize())
        let wakeOneLineFullW = measureWidth(Text("Wake now").font(LullWatchCard.phaseFont).lineLimit(1).fixedSize())
        let wakeOneLine90W = measureWidth(Text("Wake now").font(LullActivityFont.ui(13 * 0.9, .semibold)).lineLimit(1).fixedSize())

        for width in LullWatchCard.smartStackWidths {
            let colW = LullWatchCard.columnWidth(cardWidth: width)
            XCTAssertLessThanOrEqual(lateOnlyWidth, colW, "\(Int(width)) pt: 'late' fits right column at 100%")
            XCTAssertLessThanOrEqual(timer6mWidth, colW, "\(Int(width)) pt: 6:04 (\(timer6mWidth) pt) fits right column (\(colW) pt) at 100%")
            XCTAssertLessThanOrEqual(timer59mWidth * 0.85, colW, "\(Int(width)) pt: 59:59 (\(timer59mWidth) pt) fits right column (\(colW) pt) at >= 85%")
            if width >= 170 {
                XCTAssertLessThanOrEqual(wakeOneLineFullW, colW, "\(Int(width)) pt: 'Wake now' fits left column at 100% 13 pt")
            } else {
                XCTAssertLessThanOrEqual(wakeOneLine90W, colW, "152 pt: 'Wake now' stays 1 line at >= 90% in 50/50 left column")
            }
        }

        // Render the ACTUAL LullWatchCard across all 6 cells: [152, 170, 188] x (+6 min, +1 h 12 min)
        let now = Date()
        let state6m = mustWakeState(
            mustWake: now.addingTimeInterval(-(6 * 60 + 4)),
            sleepStart: now.addingTimeInterval(-(96 * 60 + 4))
        )
        let state1h12 = mustWakeState(
            mustWake: now.addingTimeInterval(-(72 * 60 + 4)),
            sleepStart: now.addingTimeInterval(-(162 * 60 + 4))
        )
        let p6m = LullActivityPresentation(babyId: "b", style: .compact, state: state6m, now: now, calendar: cal)
        let p1h12 = LullActivityPresentation(babyId: "b", style: .compact, state: state1h12, now: now, calendar: cal)
        XCTAssertEqual(p6m.clockSuffix, "late")
        XCTAssertEqual(p1h12.clockSuffix, "late")

        var timerBandHeights: [String: CGFloat] = [:]
        for (tag, p) in [("6m", p6m), ("1h12m", p1h12)] {
            for width in LullWatchCard.smartStackWidths {
                let colW = LullWatchCard.columnWidth(cardWidth: width)
                let leftStart = LullWatchCard.padding
                let leftEnd = LullWatchCard.padding + colW
                let gutterStart = leftEnd + 1
                let gutterEnd = leftEnd + LullWatchCard.columnSpacing - 1
                let rightStart = leftEnd + LullWatchCard.columnSpacing
                let rightEnd = width - LullWatchCard.padding

                let image = try await renderInWindow(
                    LullWatchCard(p: p).frame(width: width).background(Color.black),
                    width: width
                )
                XCTAssertEqual(image.size.width, width, accuracy: 0.5, "\(tag) \(Int(width)) pt width")
                XCTAssertGreaterThan(image.size.height, 0, "\(tag) \(Int(width)) pt height > 0")
                XCTAssertLessThan(
                    image.size.height,
                    85,
                    "\(tag) \(Int(width)) pt keeps 'Wake now' on 1 line (< 85 pt height, got \(image.size.height))"
                )

                let leftInk = try brightPixels(image, fromX: leftStart, toX: leftEnd)
                let gutterInk = try brightPixels(image, fromX: gutterStart, toX: gutterEnd)
                let rightInk = try brightPixels(image, fromX: rightStart, toX: rightEnd)
                XCTAssertGreaterThan(leftInk, 0, "\(tag) \(Int(width)) pt left context visible")
                XCTAssertEqual(gutterInk, 0, "\(tag) \(Int(width)) pt zero bleed across 6 pt gutter (\(gutterInk) pixels)")
                XCTAssertGreaterThan(rightInk, 400, "\(tag) \(Int(width)) pt right late timer visible (\(rightInk))")

                let bands = try verticalInkBands(image, fromX: rightStart, toX: rightEnd)
                XCTAssertGreaterThanOrEqual(
                    bands.count,
                    2,
                    "\(tag) \(Int(width)) pt must always render 2 stacked right-column bands (timer over 'late'), got \(bands)"
                )
                // Guard before indexing bands[1] so Commit 1 RED fails cleanly without crashing
                guard bands.count >= 2 else { continue }

                timerBandHeights["\(tag)-\(Int(width))"] = bands[0]
                if tag == "6m" {
                    XCTAssertGreaterThanOrEqual(
                        bands[0],
                        15.5,
                        "6m \(Int(width)) pt timer digits must render at >= 85% of 26 pt Fraunces (>= 15.5 pt ink height, got \(bands[0]) pt)"
                    )
                }
                XCTAssertGreaterThanOrEqual(
                    bands[1],
                    6.0,
                    "\(tag) \(Int(width)) pt 'late' suffix must render at crisp unscaled 10.5 pt (>= 6.0 pt ink height, got \(bands[1]) pt)"
                )
            }
        }

        for width in [152, 170, 188] {
            if let h6m = timerBandHeights["6m-\(width)"], let h1h12 = timerBandHeights["1h12m-\(width)"] {
                XCTAssertGreaterThanOrEqual(
                    h6m + 0.5,
                    h1h12,
                    "\(width) pt: +6 min timer digits (\(h6m) pt) must be >= +1 h 12 min timer digits (\(h1h12) pt)"
                )
            }
        }
    }

    // MARK: 3. Rollover zero-gutter-bleed guard (+1 h 12 min and +2 h 00 min)

    func testSmartStackLateTimerRolloverNeverBleedsIntoLeftColumn() async throws {
        let now = Date()
        for (label, elapsed) in [("rollover-1h12m", 72 * 60 + 4.0), ("rollover-2h00m", 2 * 3600.0)] {
            let mustWake = now.addingTimeInterval(-elapsed)
            let state = mustWakeState(mustWake: mustWake, sleepStart: mustWake.addingTimeInterval(-90 * 60))
            let p = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: now, calendar: cal)

            for width in LullWatchCard.smartStackWidths {
                let colW = LullWatchCard.columnWidth(cardWidth: width)
                let leftStart = LullWatchCard.padding
                let leftEnd = LullWatchCard.padding + colW
                let gutterStart = leftEnd + 1
                let gutterEnd = leftEnd + LullWatchCard.columnSpacing - 1
                let rightStart = leftEnd + LullWatchCard.columnSpacing
                let rightEnd = width - LullWatchCard.padding

                let image = try await renderInWindow(
                    LullWatchCard(p: p).frame(width: width).background(Color.black),
                    width: width
                )
                XCTAssertLessThan(image.size.height, 85, "\(label) \(Int(width)) pt height stays compact")

                let leftInk = try brightPixels(image, fromX: leftStart, toX: leftEnd)
                let gutterInk = try brightPixels(image, fromX: gutterStart, toX: gutterEnd)
                let rightInk = try brightPixels(image, fromX: rightStart, toX: rightEnd)
                XCTAssertGreaterThan(leftInk, 0, "\(label) \(Int(width)) pt left context visible")
                XCTAssertGreaterThan(rightInk, 300, "\(label) \(Int(width)) pt rolled-over live timer visible")
                XCTAssertEqual(
                    gutterInk,
                    0,
                    "\(label) \(Int(width)) pt: rolled-over live timer MUST NOT bleed across 6 pt gutter (\(gutterInk) pixels)"
                )

                let bands = try verticalInkBands(image, fromX: rightStart, toX: rightEnd)
                XCTAssertGreaterThanOrEqual(bands.count, 2, "\(label) \(Int(width)) pt keeps 2 stacked bands (timer + late): \(bands)")
                if bands.count >= 2 {
                    XCTAssertGreaterThanOrEqual(bands[1], 6.0, "\(label) \(Int(width)) pt 'late' stays crisp 10.5 pt")
                }
            }
        }
    }

    // MARK: 4. VoiceOver unchanged ("Wake now, 6 minutes late, was due at 2:28 AM.")

    func testSmartStackVoiceOverLabelUnchanged() throws {
        let mustWake = t(2, 28)
        let sleepStart = t(1, 0)
        let state = mustWakeState(mustWake: mustWake, sleepStart: sleepStart)

        let now6m = t(2, 34, 4)
        let compact6m = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: now6m, calendar: cal)
        let full6m = LullActivityPresentation(babyId: "b", style: .full, state: state, now: now6m, calendar: cal)
        XCTAssertEqual(compact6m.targetLabel, "Was due 2:28a")
        XCTAssertEqual(compact6m.accessibilityLabel, "Theo, Wake now, 6 minutes late, was due at 2:28 AM.")
        XCTAssertEqual(compact6m.accessibilityLabel, full6m.accessibilityLabel)

        let nameless6m = LullActivityPresentation.spoken(
            name: nil,
            phaseLabel: compact6m.phaseLabel,
            clock: compact6m.clock,
            target: full6m.targetLabel,
            undo: nil,
            phase: .napMustWake,
            state: state,
            now: now6m,
            calendar: cal
        )
        XCTAssertEqual(nameless6m, "Wake now, 6 minutes late, was due at 2:28 AM.")

        // +1 s (< 60 s speaks "due now") and +1 h 12 min
        let compact1s = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: mustWake.addingTimeInterval(1), calendar: cal)
        XCTAssertEqual(compact1s.accessibilityLabel, "Theo, Wake now, due now, was due at 2:28 AM.")

        let compact1h12 = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: mustWake.addingTimeInterval(72 * 60 + 4), calendar: cal)
        XCTAssertEqual(compact1h12.accessibilityLabel, "Theo, Wake now, 1 hour 12 minutes late, was due at 2:28 AM.")

        // 24-hour clock format
        Fmt.use24hOverride = true
        let compact24h = LullActivityPresentation(babyId: "b", style: .compact, state: state, now: now6m, calendar: cal)
        XCTAssertEqual(compact24h.accessibilityLabel, "Theo, Wake now, 6 minutes late, was due at 02:28.")

        // LullWatchCard ignores visual children for VoiceOver so visual "late" never duplicates the spoken label
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let watchCard = try section(views, from: "struct LullWatchCard: View {", to: "private var running: some View")
        XCTAssertTrue(watchCard.contains(".accessibilityElement(children: .ignore)"))
        XCTAssertTrue(watchCard.contains(".accessibilityLabel(p.accessibilityLabel)"))
    }

    // MARK: 5. Env-gated snapshot fixtures for Mac Studio verifier (LULL_LUL168_SHOT_DIR)

    /// Renders Smart Stack cards at [152, 170, 188] pt x (+6 min, +1 h 12 min) into `LULL_LUL168_SHOT_DIR`
    /// (optional `LULL_LUL168_SHOT_TAG`, e.g. `"before"` or `"after"`). Skipped in normal test runs.
    func testRenderLul168SmartStackSnapshots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_LUL168_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("LULL_LUL168_SHOT_DIR is not set")
        }
        let tag = (env["LULL_LUL168_SHOT_TAG"]?.isEmpty == false) ? env["LULL_LUL168_SHOT_TAG"]! : "shot"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        struct ShotRow: Identifiable {
            let id: String
            let title: String
            let presentation: LullActivityPresentation
        }

        let now = Date()
        let rows: [ShotRow] = [
            ShotRow(id: "6m", title: "+6 min (m:ss)", presentation: {
                let mustWake = now.addingTimeInterval(-(6 * 60 + 4))
                let s = mustWakeState(mustWake: mustWake, sleepStart: mustWake.addingTimeInterval(-90 * 60))
                return LullActivityPresentation(babyId: "b", style: .compact, state: s, now: now, calendar: .current)
            }()),
            ShotRow(id: "1h12m", title: "+1 h 12 min (h:mm:ss)", presentation: {
                let mustWake = now.addingTimeInterval(-(72 * 60 + 4))
                let s = mustWakeState(mustWake: mustWake, sleepStart: mustWake.addingTimeInterval(-90 * 60))
                return LullActivityPresentation(babyId: "b", style: .compact, state: s, now: now, calendar: .current)
            }()),
        ]

        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        for row in rows {
            for width in LullWatchCard.smartStackWidths {
                let card = LullWatchCard(p: row.presentation)
                    .frame(width: width)
                    .background(Color(white: 0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(6)
                    .background(Color.black)
                let image = try await renderInWindow(card, width: width + 12, scale: 2)
                let data = try XCTUnwrap(image.pngData())
                try data.write(to: outDir.appendingPathComponent("\(tag)-\(Int(width))-\(row.id).png"))
            }
        }

        let sheet = VStack(alignment: .leading, spacing: 10) {
            Text("\(tag.uppercased()) — Watch Smart Stack Wake Now (LUL-168)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
            HStack(alignment: .top, spacing: 12) {
                ForEach(LullWatchCard.smartStackWidths, id: \.self) { width in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(Int(width)) pt")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                        ForEach(rows, id: \.id) { row in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.5))
                                LullWatchCard(p: row.presentation)
                                    .frame(width: width)
                                    .background(Color(white: 0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color.black)

        let sheetWidth: CGFloat = 152 + 170 + 188 + 2 * 12 + 28
        let sheetImage = try await renderInWindow(sheet, width: sheetWidth, scale: 2)
        let sheetData = try XCTUnwrap(sheetImage.pngData())
        try sheetData.write(to: outDir.appendingPathComponent("\(tag)-sheet.png"))
    }
}
