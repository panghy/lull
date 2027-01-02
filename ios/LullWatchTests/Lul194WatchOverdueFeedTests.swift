import Foundation
import XCTest
@testable import LullWatch

/// LUL-194 (Watch): overdue feed subline shows time since last feed (`fed 3h 40m ago · ~4 oz` / `· start L`)
/// with fallback dropping volume/side before `fed …`, while VoiceOver keeps the due time.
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

    func testOverdueBottleFeedShowsFedAgoWithVolumeAndFallbackAndVoiceOverDueTime() {
        let now = t(11, 41)
        let events = [
            bottle("h1", at: t(10, 0, day: 16)),
            bottle("h2", at: t(10, 0, day: 17)),
            bottle("b-today", at: t(8, 1)),
        ]
        let plan = PlanDTO(rows: [feedRow(likely: t(11, 5))], createdAt: t(9, 0))
        let state = WatchNowState.compute(events: events, plan: plan, now: now, unit: .oz, calendar: cal)

        XCTAssertEqual(state.phaseLabel, "Feed overdue")
        XCTAssertEqual(state.tint, .overdue)
        XCTAssertTrue(state.isOverdue)
        XCTAssertEqual(state.clock, .countUp(from: t(11, 5)))
        XCTAssertEqual(state.subline, "fed 3h 40m ago · ~4 oz")
        XCTAssertEqual(state.sublineFallback, "fed 3h 40m ago")
        let spoken = state.heroAccessibilityLabel(at: now)
        XCTAssertTrue(spoken.contains("Feed overdue"), spoken)
        XCTAssertTrue(spoken.contains("Last fed 3 hours 40 minutes ago"), spoken)
        XCTAssertTrue(spoken.contains("Was due at 11:05 AM"), spoken)
    }

    func testOverdueBreastFeedShowsFedAgoWithStartSideAndAODAllowlistAcceptsFedAgo() {
        let now = t(11, 41)
        let events = [breast("bf1", start: t(8, 1), sides: ["right"])] // started right -> suggest left
        let plan = PlanDTO(rows: [feedRow(likely: t(11, 5), method: "breast", ml: nil)], createdAt: t(9, 0))
        let state = WatchNowState.compute(events: events, plan: plan, now: now, feedingTypes: ["breast"], calendar: cal)

        XCTAssertEqual(state.subline, "fed 3h 40m ago · start L")
        XCTAssertEqual(state.sublineFallback, "fed 3h 40m ago")
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 3h 40m ago · ~4 oz"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 3h 40m ago · start L"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 42m ago"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Fed 3h ago"))
    }
}
