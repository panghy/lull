import WidgetKit
import XCTest
@testable import Lull

/// LUL-100 r3: the shared presentation takes a time style, passed by every caller: `.full` ("3:00 PM") for the phone's Lock Screen, Live
/// Activity and Dynamic Island, `.compact` ("3:00p", the Watch's own style) for the Watch Smart Stack.
@MainActor final class Lul100R3Tests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    override func tearDown() { Fmt.use24hOverride = nil }

    func state(_ phase: LullActivityPhase, _ kind: LullActivityTargetKind?, at: Date? = nil) -> State {
        var s = State(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: phase)
        s.targetKind = kind?.rawValue; s.targetTimeAt = at.map(sec)
        return s
    }
    func label(_ s: State, _ style: LullActivityPresentation.TimeStyle) -> String? {
        LullActivityPresentation(babyId: "b", style: style, state: s, calendar: cal).targetLabel
    }
    /// One row per target kind: the label in each style, in 12-hour and 24-hour.
    func row(_ s: State, full12: String, full24: String, compact12: String, compact24: String, line: UInt = #line) {
        Fmt.use24hOverride = false
        XCTAssertEqual(label(s, .full), full12, "full, 12-hour", line: line)
        XCTAssertEqual(label(s, .compact), compact12, "compact, 12-hour", line: line)
        Fmt.use24hOverride = true
        XCTAssertEqual(label(s, .full), full24, "full, 24-hour", line: line)
        XCTAssertEqual(label(s, .compact), compact24, "compact, 24-hour", line: line)
    }

    func testEveryTargetKindInBothStyles() {
        let p = t(15), a = t(7, 25)
        row(state(.napShouldWake, .wakeBy, at: p), full12: "Wake by 3:00 PM", full24: "Wake by 15:00", compact12: "Wake by 3:00p", compact24: "Wake by 15:00")
        row(state(.napShouldWake, .wakeIn, at: p), full12: "Ideal wake 3:00 PM", full24: "Ideal wake 15:00", compact12: "Ideal wake 3:00p", compact24: "Ideal wake 15:00")
        row(state(.putDownIdeal, .idealDown, at: p), full12: "Ideal 3:00 PM", full24: "Ideal 15:00", compact12: "Ideal 3:00p", compact24: "Ideal 15:00")
        row(state(.putDownSoon, .downBy, at: p), full12: "Down by 3:00 PM", full24: "Down by 15:00", compact12: "Down by 3:00p", compact24: "Down by 15:00")
        row(state(.putDownOverdue, .napOverdue, at: p), full12: "Was due 3:00 PM", full24: "Was due 15:00", compact12: "Was due 3:00p", compact24: "Was due 15:00")
        row(state(.putDownSoon, .snoozed, at: p), full12: "Snoozed until 3:00 PM", full24: "Snoozed until 15:00", compact12: "Snoozed until 3:00p", compact24: "Snoozed until 15:00")
        row(state(.napShouldWake, .wakeBy, at: a), full12: "Wake by 7:25 AM", full24: "Wake by 07:25", compact12: "Wake by 7:25a", compact24: "Wake by 07:25")
        row(state(.napWakeOpen, .wakeOpen), full12: "Can wake anytime", full24: "Can wake anytime", compact12: "Can wake anytime", compact24: "Can wake anytime")
        row(state(.napShouldWake, .wakeNow), full12: "Wake now", full24: "Wake now", compact12: "Wake now", compact24: "Wake now")
        row(state(.napMustWake, .wakeNow, at: p), full12: "Was due 3:00 PM", full24: "Was due 15:00", compact12: "Was due 3:00p", compact24: "Was due 15:00")
    }

    func testTheFeedLinesInBothStyles() {
        var due = state(.feedDue, .feedAt, at: t(15)); due.feedMethod = "bottle"; due.feedAmountMl = 120
        row(due, full12: "Bottle ~3:00 PM · ~120 ml", full24: "Bottle ~15:00 · ~120 ml", compact12: "Bottle ~3:00p · ~120 ml", compact24: "Bottle ~15:00 · ~120 ml")
        var now = state(.feedDue, .feedNow, at: t(15)); now.feedMethod = "bottle"; now.feedAmountMl = 120
        row(now, full12: "Bottle · due 3:00 PM · ~120 ml", full24: "Bottle · due 15:00 · ~120 ml", compact12: "Bottle · due 3:00p · ~120 ml", compact24: "Bottle · due 15:00 · ~120 ml")
        var over = state(.feedOverdue, .feedNow, at: t(15)); over.feedMethod = "bottle"; over.feedAmountMl = 120
        row(over, full12: "Bottle · was due 3:00 PM · ~120 ml", full24: "Bottle · was due 15:00 · ~120 ml", compact12: "Bottle · was due 3:00p · ~120 ml", compact24: "Bottle · was due 15:00 · ~120 ml")
        var started = state(.feedBreast, nil); started.startedAt = sec(t(14))
        row(started, full12: "Started 2:00 PM", full24: "Started 14:00", compact12: "Started 2:00p", compact24: "Started 14:00")
    }

    /// VoiceOver never reads "3:00p": the spoken line is the full sentence whatever the style.
    func testTheSpokenLineStaysFullInTheCompactStyle() {
        Fmt.use24hOverride = false
        let s = state(.napShouldWake, .wakeBy, at: t(15))
        let full = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal)
        let compact = LullActivityPresentation(babyId: "b", style: .compact, state: s, calendar: cal)
        XCTAssertTrue(compact.accessibilityLabel.contains("wake by 3:00 PM"), compact.accessibilityLabel)
        XCTAssertEqual(compact.accessibilityLabel, full.accessibilityLabel)
    }

    /// wake_by speaks its own time; a feed in progress speaks "Started …" only through spokenTarget.
    func testTheSpokenStartedLineStaysFullInTheCompactStyle() {
        Fmt.use24hOverride = false
        var s = state(.feedBreast, nil); s.startedAt = sec(t(14))
        let full = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal)
        let compact = LullActivityPresentation(babyId: "b", style: .compact, state: s, calendar: cal)
        XCTAssertEqual(compact.targetLabel, "Started 2:00p")
        XCTAssertTrue(compact.accessibilityLabel.contains("Started 2:00 PM"), compact.accessibilityLabel)
        XCTAssertEqual(compact.accessibilityLabel, full.accessibilityLabel)
    }

    /// LUL-132: wake_now with a target time speaks "was due at 3:00 PM" in both styles (never compact "Was due 3:00p").
    func testTheSpokenWakeNowLineStaysFullInTheCompactStyle() {
        Fmt.use24hOverride = false
        let s = state(.napMustWake, .wakeNow, at: t(15))
        let full = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal)
        let compact = LullActivityPresentation(babyId: "b", style: .compact, state: s, calendar: cal)
        XCTAssertEqual(full.targetLabel, "Was due 3:00 PM")
        XCTAssertEqual(compact.targetLabel, "Was due 3:00p")
        XCTAssertTrue(compact.accessibilityLabel.contains("was due at 3:00 PM"), compact.accessibilityLabel)
        XCTAssertEqual(compact.accessibilityLabel, full.accessibilityLabel)
    }
}

/// LUL-100 r4: the Smart Stack (`.small`) draws the Watch's compact clock; the Lock Screen (`.medium`) the phone's full one. LullWidgets takes
/// the choice from `TimeStyle.forFamily`, so a flipped mapping fails here.
@MainActor final class Lul100R4FamilyTests: XCTestCase {
    func testTheSmartStackIsCompactAndTheLockScreenIsFull() {
        XCTAssertEqual(LullActivityPresentation.TimeStyle.forFamily(.small), .compact)
        XCTAssertEqual(LullActivityPresentation.TimeStyle.forFamily(.medium), .full)
    }

    func testTheWidgetUsesTheSharedChoice() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul100R3Tests.swift", with: "")
        let src = try String(contentsOfFile: root + "LullWidgets/LullWidgets.swift", encoding: .utf8)
        XCTAssertTrue(src.contains("style: .forFamily(family)"), "LullActivityContent must take its style from TimeStyle.forFamily")
    }
}
