import XCTest
@testable import Lull

/// LUL-134: direct parity contract between iPhone `HomeModel.lastFeedAt` and Watch `WatchNowState.lastFeedAt`
/// (compiled into `Lull` alongside `HomeModel`) across daytime, night-before-noon, after `day_start`, and
/// post-morning-close so the two surfaces can never drift apart.
@MainActor final class Lul134WatchHomeFeedParityTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func t(_ hour: Int, _ minute: Int = 0, day: Int = 18) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func sleep(_ id: String, start: Date, end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end,
                 payload: ["location": "crib"], source: "tap", updatedAt: end ?? start)
    }

    private func bottle(_ id: String, at start: Date, deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: id, type: EventKind.bottle, start: start, end: start,
                         payload: ["takenMl": 120, "milk": "formula"], source: "tap", updatedAt: start)
        e.deletedAt = deleted
        return e
    }

    private func breast(_ id: String, start: Date, minutes: Double = 20) -> EventDTO {
        let end = start.addingTimeInterval(minutes * 60)
        return EventDTO(id: id, type: EventKind.breast, start: start, end: end,
                        payload: ["sides": ["left", "right"]], source: "tap", updatedAt: end)
    }

    private func feedRow(likely: Date) -> PlanRow {
        PlanRow(id: "f-due", kind: PlanKind.feed, earliest: likely.addingTimeInterval(-900), likely: likely,
                latest: likely.addingTimeInterval(900), hardLimit: nil, why: nil, gradient: nil,
                sleepEventId: nil, confidence: nil, volumeMl: nil)
    }

    private func assertParity(events: [EventDTO], plan: PlanDTO, now: Date, expected: Date?, label: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let home = HomeModel.make(events: events, plan: plan, now: now, calendar: cal)
        let live = events.filter { !$0.deleted }
        let watchNight = WatchNowState.isAwakeFeedNight(plan: plan, live: live, now: now, calendar: cal)
        let watchFeed = WatchNowState.lastFeedAt(in: live, now: now, isNight: watchNight, calendar: cal)
        XCTAssertEqual(home.lastFeedAt, expected, "\(label): HomeModel.lastFeedAt", file: file, line: line)
        XCTAssertEqual(watchFeed, home.lastFeedAt, "\(label): WatchNowState.lastFeedAt must match HomeModel.lastFeedAt", file: file, line: line)

        let state = WatchNowState.compute(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(state.phaseLabel, "Feed now", label, file: file, line: line)
        if let expected {
            XCTAssertEqual(state.clock, .countUp(from: expected), "\(label): Watch counts from matched last feed", file: file, line: line)
            XCTAssertEqual(state.clockLabel, "since feed", label, file: file, line: line)
        } else {
            XCTAssertEqual(state.clockLabel, "awake", "\(label): Watch falls back to awake when Home has no lastFeedAt", file: file, line: line)
        }
    }

    func testHomeAndWatchLastFeedAtMatchAcrossDayNightBeforeNoonAndAfterDayStart() {
        // 1. Daytime: today's live feed wins over deleted/future feeds; yesterday's feed excluded
        let dayNow = t(9, 15)
        let dayPlan = PlanDTO(rows: [feedRow(likely: t(9, 15))], createdAt: t(7, 0))
        let dayEvents = [
            bottle("b-yest", at: t(21, 0, day: 17)),
            sleep("s1", start: t(19, 30, day: 17), end: t(8, 0)),
            breast("f-early", start: t(6, 0), minutes: 20),
            bottle("b-today", at: t(6, 35)),
            bottle("b-del", at: t(8, 45), deleted: t(8, 50)),
            bottle("b-future", at: t(10, 0)),
        ]
        assertParity(events: dayEvents, plan: dayPlan, now: dayNow, expected: t(6, 35), label: "daytime with live feed")

        let dayOnlyYesterday = [
            bottle("b-yest", at: t(21, 0, day: 17)),
            sleep("s1", start: t(19, 30, day: 17), end: t(8, 0)),
        ]
        assertParity(events: dayOnlyYesterday, plan: dayPlan, now: dayNow, expected: nil, label: "daytime yesterday-only fallback")

        // 2. Night before noon (2:00 AM, open night): yesterday evening's 11:20 PM bottle counts on both
        let nightStart = t(19, 30, day: 17)
        let nightNow = t(2, 0)
        let nightPlan = PlanDTO(rows: [feedRow(likely: t(1, 55))], createdAt: t(0, 0),
                                night: NightDTO(sleepEventId: "n1", startedAt: nightStart))
        let nightEvents = [
            bottle("b-eve", at: t(23, 20, day: 17)),
            sleep("n1", start: nightStart, end: t(1, 50)),
        ]
        assertParity(events: nightEvents, plan: nightPlan, now: nightNow, expected: t(23, 20, day: 17), label: "night before noon")

        // 3. After day_start (4:50 AM, before 5:00 AM morning close, before replan closes plan.night):
        // day_start ends the night on both Home and Watch, so yesterday's 11:20 PM bottle is excluded
        let earlyMorningNow = t(4, 50)
        let dayStartPlan = PlanDTO(rows: [feedRow(likely: t(4, 48))], createdAt: t(0, 0),
                                   night: NightDTO(sleepEventId: "n1", startedAt: nightStart))
        let afterDayStartEvents = [
            bottle("b-eve", at: t(23, 20, day: 17)),
            sleep("n1", start: nightStart, end: t(4, 30)),
            EventDTO(id: "ds1", type: EventKind.dayStart, start: t(4, 45), end: t(4, 45), payload: [:], source: "tap", updatedAt: t(4, 45)),
        ]
        assertParity(events: afterDayStartEvents, plan: dayStartPlan, now: earlyMorningNow, expected: nil, label: "after day_start without morning feed")

        // With a post-midnight feed today (1:30 AM, seen by the 2:00 AM plan) after day_start, both return that morning feed
        let dayStartPlanWithFeed = PlanDTO(rows: [feedRow(likely: t(4, 48))], createdAt: t(2, 0),
                                           night: NightDTO(sleepEventId: "n1", startedAt: nightStart))
        let afterDayStartWithFeed = afterDayStartEvents + [bottle("b-am", at: t(1, 30))]
        assertParity(events: afterDayStartWithFeed, plan: dayStartPlanWithFeed, now: earlyMorningNow, expected: t(1, 30), label: "after day_start with morning feed")
    }
}
