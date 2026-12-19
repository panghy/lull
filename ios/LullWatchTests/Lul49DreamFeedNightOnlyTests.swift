import XCTest
@testable import LullWatch

/// LUL-49: a dream feed belongs to the night. A 9:00 AM nap (or a morning awake) never says "dream feed 10:30p"; the night sleep still
/// counts down to it and says "Dream feed now" when it is due.
final class Lul49DreamFeedNightOnlyTests: XCTestCase {
    let cal = Calendar.current
    func d(_ h: Int, _ m: Int = 0, day: Int = 18) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    let napId = "0a0a0a0a-0000-4000-8000-00000000049a"
    let nightId = "0a0a0a0a-0000-4000-8000-00000000049b"

    func sleep(_ id: String, _ start: Date, _ end: Date? = nil) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, payload: ["location": "crib"], source: "tap", updatedAt: start)
    }
    /// Tonight's dream feed around 10:30 PM (10:15 to 11:00).
    func dreamRow(day: Int = 18) -> PlanRow {
        PlanRow(id: "dream", kind: PlanKind.dreamFeed, earliest: d(22, 15, day: day), likely: d(22, 30, day: day), latest: d(23, day: day), hardLimit: nil, why: nil,
                gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }
    /// A bedtime row whose window opens at 7:00 PM of `day`, its morning the next day (should wake 6:45, must wake 7:15).
    func bedtimeRow(day: Int = 18, linkedTo: String? = nil, morning: Bool = true) -> PlanRow {
        PlanRow(id: "bed-\(day)", kind: PlanKind.bedtime, earliest: d(19, day: day), likely: d(19, 30, day: day), latest: d(20, day: day), hardLimit: nil, why: nil,
                gradient: morning ? Gradient(shouldWakeBy: d(6, 45, day: day + 1), mustWakeBy: d(7, 15, day: day + 1)) : nil,
                sleepEventId: linkedTo, confidence: nil, volumeMl: nil)
    }
    func napRow(linkedTo: String?) -> PlanRow {
        PlanRow(id: "nap-1", kind: PlanKind.nap, earliest: d(8, 45), likely: d(9), latest: d(9, 20), hardLimit: nil, why: nil,
                gradient: Gradient(shouldWakeBy: d(10, 30)), sleepEventId: linkedTo, confidence: nil, volumeMl: nil)
    }
    func noDreamFeed(_ s: WatchNowState, _ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(s.phaseLabel.hasPrefix("Dream feed"), "\(note): \(s.phaseLabel)", file: file, line: line)
        XCTAssertFalse(s.subline?.contains("dream feed") ?? false, "\(note): \(s.subline ?? "nil")", file: file, line: line)
        XCTAssertFalse(s.isFeedPhase, note, file: file, line: line)
    }

    // MARK: 1. 9:00 AM unlinked morning nap, tonight's 10:30 PM dream feed

    func testUnlinkedMorningNapNeverShowsTonightsDreamFeed() {
        let plan = PlanDTO(rows: [napRow(linkedTo: nil), bedtimeRow(), dreamRow()])
        for now in [d(9, 5), d(9, 30), d(10, 15)] {
            let s = WatchNowState.compute(events: [sleep(napId, d(9))], plan: plan, now: now, dreamFeedOn: true)
            XCTAssertEqual(s.mode, .asleep)
            XCTAssertEqual(s.phaseLabel, "Asleep for", "\(now)")
            XCTAssertNil(s.subline, "no wake target before the re-plan, and never \"dream feed 10:30p\"")
            XCTAssertEqual(s.track, .solid)
            noDreamFeed(s, "9 AM nap at \(now)")
            XCTAssertEqual(s.complication(now: now).phaseLabel, "Asleep")
        }
    }

    func testUnlinkedMorningNapWithYesterdaysCachedBedtimeIsNotTheNight() {
        // yesterday's bedtime row (window from 7 PM yesterday, no morning on it) is still cached: a 9 AM nap began after its earliest, yet is no night
        let stale = PlanDTO(rows: [bedtimeRow(day: 17, morning: false), dreamRow()])
        let s = WatchNowState.compute(events: [sleep(napId, d(9))], plan: stale, now: d(9, 30))
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertNil(s.subline); XCTAssertEqual(s.track, .solid)
        noDreamFeed(s, "stale bedtime")
        // the same with yesterday's morning on it (must wake 7:15 AM, before the nap)
        let withMorning = PlanDTO(rows: [bedtimeRow(day: 17), dreamRow()])
        let m = WatchNowState.compute(events: [sleep(napId, d(9))], plan: withMorning, now: d(9, 30))
        XCTAssertEqual(m.phaseLabel, "Asleep for"); XCTAssertNil(m.subline, "never yesterday's wake, never tonight's dream feed")
        noDreamFeed(m, "stale bedtime with morning")
    }

    func testAStaleOpenNightNeverMakesAMorningNapTheNight() {
        // the cached plan still says last night is open (no re-plan yet): the 9 AM nap is not the night's
        let night = NightDTO(sleepEventId: nightId, startedAt: d(19, 30, day: 17), endedAt: nil)
        let plan = PlanDTO(rows: [bedtimeRow(day: 17, morning: false), dreamRow()], night: night)
        let s = WatchNowState.compute(events: [sleep(nightId, d(19, 30, day: 17), d(6, 30)), sleep(napId, d(9))], plan: plan, now: d(9, 30))
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertNil(s.subline)
        noDreamFeed(s, "stale open night")
    }

    // MARK: 2. 9:00 AM linked nap

    func testLinkedMorningNapShowsTheNapWakeOnly() {
        let plan = PlanDTO(rows: [napRow(linkedTo: napId), bedtimeRow(), dreamRow()])
        let early = WatchNowState.compute(events: [sleep(napId, d(9))], plan: plan, now: d(9, 15))
        XCTAssertEqual(early.phaseLabel, "Asleep for"); XCTAssertEqual(early.subline, "wake by " + WatchFmt.short(d(10, 30)))
        XCTAssertEqual(early.track, .progress(d(9)...d(10, 30)))
        noDreamFeed(early, "linked nap 9:15")
        let soon = WatchNowState.compute(events: [sleep(napId, d(9))], plan: plan, now: d(9, 45))
        XCTAssertEqual(soon.phaseLabel, "Wake in"); XCTAssertEqual(soon.clock, .countDown(to: d(10, 30)))
        noDreamFeed(soon, "linked nap 9:45")
        let late = WatchNowState.compute(events: [sleep(napId, d(9))], plan: plan, now: d(10, 40))
        XCTAssertEqual(late.phaseLabel, "Time to wake")
        noDreamFeed(late, "linked nap 10:40")
    }

    // MARK: 3. 9:00 AM awake

    func testAwakeInTheMorningNeverNamesTonightsDreamFeed() {
        let plan = PlanDTO(rows: [dreamRow()])
        let events = [sleep(nightId, d(19, 30, day: 17), d(6, 30))]
        for now in [d(9), d(12), d(18)] {
            let s = WatchNowState.compute(events: events, plan: plan, now: now)
            XCTAssertEqual(s.mode, .awake)
            XCTAssertEqual(s.phaseLabel, "Awake", "\(now)")
            XCTAssertNotEqual(s.subline, "dream feed " + WatchFmt.short(d(22, 30)))
            noDreamFeed(s, "awake at \(now)")
        }
        // a regular feed still shows
        let feed = PlanRow(id: "f1", kind: PlanKind.feed, earliest: d(9, 45), likely: d(10), latest: d(10, 30), hardLimit: nil, why: nil,
                           gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
        let s = WatchNowState.compute(events: events, plan: PlanDTO(rows: [feed, dreamRow()]), now: d(9, 30))
        XCTAssertEqual(s.phaseLabel, "Feed in"); XCTAssertEqual(s.subline, "feed " + WatchFmt.short(d(10)))
    }

    // MARK: 4. Night sleep regression

    func nightStates(_ plan: PlanDTO, sleepId: String) -> [WatchNowState] {
        [d(20), d(21, 45), d(22, 30)].map { WatchNowState.compute(events: [sleep(sleepId, d(19, 30))], plan: plan, now: $0) }
    }
    func assertNightDreamFeed(_ s: [WatchNowState], _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(s[0].phaseLabel, "Asleep for", note, file: file, line: line)
        XCTAssertEqual(s[0].subline, "dream feed " + WatchFmt.short(d(22, 30)), note, file: file, line: line)
        XCTAssertEqual(s[1].phaseLabel, "Dream feed in", note, file: file, line: line)
        XCTAssertEqual(s[1].clock, .countDown(to: d(22, 30)), note, file: file, line: line)
        XCTAssertEqual(s[2].phaseLabel, "Dream feed now", note, file: file, line: line)
        XCTAssertEqual(s[2].complication(now: d(22, 30)).phaseLabel, "Feed", note, file: file, line: line)
    }

    func testNightSleepLinkedToBedtimeStillCountsDownToTheDreamFeed() {
        assertNightDreamFeed(nightStates(PlanDTO(rows: [bedtimeRow(linkedTo: nightId), dreamRow()]), sleepId: nightId), "linked to bedtime")
    }

    func testNightSleepWithTheNightOpenStillCountsDownToTheDreamFeed() {
        let night = NightDTO(sleepEventId: nightId, startedAt: d(19, 30), endedAt: nil)
        assertNightDreamFeed(nightStates(PlanDTO(rows: [dreamRow()], night: night), sleepId: nightId), "the night is open")
    }

    func testUnlinkedNightSleepFromTonightsBedtimeWindowStillCountsDownToTheDreamFeed() {
        assertNightDreamFeed(nightStates(PlanDTO(rows: [bedtimeRow(), dreamRow()]), sleepId: nightId), "unlinked, from tonight's bedtime window")
    }

    func testANightReSettleBorrowsTheMorningAndKeepsTheDreamFeed() {
        // up at 21:00 and back down at 21:10, unlinked: still the night (open), so the dream feed and the bedtime row's morning
        let night = NightDTO(sleepEventId: nightId, startedAt: d(19, 30), endedAt: nil)
        let plan = PlanDTO(rows: [bedtimeRow(linkedTo: nightId), dreamRow()], night: night)
        let s = WatchNowState.compute(events: [sleep(nightId, d(19, 30), d(21)), sleep("resettle", d(21, 10))], plan: plan, now: d(21, 45))
        XCTAssertEqual(s.phaseLabel, "Dream feed in")
        let fed = PlanDTO(rows: [bedtimeRow(linkedTo: nightId)], night: night)
        let later = WatchNowState.compute(events: [sleep(nightId, d(19, 30), d(21)), sleep("resettle", d(21, 10))], plan: fed, now: d(23, 30))
        XCTAssertEqual(later.subline, "wake by " + WatchFmt.short(d(6, 45, day: 19)), "the bedtime row's morning")
    }

    // MARK: 5. PR #287 review: stale open night while awake, the one-due rule, edge cases

    func feedRow(_ id: String, likely: Date, kind: String = PlanKind.feed) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: likely.addingTimeInterval(-900), likely: likely, latest: likely.addingTimeInterval(1800), hardLimit: nil, why: nil,
                gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }

    func testAStaleOpenNightIsOverOnceItsMorningCameWhileAwake() {
        // last night opened at 7:30 PM, no re-plan since: at 9 AM (awake since 6:30) the night is over, so no dream feed
        let night = NightDTO(sleepEventId: nightId, startedAt: d(19, 30, day: 17), endedAt: nil)
        let plan = PlanDTO(rows: [feedRow("odd-dream", likely: d(9, 20), kind: PlanKind.dreamFeed)], night: night)
        XCTAssertFalse(WatchNowState.isNightOpen(plan, at: d(9)))
        XCTAssertTrue(WatchNowState.isNightOpen(plan, at: d(2)), "a 2 AM night waking is still the night")
        XCTAssertTrue(WatchNowState.isNightOpen(plan, at: d(22, 15, day: 17)), "a 10:15 PM night waking is still the night")
        let s = WatchNowState.compute(events: [sleep(nightId, d(19, 30, day: 17), d(6, 30))], plan: plan, now: d(9))
        noDreamFeed(s, "stale open night at 9 AM")
        // with the bedtime row's morning (must wake 7:15 AM): over from 7:15
        let withMorning = PlanDTO(rows: [bedtimeRow(day: 17)], night: night)
        XCTAssertTrue(WatchNowState.isNightOpen(withMorning, at: d(7)))
        XCTAssertFalse(WatchNowState.isNightOpen(withMorning, at: d(7, 15)))
    }

    func testAStaleDueDreamFeedByDayNeverHidesADueRegularFeed() {
        // a regular feed due 8:50 and an odd dream feed row due 8:58 (later): by day the regular feed is the one due
        let plan = PlanDTO(rows: [feedRow("f1", likely: d(8, 50)), feedRow("odd-dream", likely: d(8, 58), kind: PlanKind.dreamFeed)])
        let s = WatchNowState.compute(events: [sleep(nightId, d(19, 30, day: 17), d(6, 30))], plan: plan, now: d(9))
        XCTAssertEqual(s.phaseLabel, "Feed now"); XCTAssertEqual(s.subline, "due " + WatchFmt.short(d(8, 50)))
        XCTAssertTrue(WatchNowState.predictedFeeds(plan: plan, live: [], now: d(9), lastWake: d(6, 30), dreamFeedOn: false).allSatisfy { !$0.isDreamFeed })
    }

    func testIsNightSleepEdgeCases() {
        let tonight = bedtimeRow()
        // a sleep the plan ties to a nap row is a nap, even from the bedtime window on
        var nap = napRow(linkedTo: napId); nap.earliest = d(18, 45); nap.likely = d(19, 5)
        XCTAssertFalse(WatchNowState.isNightSleep(sleep(napId, d(19, 5)), row: nap, plan: PlanDTO(rows: [nap, tonight])))
        // a 2 AM re-settle after an overnight feed, the night open: the night
        let open = NightDTO(sleepEventId: nightId, startedAt: d(19, 30), endedAt: nil)
        XCTAssertTrue(WatchNowState.isNightSleep(sleep("resettle", d(2, day: 19)), row: nil, plan: PlanDTO(rows: [tonight], night: open)))
        // the plan closed the night at 6:30 AM: yesterday's bedtime row never makes a 6:45 AM nap the night
        let closed = NightDTO(sleepEventId: nightId, startedAt: d(19, 30, day: 17), endedAt: d(6, 30))
        XCTAssertFalse(WatchNowState.isNightSleep(sleep(napId, d(6, 45)), row: nil, plan: PlanDTO(rows: [bedtimeRow(day: 17)], night: closed)))
        // tonight's bedtime row after a closed morning still makes a 7:30 PM unlinked sleep the night
        XCTAssertTrue(WatchNowState.isNightSleep(sleep("tonight", d(19, 30)), row: nil, plan: PlanDTO(rows: [tonight], night: closed)))
    }
}
