import XCTest
@testable import Lull

/// LUL-78: the editor's times are one glass card, as the Log sheet's sleep: the start, a "Still asleep" / "Still feeding" switch, and
/// the end while the switch is off. A line under the card says how long ("Slept 1 h 27 min", "Asleep for 11 h 26 min", "Feeding 22 min").
/// The bottle's switch says "They didn't finish", as on the Log sheet.
@MainActor final class Lul78EndCardTests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul78EndCardTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }
    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }
    private var body: String {
        get throws { try section(try source("Lull/Log/EventForm.swift"), from: "var body: some View", to: "@ViewBuilder private var fields") }
    }

    let now = Date(timeIntervalSince1970: 1_796_000_000)
    private func m(_ minutes: Double) -> TimeInterval { minutes * 60 }

    private func draft(_ type: String, start: TimeInterval, end: TimeInterval?) -> EventDraft {
        var d = EventDraft(now: now)
        d.type = type; d.start = now.addingTimeInterval(start); d.end = end.map { now.addingTimeInterval($0) }
        return d
    }

    // MARK: Labels

    func testTheSwitchAndEndLabelsPerType() {
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.sleep), "Fell asleep")
        XCTAssertEqual(EventDraft.stillLabel(type: EventKind.sleep), "Still asleep")
        XCTAssertEqual(EventDraft.endLabel(type: EventKind.sleep), "Woke up")
        XCTAssertEqual(TimeSelector.startLabel(type: EventKind.breast), "Started")
        XCTAssertEqual(EventDraft.stillLabel(type: EventKind.breast), "Still feeding")
        XCTAssertEqual(EventDraft.endLabel(type: EventKind.breast), "Ended")
    }

    // MARK: The switch

    func testTheSwitchIsOnWhileThereIsNoEnd() {
        XCTAssertTrue(draft(EventKind.sleep, start: -m(60), end: nil).isStillGoing)
        XCTAssertFalse(draft(EventKind.sleep, start: -m(60), end: -m(5)).isStillGoing)
    }

    func testSwitchingOnClearsTheEnd() {
        var d = draft(EventKind.sleep, start: -m(90), end: -m(3))
        d.setStillGoing(true, now: now)
        XCTAssertNil(d.end)
        XCTAssertTrue(d.isStillGoing)
    }

    func testSwitchingOffEndsItNow() {
        var d = draft(EventKind.breast, start: -m(20), end: nil)
        d.setStillGoing(false, now: now)
        XCTAssertEqual(d.end, now)
        XCTAssertFalse(d.isStillGoing)
    }

    func testSwitchingOffNeverEndsItBeforeItsStart() {
        // a start a few minutes ahead (inside the slack): the end goes to the start, not before it
        var d = draft(EventKind.sleep, start: m(3), end: nil)
        d.setStillGoing(false, now: now)
        XCTAssertEqual(d.end, now.addingTimeInterval(m(3)))
    }

    // MARK: The line under the card

    func testASleepWithAnEndSaysHowLongTheySlept() {
        XCTAssertEqual(draft(EventKind.sleep, start: -m(120), end: -m(33)).timesSummary(now: now), "Slept 1 h 27 min")
        XCTAssertEqual(draft(EventKind.sleep, start: -m(60), end: -m(14)).timesSummary(now: now), "Slept 46 min")
    }

    func testASleepStillGoingCountsTheSleepSoFar() {
        XCTAssertEqual(draft(EventKind.sleep, start: -m(11 * 60 + 26), end: nil).timesSummary(now: now), "Asleep for 11 h 26 min")
    }

    /// LUL-79 (P&D): an ended feed says "Fed 22 min" (as "Slept 1 h 27 min"); one still going "Feeding for 20 min" (as "Asleep for …").
    func testABreastFeedKeepsItsFeedingLine() {
        var d = draft(EventKind.breast, start: -m(40), end: -m(18))
        d.side = "both"; d.sideMinutes = ["left": 12, "right": 10]
        XCTAssertEqual(d.timesSummary(now: now), "Fed 22 min")
        d.sideMinutes = ["left": 10, "right": 7]
        XCTAssertEqual(d.timesSummary(now: now), "Fed 17 min · paused 5 min", "the pauses, as before")
        d.end = nil
        d.sideMinutes = ["left": 22, "right": 15]
        XCTAssertEqual(d.timesSummary(now: now), "Feeding for 37 min · paused 3 min", "\"Still feeding\" on: still going, its pauses so far (P&D L3)")
        d.sideMinutes = ["left": 25, "right": 15]
        XCTAssertEqual(d.timesSummary(now: now), "Feeding for 40 min", "no pause: no pause part")
        d.sideMinutes = ["left": 22]
        XCTAssertEqual(d.timesSummary(now: now), "Feeding for 22 min", "a used side untimed: the pauses are not known")
        d.sideMinutes = [:]
        XCTAssertNil(d.timesSummary(now: now), "no minutes per side: no line")
    }

    func testInstantTypesHaveNoLine() {
        for t in [EventKind.bottle, EventKind.diaper, EventKind.note] {
            XCTAssertNil(draft(t, start: -m(10), end: nil).timesSummary(now: now), t)
        }
    }

    // MARK: The form

    func testTheTimesAreOneCard() throws {
        let b = try body
        XCTAssertFalse(b.contains("Has an end"), "no separate Has an end section")
        XCTAssertFalse(b.contains("accessibilityIdentifier(\"hasEnd\")"), "the switch is now editStill: on means no end")
        let card = try section(b, from: "GlassSection { TimeSelector(label: draft.hasEnd ? TimeSelector.startLabel", to: "draft.timesSummary(now: now)")
        XCTAssertEqual(card.components(separatedBy: "GlassSection").count - 1, 1, "start, switch and end in one GlassSection")
        let start = try XCTUnwrap(card.range(of: "id: \"start\"")), toggle = try XCTUnwrap(card.range(of: "Toggle(EventDraft.stillLabel(type: draft.type)"))
        let end = try XCTUnwrap(card.range(of: "TimeSelector(label: EventDraft.endLabel(type: draft.type)"))
        XCTAssertLessThan(start.lowerBound, toggle.lowerBound); XCTAssertLessThan(toggle.lowerBound, end.lowerBound)
        XCTAssertEqual(card.components(separatedBy: "SectionDivider()").count - 1, 2, "a divider before the switch and before the end")
        XCTAssertTrue(card.contains("if !draft.isStillGoing"), "the end only while the switch is off")
        XCTAssertTrue(card.contains(".accessibilityIdentifier(\"editStill\")"))
        XCTAssertTrue(card.contains("draft.setStillGoing($0, now: now)"))
    }

    func testTheLineUnderTheCardIsSmallAndDim() throws {
        let b = try body
        let line = try section(b, from: "draft.timesSummary(now: now)", to: "EventDraft.takesNote")
        XCTAssertTrue(line.contains("Theme.ui(13)"), line); XCTAssertTrue(line.contains("Theme.textDim"), line)
    }

    func testTheFeedLineMovedUnderTheCard() throws {
        let fields = try section(try source("Lull/Log/EventForm.swift"), from: "@ViewBuilder private var fields", to: "private func minutesRow")
        XCTAssertFalse(fields.contains("\"Feeding \\("), "not in the minutes section any more: under the times card")
    }

    func testTheBottleSaysTheyDidntFinish() throws {
        let s = try source("Lull/Log/EventForm.swift")
        XCTAssertTrue(s.contains("Toggle(LogText.didntFinish(ref)"))
        XCTAssertFalse(s.contains("Toggle(\"Did not finish\""))
    }
}
