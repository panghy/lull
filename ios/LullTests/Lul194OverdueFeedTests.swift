import Foundation
import SwiftUI
import XCTest
@testable import Lull

/// LUL-194: overdue feed shows time since last feed across Home, Live Activity, and Dynamic Island.
@MainActor final class Lul194OverdueFeedTests: XCTestCase {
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

    private func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    private func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: end ?? start)
    }

    private func bottle(_ id: String, _ at: Date, ml: Double = 120) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": .number(ml)], updatedAt: at)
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

    // MARK: 1. Home RingCentre overdue feed pill & VoiceOver

    func testOverdueFeedShowsFedAgoAndShortFormAndVoiceOver() {
        let now = t(11, 41)
        let wake = sleep("s1", t(9, 30), t(10, 45)) // awake 56m
        let lastFeed = bottle("b1", t(8, 1))        // fed 3h 40m ago
        let c = makeCentre(events: [wake, lastFeed], feed: feedRow(likely: t(11, 5)), now: now, planCreated: t(9, 0))

        XCTAssertEqual(c.label, "Feed overdue")
        XCTAssertEqual(c.tone, .overdue)
        XCTAssertEqual(c.seconds, 36 * 60)
        XCTAssertEqual(c.chip, "fed 3h 40m ago · awake 56m")
        XCTAssertEqual(c.chipShort, "fed 3h 40m ago")
        XCTAssertEqual(c.spoken, "Feed, 36 minutes late. Last feed 3 hours 40 minutes ago. Awake for 56 minutes.")
    }

    func testOverdueFeedFormatsSubHourAndWholeHourAndAsleep() {
        let now = t(11, 41)
        let wake = sleep("s1", t(9, 30), t(10, 45))

        let subHour = makeCentre(events: [wake, bottle("b1", t(10, 59))], feed: feedRow(likely: t(11, 23)), now: now, planCreated: t(11, 10))
        XCTAssertEqual(subHour.chip, "fed 42m ago · awake 56m")
        XCTAssertEqual(subHour.chipShort, "fed 42m ago")

        let exactHour = makeCentre(events: [wake, bottle("b1", t(8, 41))], feed: feedRow(likely: t(11, 5)), now: now, planCreated: t(9, 0))
        XCTAssertEqual(exactHour.chip, "fed 3h ago · awake 56m")
        XCTAssertEqual(exactHour.chipShort, "fed 3h ago")

        let nightNow = t(2, 41, day: 12)
        let nightSleep = sleep("n1", t(1, 31, day: 12), nil)
        let eveningBottle = bottle("b-eve", t(23, 1, day: 11))
        let dream = feedRow("df-1", likely: t(2, 5, day: 12), kind: PlanKind.dreamFeed)
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 30, day: 11), likely: t(19, 45, day: 11), latest: t(20, 0, day: 11))
        let asleep = makeCentre(events: [eveningBottle, nightSleep], feed: dream, now: nightNow, extraRows: [bed], planCreated: t(23, 30, day: 11))
        XCTAssertEqual(asleep.label, "Dream feed overdue")
        XCTAssertEqual(asleep.chip, "fed 3h 40m ago · asleep 1h 10m")
        XCTAssertEqual(asleep.chipShort, "fed 3h 40m ago")
        XCTAssertEqual(asleep.spoken, "Dream feed, 36 minutes late. Last feed 3 hours 40 minutes ago. Asleep for 1 hour 10 minutes.")
    }

    // MARK: 2. Live Activity projection & presentation RED guards

    func testLiveActivityProjectionEmitsLastFeedAtOnFeedOverdue() throws {
        let now = t(11, 41)
        let fedAt = t(8, 1)
        let feed = feedRow(likely: t(11, 5))
        let plan = PlanDTO(rows: [feed], dayStart: t(7, 0), createdAt: t(9, 0))
        let state = try XCTUnwrap(LiveActivityProjection.project(.init(
            babyName: "Theo",
            colorIndex: 2,
            babyCount: 1,
            dreamFeedOn: true,
            plan: plan,
            events: [sleep("s1", t(9, 30), t(10, 45)), bottle("b1", fedAt)],
            now: now,
            isNight: false,
            nightStartedAt: nil
        )))
        XCTAssertEqual(state.phaseKind, .feedOverdue)

        let data = try JSONEncoder().encode(state)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["lastFeedAt"] as? Double, floor(fedAt.timeIntervalSince1970))
    }

    func testLiveActivityPresentationUsesFedElapsedAndDropOrderWhenLastFeedAtPresent() throws {
        let now = t(11, 41)
        let dueAt = t(11, 5)
        let fedAt = t(8, 1)
        let wakeAt = t(10, 45)
        let payload = """
        {
          "schemaVersion": 1,
          "babyName": "Theo",
          "babyColorIndex": 2,
          "showBabyName": true,
          "phase": "feed_overdue",
          "planRowId": "feed-1",
          "feedMethod": "bottle",
          "feedAmountMl": 118,
          "volumeUnit": "oz",
          "targetKind": "feed_now",
          "targetTimeAt": \(Int(dueAt.timeIntervalSince1970)),
          "awakeSinceAt": \(Int(wakeAt.timeIntervalSince1970)),
          "lastFeedAt": \(Int(fedAt.timeIntervalSince1970))
        }
        """
        let state = try JSONDecoder().decode(LullActivityAttributes.ContentState.self, from: Data(payload.utf8))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: state, now: now, calendar: cal)

        XCTAssertEqual(p.elapsed?.word, "Fed")
        XCTAssertEqual(p.elapsed?.since, fedAt)
        XCTAssertEqual(p.lockScreenTargetCandidates, [
            .init(includeElapsed: true, label: "Bottle · was due 11:05 AM · ~4 oz"),
            .init(includeElapsed: true, label: "was due 11:05 AM"),
            .init(includeElapsed: true, label: ""),
        ])
        XCTAssertTrue(p.accessibilityLabel.contains("Last fed 3 hours 40 minutes ago"), p.accessibilityLabel)
    }
}
