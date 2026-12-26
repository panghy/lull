import XCTest
import SwiftUI
@testable import Lull

/// LUL-185: Home timeline tap targets — Now row opens the last sleep (or logged wake-up) when awake,
/// open sleep when asleep, stays non-tappable when only plan.dayStart exists; Coming up rows carry
/// planned/predicted ring-card tap targets and VoiceOver hints without breaking overdue dream feed Skip.
@MainActor final class Lul185TimelineTapTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Arden", pronoun: .he)
    let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
    let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
    var account: AccountDTO { AccountDTO(member: me, members: [me, sam]) }

    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    func sleep(_ id: String, _ start: Date, _ end: Date?, location: String? = "crib", deleted: Bool = false) -> EventDTO {
        var p: [String: JSONValue] = [:]
        if let location { p["location"] = .string(location) }
        return EventDTO(id: id, type: EventKind.sleep, start: start, end: end, payload: p, updatedAt: end ?? start, deleted: deleted)
    }

    func wakeEvent(_ id: String, _ at: Date, deleted: Bool = false) -> EventDTO {
        EventDTO(id: id, type: EventKind.dayStart, start: at, end: at, payload: [:], updatedAt: at, deleted: deleted)
    }

    func bottle(_ id: String, _ at: Date, ml: Double = 120) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: at,
                 payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"], updatedAt: at)
    }

    func dayPlan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10),
                          why: "Wake window about 2 h 15.",
                          gradient: Gradient(cueFrom: t(14, 40), idealDown: t(14, 55), mustDownBy: t(15, 10), shouldWakeBy: t(15, 45)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19, 0), latest: t(19, 20),
                          why: "Protecting tonight's stretch.",
                          gradient: Gradient(cueFrom: t(18, 40), idealDown: t(19, 0), mustDownBy: t(19, 20)))
        return PlanDTO(rows: [nap, bed], dayStart: t(7, 5), createdAt: t(7, 0))
    }

    func feedPrediction(_ id: String, at likely: Date, method: FeedPrediction.Method, ml: Double? = 120,
                        isDreamFeed: Bool = false, isDueNow: Bool = false, isOverdue: Bool = false,
                        earliest: Date? = nil, latest: Date? = nil, now: Date? = nil) -> FeedPrediction {
        let e = earliest ?? likely.addingTimeInterval(-15 * 60)
        let l = latest ?? likely.addingTimeInterval(15 * 60)
        return FeedPrediction(id: id, method: method, earliest: e, likely: likely, latest: l,
                              volume: method == .breast ? nil : ml.map { VolumeRange(min: $0 - 10, max: $0 + 10) },
                              why: "About 3 hours since the last feed.", isDueNow: isDueNow,
                              at: isDueNow ? (now ?? likely) : likely, isDreamFeed: isDreamFeed,
                              isPastWindow: false, isOverdue: isOverdue)
    }

    // MARK: 1. Now row (awake & asleep)

    func testAwakeNowWithEndedSleepWithin60sCarriesSleepIDHintAndKeepsSleepInEarlier() throws {
        let now = t(13, 20)
        let nap1 = sleep("s1", t(8, 56), t(9, 50))
        let nap2 = sleep("s2", t(11, 4), t(12, 38))
        let sections = TodayTimeline.sections(events: [nap1, nap2], plan: dayPlan(), now: now, calendar: cal, baby: baby, account: account, nowRow: true)
        let awake = try XCTUnwrap(sections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(awake.id, "now")
        XCTAssertEqual(awake.eventIDs, ["s2"])
        XCTAssertNil(awake.tapTarget)
        XCTAssertTrue(awake.isTappable)
        XCTAssertEqual(awake.accessibilityHint, "Opens the last sleep to edit")
        // Ended sleep MUST remain in Earlier today (never deduplicated like an open sleep).
        let earlierSleeps = sections.first { $0.id == .earlier }?.entries.filter { $0.kind == .sleep } ?? []
        XCTAssertEqual(earlierSleeps.map(\.id), ["sleep-s2", "sleep-s1"])

        // Deleted sleep matching elapsed.since is ignored; non-deleted sleep within 60 s wins.
        let deletedExact = sleep("s-del", t(11, 10), t(12, 38), deleted: true)
        let within60 = sleep("s-close", t(11, 0), t(12, 37, 0))   // exact 60 s boundary from 12:38:00
        let tooFar = sleep("s-far", t(10, 0), t(12, 36, 59))      // 61 s from 12:38:00
        let h = HomeModel.make(events: [nap2], plan: dayPlan(), now: now, calendar: cal)
        let boundaryEntry = try XCTUnwrap(TodayTimeline.nowEntry(home: h, events: [deletedExact, tooFar, within60], now: now, calendar: cal))
        XCTAssertEqual(boundaryEntry.eventIDs, ["s-close"])
        XCTAssertEqual(boundaryEntry.accessibilityHint, "Opens the last sleep to edit")

        // When only a deleted sleep or a sleep > 60 s away exists, Now does not link to them.
        let unmatched = try XCTUnwrap(TodayTimeline.nowEntry(home: h, events: [deletedExact, tooFar], now: now, calendar: cal))
        XCTAssertTrue(unmatched.eventIDs.isEmpty)
        XCTAssertFalse(unmatched.isTappable)
        XCTAssertNil(unmatched.accessibilityHint)

        // Multiple ended sleeps within 60 s of elapsed.since: latest by end, then start.
        let earlierEnd = sleep("s-a", t(11, 10), t(12, 37, 30))
        let laterEndEarlierStart = sleep("s-b", t(11, 0), t(12, 38, 0))
        let laterEndLaterStart = sleep("s-c", t(11, 15), t(12, 38, 0))
        let tie = try XCTUnwrap(TodayTimeline.nowEntry(home: h, events: [earlierEnd, laterEndEarlierStart, laterEndLaterStart], now: now, calendar: cal))
        XCTAssertEqual(tie.eventIDs, ["s-c"])
        XCTAssertEqual(tie.accessibilityHint, "Opens the last sleep to edit")
    }

    func testAwakeNowWithLoggedWakeEventWithin60sCarriesWakeIDAndHint() throws {
        let now = t(9, 15)
        let oldSleep = sleep("s-old", t(19, 30, day: 10), t(6, 40, day: 11))
        let wake = wakeEvent("w-1", t(7, 5))
        let deletedWake = wakeEvent("w-del", t(7, 5), deleted: true)
        let sections = TodayTimeline.sections(events: [oldSleep, wake, deletedWake], plan: dayPlan(), now: now, calendar: cal, baby: baby, account: account, nowRow: true)
        let awake = try XCTUnwrap(sections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(awake.eventIDs, ["w-1"])
        XCTAssertNil(awake.tapTarget)
        XCTAssertTrue(awake.isTappable)
        XCTAssertEqual(awake.accessibilityHint, "Opens the wake-up to edit")

        // Wake event > 60 s away is ignored.
        let h = HomeModel.make(events: [wake], plan: dayPlan(), now: now, calendar: cal)
        let farWake = wakeEvent("w-far", t(7, 3, 59))
        let missed = try XCTUnwrap(TodayTimeline.nowEntry(home: h, events: [farWake, deletedWake], now: now, calendar: cal))
        XCTAssertTrue(missed.eventIDs.isEmpty)
        XCTAssertFalse(missed.isTappable)
        XCTAssertNil(missed.accessibilityHint)

        // When both an ended sleep and a wake event are within 60 s of elapsed.since, ended sleep takes priority.
        let matchingSleep = sleep("s-match", t(19, 30, day: 10), t(7, 4, 30, day: 11))
        let both = try XCTUnwrap(TodayTimeline.nowEntry(home: h, events: [wake, matchingSleep], now: now, calendar: cal))
        XCTAssertEqual(both.eventIDs, ["s-match"])
        XCTAssertEqual(both.accessibilityHint, "Opens the last sleep to edit")
    }

    func testAwakeNowFromPlanDayStartOnlyRemainsNonTappable() throws {
        let now = t(9, 15)
        let sections = TodayTimeline.sections(events: [], plan: dayPlan(), now: now, calendar: cal, baby: baby, account: account, nowRow: true)
        let awake = try XCTUnwrap(sections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(awake.title, "Awake now")
        XCTAssertEqual(awake.detail, "since 7:05 AM")
        XCTAssertTrue(awake.eventIDs.isEmpty)
        XCTAssertNil(awake.tapTarget)
        XCTAssertFalse(awake.isTappable)
        XCTAssertNil(awake.accessibilityHint)
    }

    func testAsleepNowCarriesOpenSleepIDAndHintByDayAndNight() throws {
        let openNap = sleep("nap-open", t(12, 5), nil, location: "crib")
        let daySections = TodayTimeline.sections(events: [openNap], plan: dayPlan(), now: t(12, 47), calendar: cal, baby: baby, account: account, nowRow: true)
        let dayNow = try XCTUnwrap(daySections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(dayNow.title, "Napping now")
        XCTAssertEqual(dayNow.eventIDs, ["nap-open"])
        XCTAssertNil(dayNow.tapTarget)
        XCTAssertTrue(dayNow.isTappable)
        XCTAssertEqual(dayNow.accessibilityHint, "Opens this sleep to edit")
        XCTAssertFalse(daySections.first { $0.id == .earlier }?.entries.contains { $0.eventIDs.contains("nap-open") } ?? false)

        let openNight = sleep("night-open", t(19, 27), nil, location: "crib")
        let nightSections = TodayTimeline.sections(events: [openNight], plan: nil, now: t(21, 32), calendar: cal, baby: baby, account: account, nowRow: true)
        let nightNow = try XCTUnwrap(nightSections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(nightNow.title, "Asleep now")
        XCTAssertEqual(nightNow.eventIDs, ["night-open"])
        XCTAssertNil(nightNow.tapTarget)
        XCTAssertTrue(nightNow.isTappable)
        XCTAssertEqual(nightNow.accessibilityHint, "Opens this sleep to edit")
    }

    // MARK: 2. Coming up: planned sleeps

    func testComingUpPlannedNapBedtimeAndOverdueCarryPlannedTapTargetAndHint() throws {
        let ev = [sleep("s1", t(12, 0), t(13, 0))]
        // Future nap + bedtime
        let futureSections = TodayTimeline.sections(events: ev, plan: dayPlan(), now: t(13, 20), calendar: cal, baby: baby)
        let futureUp = try XCTUnwrap(futureSections.first { $0.id == .comingUp }?.entries)
        let nap = try XCTUnwrap(futureUp.first { $0.id == "plan-n2" })
        XCTAssertEqual(nap.tapTarget, .planned(rowID: "n2"))
        XCTAssertTrue(nap.isTappable)
        XCTAssertTrue(nap.eventIDs.isEmpty)
        XCTAssertEqual(nap.accessibilityHint, "Shows the plan for this sleep")

        let bed = try XCTUnwrap(futureUp.first { $0.id == "plan-bed" })
        XCTAssertEqual(bed.tapTarget, .planned(rowID: "bed"))
        XCTAssertTrue(bed.isTappable)
        XCTAssertEqual(bed.accessibilityHint, "Shows the plan for this sleep")

        // Overdue nap ("Nap now")
        let overdueNapSections = TodayTimeline.sections(events: ev, plan: dayPlan(), now: t(15, 0), calendar: cal, baby: baby)
        let overdueNap = try XCTUnwrap(overdueNapSections.first { $0.id == .comingUp }?.entries.first { $0.id == "plan-n2" })
        XCTAssertEqual(overdueNap.title, "Nap now")
        XCTAssertEqual(overdueNap.tapTarget, .planned(rowID: "n2"))
        XCTAssertTrue(overdueNap.isTappable)
        XCTAssertEqual(overdueNap.accessibilityHint, "Shows the plan for this sleep")

        // Overdue bedtime ("Bedtime now")
        let afterNap2 = ev + [sleep("s2", t(14, 55), t(15, 45))]
        let overdueBedSections = TodayTimeline.sections(events: afterNap2, plan: dayPlan(), now: t(19, 5), calendar: cal, baby: baby)
        let overdueBed = try XCTUnwrap(overdueBedSections.first { $0.id == .comingUp }?.entries.first { $0.id == "plan-bed" })
        XCTAssertEqual(overdueBed.title, "Bedtime now")
        XCTAssertEqual(overdueBed.tapTarget, .planned(rowID: "bed"))
        XCTAssertTrue(overdueBed.isTappable)
        XCTAssertEqual(overdueBed.accessibilityHint, "Shows the plan for this sleep")

        // A PlanRow for which PlannedSleepCard(row:calendar:) returns nil MUST NOT be tappable.
        let nonSleepRow = PlanRow(id: "feed-x", kind: PlanKind.feed, earliest: t(14, 0), likely: t(14, 15), latest: t(14, 30))
        XCTAssertNil(PlannedSleepCard(row: nonSleepRow, calendar: cal))
        let resolved = TodayTimeline.plannedTapTarget(for: nonSleepRow, calendar: cal)
        XCTAssertNil(resolved.target)
        XCTAssertNil(resolved.hint)
        let plainEntry = TodayTimeline.Entry(id: "plan-feed-x", kind: .planned, time: t(14, 15), title: "Plan", detail: "",
                                             symbol: .sleep, isFuture: true, tapTarget: resolved.target, accessibilityHint: resolved.hint)
        XCTAssertFalse(plainEntry.isTappable)
        XCTAssertNil(plainEntry.accessibilityHint)
    }

    // MARK: 3. Coming up: predicted feeds & overdue dream feed

    func testComingUpPredictedFeedsAndOverdueDreamFeedCarryPredictedTapTargetAndHint() throws {
        let now = t(13, 20)
        let feeds = [
            feedPrediction("f-bottle", at: t(14, 10), method: .bottle, ml: 120),
            feedPrediction("f-breast", at: t(16, 0), method: .breast, ml: nil),
            feedPrediction("f-dream", at: t(22, 30), method: .bottle, ml: 120, isDreamFeed: true),
        ]
        let sections = TodayTimeline.sections(events: [sleep("s1", t(11, 4), t(12, 38))], plan: dayPlan(), now: now, calendar: cal, baby: baby, feeds: feeds)
        let up = try XCTUnwrap(sections.first { $0.id == .comingUp }?.entries)
        for id in ["f-bottle", "f-breast", "f-dream"] {
            let entry = try XCTUnwrap(up.first { $0.id == "predicted-\(id)" }, id)
            XCTAssertEqual(entry.tapTarget, .predicted(id: id))
            XCTAssertTrue(entry.isTappable)
            XCTAssertTrue(entry.eventIDs.isEmpty)
            XCTAssertEqual(entry.accessibilityHint, "Shows this feed. You can log it from there.")
        }

        // Overdue dream feed past its window carries BOTH tapTarget AND skipDreamFeedRowID.
        let nightNow = t(4, 10, day: 12)
        let openNight = sleep("night", t(19, 45, day: 11), nil)
        let overdueDream = feedPrediction("p-df", at: t(3, 30, day: 12), method: .bottle, ml: 120,
                                          isDreamFeed: true, isDueNow: true, isOverdue: true,
                                          earliest: t(3, 0, day: 12), latest: t(4, 0, day: 12), now: nightNow)
        let nightSections = TodayTimeline.sections(events: [openNight], plan: nil, now: nightNow, calendar: cal, baby: baby,
                                                   feeds: [overdueDream], nowRow: true)
        let dfRow = try XCTUnwrap(nightSections.first { $0.id == .comingUp }?.entries.first { $0.id == "predicted-p-df" })
        XCTAssertEqual(dfRow.tapTarget, .predicted(id: "p-df"))
        XCTAssertEqual(dfRow.skipDreamFeedRowID, "p-df")
        XCTAssertTrue(dfRow.isTappable)
        XCTAssertEqual(dfRow.accessibilityHint, "Shows this feed. You can log it from there.")
    }

    // MARK: 4. Collapsed, expanded, and night timelines preserve targets

    func testCollapsedExpandedAndNightTimelinesPreserveTapTargetsAndHints() throws {
        let now = t(13, 20)
        let nap2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10),
                           gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let nap3 = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(16, 40), likely: t(16, 55), latest: t(17, 10),
                           gradient: Gradient(idealDown: t(16, 55), shouldWakeBy: t(17, 30)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 0), latest: t(19, 20))
        let multiPlan = PlanDTO(rows: [nap2, nap3, bed], dayStart: t(7, 5), createdAt: t(7, 0))
        let feeds = [
            feedPrediction("f1", at: t(14, 15), method: .bottle, ml: 120),
            feedPrediction("f2", at: t(16, 15), method: .breast, ml: nil),
        ]
        let up = try XCTUnwrap(TodayTimeline.sections(events: [], plan: multiPlan, now: now, calendar: cal, baby: baby, feeds: feeds)
            .first { $0.id == .comingUp }?.entries)
        let collapsed = ComingUp.rows(up, expanded: false)
        let expanded = ComingUp.rows(up, expanded: true)
        XCTAssertEqual(collapsed.map(\.id), ["predicted-f1", "plan-n2", "plan-bed"])
        XCTAssertEqual(expanded.map(\.id), ["predicted-f1", "plan-n2", "predicted-f2", "plan-n3", "plan-bed"])
        XCTAssertTrue(collapsed.allSatisfy { $0.isTappable && $0.tapTarget != nil && $0.accessibilityHint != nil })
        XCTAssertTrue(expanded.allSatisfy { $0.isTappable && $0.tapTarget != nil && $0.accessibilityHint != nil })

        // Night timeline with an upcoming dream feed before morning
        let nightNow = t(2, 50, day: 12)
        let nightSleep = sleep("night", t(19, 45, day: 11), nil)
        let dream = feedPrediction("p-df", at: t(3, 30, day: 12), method: .bottle, ml: 120, isDreamFeed: true)
        let nightSections = TodayTimeline.sections(events: [nightSleep], plan: nil, now: nightNow, calendar: cal, baby: baby,
                                                   feeds: [dream], nowRow: true)
        let nightNowRow = try XCTUnwrap(nightSections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(nightNowRow.eventIDs, ["night"])
        XCTAssertEqual(nightNowRow.accessibilityHint, "Opens this sleep to edit")
        let nightUpRow = try XCTUnwrap(nightSections.first { $0.id == .comingUp }?.entries.first)
        XCTAssertEqual(nightUpRow.tapTarget, .predicted(id: "p-df"))
        XCTAssertEqual(nightUpRow.accessibilityHint, "Shows this feed. You can log it from there.")
    }

    // MARK: 5. View wiring verification

    func testTodayTimelineViewAndHomeViewWireLul185PopoverAndTapHandling() throws {
        var root = URL(fileURLWithPath: #filePath)
        root.deleteLastPathComponent(); root.deleteLastPathComponent()
        let timelineSrc = try String(contentsOfFile: root.path + "/Lull/Home/TodayTimeline.swift", encoding: .utf8)
        let homeSrc = try String(contentsOfFile: root.path + "/Lull/Home/HomeView.swift", encoding: .utf8)

        let viewStart = try XCTUnwrap(timelineSrc.range(of: "struct TodayTimelineView: View"))
        let viewSrc = String(timelineSrc[viewStart.lowerBound...])
        XCTAssertTrue(viewSrc.contains("r.isTappable"), "TodayTimelineView gates tap affordance on r.isTappable")
        XCTAssertTrue(viewSrc.contains("r.accessibilityHint"), "TodayTimelineView attaches entry VoiceOver hints")
        XCTAssertTrue(viewSrc.contains("timeline.skipDreamFeed"), "Overdue dream feed Skip button stays separate")

        XCTAssertTrue(homeSrc.contains("enum RingPopoverSource"), "HomeView tracks popover source (.ring vs .timeline)")
        XCTAssertTrue(homeSrc.contains("case .planned(let rowID)"), "openTimeline handles planned tap targets")
        XCTAssertTrue(homeSrc.contains("case .predicted(let id)"), "openTimeline handles predicted tap targets")
        XCTAssertTrue(homeSrc.contains("avoid: nil"), "Timeline popovers compute placement without ring-centre avoidance")
        XCTAssertTrue(homeSrc.contains("ringPopoverSource == .timeline"), "HomeView hosts timeline-anchored popover")
        XCTAssertTrue(homeSrc.contains("ringPopoverSource == .ring"), "Ring popover is gated to ring source")
    }
}
