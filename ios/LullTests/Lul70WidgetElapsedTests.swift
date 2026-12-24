import XCTest
import SwiftUI
@testable import Lull

/// LUL-70 (PR-b): the widgets' elapsed line ("Awake 2 hr, 5 min", "Asleep 42 min"), from the snapshot's `startedAt` alone: no new key, no
/// new timeline entry (the system's own relative text ticks).
@MainActor final class Lul70WidgetElapsedTests: XCTestCase {
    let w = WidgetSnapshotTests()
    var cal: Calendar { w.cal }
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    let theo = "9b1d2c3e-0000-4000-8000-0000000000b1"

    /// Awake since 13:25, a nap ideal at 15:35.
    func awake(started: Date? = nil, bedtime: Bool = false) -> WidgetBabySnapshot {
        var b = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "awake", isNight: false, startedAt: sec(started ?? t(13, 25)),
                                   cueFromAt: sec(t(15, 20)), idealAt: sec(t(15, 35)), downByAt: sec(t(16)))
        b.isBedtime = bedtime
        return b
    }
    func asleep() -> WidgetBabySnapshot {
        WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "asleep", isNight: false, startedAt: sec(t(14, 48)), idealAt: sec(t(16)))
    }
    func disp(_ b: WidgetBabySnapshot, _ now: Date, updated: Date? = nil) -> WidgetDisplay {
        WidgetDisplay(baby: b, updatedAt: updated ?? t(14), now: now, calendar: cal)
    }

    func testTheElapsedTimeStartsAtStartedAtAwakeAndAsleep() {
        let soon = disp(awake(), t(15, 30))
        XCTAssertEqual(soon.kind, .putDown)
        XCTAssertEqual(soon.elapsed, LullActivityPresentation.Elapsed(word: "Awake", since: t(13, 25)))
        XCTAssertEqual(disp(awake(), t(14, 10)).elapsed?.since, t(13, 25), "beyond the hour too")
        XCTAssertEqual(disp(awake(), t(16, 30)).elapsed?.word, "Awake", "overdue too")
        let nap = disp(asleep(), t(15, 30))
        XCTAssertEqual(nap.kind, .asleep)
        XCTAssertEqual(nap.elapsed, LullActivityPresentation.Elapsed(word: "Asleep", since: t(14, 48)))
    }

    func testNoElapsedTimeWhenEmptyStaleNursingOrUnknown() {
        XCTAssertNil(WidgetDisplay.openLull.elapsed)
        let stale = disp(awake(), t(21), updated: t(14))
        XCTAssertEqual(stale.kind, .stale)
        XCTAssertNil(stale.elapsed)
        let nursing = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "feeding", isNight: false, startedAt: sec(t(15)))
        XCTAssertNil(disp(nursing, t(15, 10)).elapsed, "nursing: LUL-53's")
        var noWake = awake(); noWake.startedAt = nil
        XCTAssertNil(disp(noWake, t(15, 30)).elapsed, "no wake logged today")
        XCTAssertNil(disp(awake(started: t(21, 29, day: 10)), t(15, 30), updated: t(15)).elapsed, "a wake over 18 hours ago, as the server")
        XCTAssertNotNil(disp(awake(started: t(21, 30, day: 10)), t(15, 30), updated: t(15)).elapsed, "18 hours exactly is kept")
        // asleep: 24 hours (E&R review, with PR-a's HomeModel.asleepSinceMax); the wake within the hour gives a countdown, so the line shows
        let long = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "asleep", isNight: true, startedAt: sec(t(15, 30, day: 10)), idealAt: sec(t(16)))
        XCTAssertEqual(disp(long, t(15, 30), updated: t(15)).elapsed?.word, "Asleep", "a sleep of 24:00 is kept")
        var longer = long; longer.startedAt = sec(t(15, 29, day: 10))
        XCTAssertNil(disp(longer, t(15, 30), updated: t(15)).elapsed, "24:01: none")
    }

    /// P&D: abbreviated units ("2 hr, 5 min", "42 min, 13 sec"), never "2 hours, 5 minutes" and never a sign: the system's relative date
    /// style, not `.offset` (spelled-out units, and a "+" or "−" for a past start). Digital ("2:05:13") where a line is too narrow.
    func testTheElapsedTextIsAbbreviatedAndUnsignedAndDigitalOnTheNarrowSurfaces() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul70WidgetElapsedTests.swift", with: "")
        func src(_ f: String) throws -> String { try String(contentsOfFile: root + f, encoding: .utf8) }
        let fmt = try src("LullLiveActivityShared/Fmt.swift")
        XCTAssertTrue(fmt.contains("Text(since, style: .relative)"))
        XCTAssertTrue(fmt.contains("Text(timerInterval: since...since.addingTimeInterval(elapsedMax), countsDown: false)"))
        XCTAssertFalse(fmt.contains(".offset("))
        let views = try src("LullLiveActivityShared/LullActivityViews.swift")
        let card = try XCTUnwrap(views.range(of: "struct LullWatchCard: View {"))
        XCTAssertTrue(views[card.upperBound...].prefix(6000).contains("LullElapsedText.digital("), "the Smart Stack's half-width line")
        XCTAssertTrue(views.contains("LullElapsedText.text(e) + Text(p.targetLabel"), "the Lock Screen line: abbreviated")
        let watchNow = try src("LullWatch/Views/NowView.swift")
        XCTAssertTrue(watchNow.contains("WatchNowCalmStack.from("), "Watch Now uses the minutes-only calm stack (LUL-134)")
        XCTAssertFalse(watchNow.contains("LullElapsedText.digital("), "Watch Now calm stack has no live-seconds elapsed subline")
        XCTAssertFalse(try src("LullWidgetShared/LullWidgetViews.swift").contains("LullElapsedText.digital("), "widgets: abbreviated")
    }

    /// P&D option A: hidden where the timer already counts up from the same start (a plain nap, the plain awake face); shown on awake
    /// prompts and countdowns.
    func testTheLineIsHiddenWhereTheTimerAlreadyCountsUpFromTheSameStart() {
        let plainNap = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "asleep", isNight: false, startedAt: sec(t(14, 48)), idealAt: sec(t(17)))
        let nap = disp(plainNap, t(15, 30))
        XCTAssertEqual(nap.clock, .countUp(from: t(14, 48)))
        XCTAssertNil(nap.elapsed)
        let wakeIn = disp(asleep(), t(15, 30))
        XCTAssertEqual(wakeIn.clock, .countDown(to: t(16)))
        XCTAssertEqual(wakeIn.elapsed?.word, "Asleep", "a countdown: shown")
        let plainAwake = WidgetBabySnapshot(id: theo, name: "Theo", colorIndex: 2, phase: "awake", isNight: false, startedAt: sec(t(13, 25)))
        XCTAssertEqual(disp(plainAwake, t(15, 30)).clock, .countUp(from: t(13, 25)))
        XCTAssertNil(disp(plainAwake, t(15, 30)).elapsed)
        XCTAssertEqual(disp(awake(), t(15, 40)).phaseLabel, "Nap now")
        XCTAssertEqual(disp(awake(), t(15, 40)).elapsed?.word, "Awake", "an awake prompt: shown")
    }

    /// Inline: "Nap 3:35p · awake 2 hr, 5 min", and when that does not fit (or the phone is locked) just "Awake 2 hr, 5 min".
    func testTheInlineLineDropsTheNapTimeFirst() {
        let d = disp(awake(), t(15, 30))
        XCTAssertEqual(d.inlineLead, "Nap 3:35p")
        XCTAssertEqual(d.inlineElapsedPrefixes(redacted: false), ["Nap 3:35p · awake ", "Awake "], "longest first, for ViewThatFits")
        XCTAssertEqual(d.inlineElapsedPrefixes(redacted: true), ["Awake "], "no clock time on a locked phone")
        XCTAssertEqual(disp(awake(bedtime: true), t(15, 30)).inlineLead, "Bedtime 3:35p")
        let nap = disp(asleep(), t(15, 30))
        XCTAssertEqual(nap.inlineElapsedPrefixes(redacted: false).last, "Asleep ")
        XCTAssertEqual(WidgetDisplay.openLull.inlineElapsedPrefixes(redacted: false), [], "no elapsed time: the inline line as before")
    }

    /// The new line is in every Home and Lock Screen face but the circular one, which is unchanged; rectangular drops the zone bar for it.
    func testTheFacesDrawTheElapsedLineAndTheCircularIsUnchanged() throws {
        let path = #filePath.replacingOccurrences(of: "LullTests/Lul70WidgetElapsedTests.swift", with: "LullWidgetShared/LullWidgetViews.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        func body(_ name: String, until next: String) throws -> String {
            let a = try XCTUnwrap(src.range(of: "struct \(name): View {")), b = try XCTUnwrap(src.range(of: next, range: a.upperBound..<src.endIndex))
            return String(src[a.upperBound..<b.lowerBound])
        }
        XCTAssertTrue(try body("LullWidgetHero", until: "struct LullHomeSmallView").contains("LullElapsedText"))
        XCTAssertTrue(try body("LullLockRectangularView", until: "struct LullLockInlineView").contains("LullElapsedText"))
        XCTAssertTrue(try body("LullLockInlineView", until: "\n}\n").contains("ViewThatFits"))
        // the rectangular line is private like the Watch face's (E&R review)
        let rect = try body("LullLockRectangularView", until: "struct LullLockInlineView")
        let line = try XCTUnwrap(rect.range(of: "LullElapsedText.text(e)"))
        XCTAssertTrue(rect[line.upperBound...].prefix(200).contains(".privacySensitive()"))
        let circular = try body("LullLockCircularView", until: "struct LullLockRectangularView")
        XCTAssertFalse(circular.contains("elapsed"))
        XCTAssertFalse(circular.contains("LullElapsedText"))
    }
}
