import XCTest
import SwiftUI
@testable import Lull

/// The Today feed (the iPhone's second page, the iPad's right column): "Coming up" (predicted feeds, the next nap, bedtime), soonest
/// first, then "Earlier today" ("Earlier tonight" at night), newest first, with a quiet summary. LUL-70/LUL-159: when asked (`nowRow`),
/// a separate "Now" section sits above Coming up ("Awake now · since 12:38 PM · 42m"); the model's sections have none unless asked.
@MainActor final class TodayTimelineTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Arden", pronoun: .he)
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sleep(_ id: String, _ s: Date, _ e: Date?, location: String? = nil, note: String? = nil, by member: String? = nil) -> EventDTO {
        var p: [String: JSONValue] = [:]
        if let location { p["location"] = .string(location) }
        if let note { p["note"] = .string(note) }
        return EventDTO(id: id, type: EventKind.sleep, start: s, end: e, payload: p, updatedAt: s, memberId: member)
    }
    func bottle(_ id: String, _ at: Date, ml: Double = 120, note: String? = nil, by member: String? = nil) -> EventDTO {
        var p: [String: JSONValue] = ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"]
        if let note { p["note"] = .string(note) }
        return EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: p, updatedAt: at, memberId: member)
    }
    func diaper(_ id: String, _ at: Date, _ kind: String = "wet") -> EventDTO {
        EventDTO(id: id, type: EventKind.diaper, start: at, end: at, payload: ["kind": .string(kind)], updatedAt: at)
    }
    func plan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                          gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        return PlanDTO(rows: [nap, bed], dayStart: t(7, 5), createdAt: t(7))
    }
    let me = MemberDTO(id: "m-me", displayName: "Clement", role: .owner)
    let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
    var account: AccountDTO { AccountDTO(member: me, members: [me, sam]) }
    func build(_ ev: [EventDTO], now: Date, usePlan: Bool = true) -> [TodayTimeline.Section] {
        TodayTimeline.sections(events: ev, plan: usePlan ? plan() : nil, now: now, calendar: cal, baby: baby, account: account)
    }

    func testComingUpSoonestFirstThenEarlierTodayNewestFirstWithNoNowRow() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(7, 40)), sleep("s2", t(11, 4), t(12, 38), location: "crib"), diaper("d1", t(13))]
        let s = build(ev, now: t(13, 20))
        XCTAssertEqual(s.map(\.id), [.comingUp, .earlier])
        XCTAssertEqual(s.map(\.title), ["Coming up", "Earlier today"])
        XCTAssertNil(s[0].summary, "Coming up has no summary")
        XCTAssertEqual(s[0].entries.map(\.title), ["Next nap", "Bedtime"])
        XCTAssertEqual(s[0].entries.map(\.detail), ["~2:55 PM for ~50 min", "~7:00 PM"])
        XCTAssertTrue(s[0].entries.allSatisfy(\.isFuture))
        let earlier = s[1].entries
        XCTAssertEqual(earlier.map(\.kind), [.diaper, .sleep, .sleep, .feed, .wake])
        XCTAssertEqual(earlier.map(\.time), [t(13), t(11, 4), t(8, 56), t(7, 40), t(7, 5)], "newest first, the wake-up last")
        XCTAssertFalse(s.flatMap(\.entries).contains { $0.title == "Now" || $0.id == "now" }, "no Now row")
        XCTAssertEqual(earlier[1].title, "Nap 2"); XCTAssertEqual(earlier[1].detail, "11:04 AM – 12:38 PM · crib"); XCTAssertEqual(earlier[1].trailing, "1 h 34")
        XCTAssertEqual(earlier[2].title, "Nap 1"); XCTAssertEqual(earlier[2].detail, "8:56 AM – 9:50 AM"); XCTAssertEqual(earlier[2].trailing, "54 min")
        XCTAssertEqual(earlier[0].title, "Diaper"); XCTAssertEqual(earlier[0].detail, "1:00 PM · wet")
        XCTAssertEqual(earlier[4].title, "Woke up"); XCTAssertEqual(earlier[4].detail, "7:05 AM")
    }

    func testTheSummaryAddsUpTheBottlesAndCountsTheDiapers() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(7, 40)), sleep("s2", t(11, 4), t(12, 38)), diaper("d1", t(13)), diaper("d2", t(10)),
                  bottle("f2", t(10, 30)), bottle("f3", t(12, 50))]
        XCTAssertEqual(build(ev, now: t(13, 20)).last?.summary, "360 ml taken · 2 diapers")
        XCTAssertEqual(build([bottle("f1", t(7, 40)), sleep("s1", t(8, 56), t(9, 50)), diaper("d1", t(10))], now: t(13)).last?.summary, "120 ml taken · 1 diaper")
        XCTAssertEqual(build([bottle("f1", t(7, 40)), bottle("f2", t(9))], now: t(13)).last?.summary, "240 ml taken", "no diapers, no breastfeeding: left out")
        XCTAssertNil(build([], now: t(13)).last?.summary, "only the wake-up: no summary")
    }

    // MARK: The summary's sums

    func milkBottle(_ id: String, _ at: Date, milk: String?, taken: Double?, offered: Double?, deleted: Bool = false) -> EventDTO {
        var p: [String: JSONValue] = [:]
        if let milk { p["milk"] = .string(milk) }
        if let taken { p["takenMl"] = .number(taken) }
        if let offered { p["offeredMl"] = .number(offered) }
        return EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: p, updatedAt: at, deleted: deleted)
    }
    func breast(_ id: String, _ at: Date, minutes: Int, sideSeconds: [String: Double]? = nil) -> EventDTO {
        var p: [String: JSONValue] = ["sides": .array((sideSeconds.map { Array($0.keys).sorted() } ?? ["left"]).map { .string($0) })]
        if let sideSeconds { p["sideSeconds"] = .object(sideSeconds.mapValues { .number($0) }) }
        return EventDTO(id: id, type: EventKind.breast, start: at, end: at.addingTimeInterval(Double(minutes) * 60), payload: p, updatedAt: at)
    }

    func testTheTotalsUseWhatWasTakenElseWhatWasOfferedPerKindAndTheBreastMinutes() {
        let ev = [milkBottle("a", t(7), milk: "formula", taken: 90, offered: 120),        // taken: 90
                  milkBottle("b", t(9), milk: "formula", taken: nil, offered: 270),       // no taken: the offered 270
                  milkBottle("c", t(11), milk: "breast_milk", taken: 240, offered: 240),
                  milkBottle("d", t(12), milk: nil, taken: 30, offered: nil),             // no kind: in the total only
                  milkBottle("x", t(12, 30), milk: "formula", taken: 500, offered: 500, deleted: true),
                  breast("l", t(8), minutes: 40, sideSeconds: ["left": 900, "right": 1200]),   // the sides: 35 min, not the 40 of its length
                  breast("m", t(10), minutes: 14),                                             // no sides: its length, 14 min
                  diaper("d1", t(10, 30)), diaper("d2", t(13))]
        let tot = TodayTimeline.Totals(ev.filter { !$0.deleted })
        XCTAssertEqual(tot.takenMl, 630, "taken, else offered; every kind and no kind together")
        XCTAssertEqual(tot.breastSeconds, 49 * 60); XCTAssertEqual(tot.diapers, 2)
        XCTAssertEqual(TodayTimeline.summary(tot), "630 ml taken · breast 49 min · 2 diapers")
        XCTAssertEqual(build(ev, now: t(14)).last?.summary, "630 ml taken · breast 49 min · 2 diapers",
                       "the section adds up its own window, without the deleted bottle")
    }

    func testTheSummaryLeavesOutWhatIsZero() {
        func sum(_ ev: [EventDTO]) -> String? { TodayTimeline.summary(TodayTimeline.Totals(ev)) }
        XCTAssertEqual(sum([milkBottle("c", t(11), milk: "breast_milk", taken: 240, offered: nil)]), "240 ml taken", "only the total, no breakdown by kind")
        XCTAssertEqual(sum([breast("m", t(10), minutes: 65), diaper("d", t(11))]), "breast 1 h 5 min · 1 diaper", "no bottles: no ml part")
        XCTAssertEqual(sum([diaper("d", t(11)), diaper("e", t(12))]), "2 diapers")
        XCTAssertNil(sum([sleep("s", t(9), t(10))]), "naps are not counted any more")
        XCTAssertEqual(sum([milkBottle("a", t(7), milk: "formula", taken: 0, offered: 120)]), nil, "nothing taken")
    }

    func testEachFeedIsItsOwnRowWithWhoLoggedItAndTheNote() {
        let ev = [bottle("a", t(12, 50), ml: 90, note: "He pushed the last bit away.", by: "m-sam"), bottle("b", t(12, 40), by: "m-me"), bottle("c", t(12, 30))]
        let feeds = build(ev, now: t(13)).last!.entries.filter { $0.kind == .feed }
        XCTAssertEqual(feeds.map(\.eventIDs), [["a"], ["b"], ["c"]], "close feeds are not merged")
        XCTAssertEqual(feeds[0].title, "Bottle")
        XCTAssertEqual(feeds[0].detail, "12:50 PM · 90 ml formula")
        XCTAssertEqual(feeds[0].footnote, "Sam · “He pushed the last bit away.”")
        XCTAssertNil(feeds[1].footnote, "your own entry: no name")
        XCTAssertNil(feeds[2].footnote, "no member, no note: no third line")
    }

    func testADecisionReadsQuestionThenAnswerAndWhoAnswered() {
        let d = EventDTO(id: "d", type: EventKind.decision, start: t(12, 30), payload: ["choice": "ten_more", "promptId": "nap-2:should_wake_by"],
                         updatedAt: t(12, 30), memberId: "m-me")
        let e = build([d], now: t(13)).last!.entries.first { $0.kind == .decision }
        XCTAssertEqual(e?.title, "Wake Arden?")
        XCTAssertEqual(e?.detail, "12:30 PM → 10 more minutes")
        XCTAssertNil(e?.footnote, "your own answer: no name")
        XCTAssertEqual(e?.eventIDs, ["d"])
    }

    func testAtNightTheHeadingIsEarlierTonightAndAnEmptyComingUpIsHidden() {
        // the evening of the 10th into the 11th: put down 7:10 PM, awake 11:40 PM, back down at 12:05 AM, now 2:14 AM
        let ev = [bottle("day", t(15, day: 10), ml: 90), sleep("night", t(19, 10, day: 10), t(23, 40, day: 10), location: "crib"),
                  bottle("dream", t(22, 30, day: 10)), diaper("d", t(23, 42, day: 10)), sleep("again", t(0, 5), nil)]
        let s = build(ev, now: t(2, 14), usePlan: false)
        XCTAssertEqual(s.map(\.id), [.earlier, .day], "nothing coming up at night: no Coming up section; then the day before")
        XCTAssertEqual(s[0].title, "Earlier tonight")
        XCTAssertEqual(s[0].summary, "120 ml taken · 1 diaper", "the afternoon's bottle is in the day's section")
        let e = s[0].entries
        XCTAssertEqual(e.map(\.id), ["sleep-again", "diaper-d", "sleep-night", "feed-dream"])
        XCTAssertEqual(e[0].title, "Asleep"); XCTAssertEqual(e[0].detail, "since 12:05 AM"); XCTAssertEqual(e[0].trailing, "2 h 9 so far")
        XCTAssertEqual(e[2].title, "Night sleep"); XCTAssertEqual(e[2].detail, "7:10 PM – 11:40 PM · crib"); XCTAssertEqual(e[2].trailing, "4 h 30")
        XCTAssertFalse(e.contains { $0.kind == .wake }, "no wake-up in the night's section")
        XCTAssertEqual(s[1].title, "Yesterday", "after midnight the evening's day is yesterday")
        XCTAssertEqual(s[1].entries.map(\.id), ["feed-day"]); XCTAssertEqual(s[1].summary, "90 ml taken")
    }

    /// A full day, then the night: 6:50 AM wake, naps at 9:10 and 12:05, feeds and diapers, down at 7:10 PM, a dream feed at 8:30 PM.
    func dayThenNight(nightDay d: Int = 11) -> [EventDTO] {
        [sleep("lastNight", t(19, 30, day: d - 1), t(6, 50, day: d)), sleep("nap1", t(9, 10, day: d), t(10, 20, day: d)), bottle("b1", t(10, 40, day: d)),
         diaper("d1", t(11, 5, day: d)), sleep("nap2", t(12, 5, day: d), t(13, 25, day: d)), bottle("b2", t(15, day: d)), diaper("d2", t(17, day: d)),
         sleep("night", t(19, 10, day: d), nil), bottle("dream", t(20, 30, day: d))]
    }
    let dayIDs = ["diaper-d2", "feed-b2", "sleep-nap2", "diaper-d1", "feed-b1", "sleep-nap1", "wake"]

    func testAt9pmTheNightThenEarlierTodayFromMidnightToBedtime() {
        let s = build(dayThenNight(), now: t(21), usePlan: false)
        XCTAssertEqual(s.map(\.id), [.earlier, .day])
        XCTAssertEqual(s.map(\.title), ["Earlier tonight", "Earlier today"], "before midnight the evening's day is today")
        XCTAssertEqual(s[0].entries.map(\.id), ["sleep-night", "feed-dream"], "tonight, newest first (the open sleep at the top)")
        XCTAssertEqual(s[0].summary, "120 ml taken")
        XCTAssertEqual(s[1].entries.map(\.id), dayIDs, "the day, newest first, the wake-up last")
        XCTAssertEqual(s[1].summary, "240 ml taken · 2 diapers")
        XCTAssertEqual(s[1].entries.last?.detail, "6:50 AM")
        XCTAssertEqual(s[1].entries.first { $0.id == "sleep-nap2" }?.title, "Nap 2")
        // the day's range: from its midnight to the night's start; last night's sleep is in neither
        XCTAssertTrue(s[1].entries.allSatisfy { $0.time >= t(0) && $0.time < t(19, 10) })
        XCTAssertTrue(s[0].entries.allSatisfy { $0.time >= t(19, 10) })
        let ids = s.flatMap(\.entries).map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "no entry in two sections")
        XCTAssertFalse(ids.contains("sleep-lastNight"))
    }

    func testAt214amTheNightThenYesterday() {
        var ev = dayThenNight()
        ev[7] = sleep("night", t(19, 10), t(23, 40))   // up at 11:40 PM, then back down at 12:05 AM
        ev += [diaper("d3", t(23, 45)), sleep("again", t(0, 5, day: 12), nil)]
        let s = build(ev, now: t(2, 14, day: 12), usePlan: false)
        XCTAssertEqual(s.map(\.id), [.earlier, .day])
        XCTAssertEqual(s.map(\.title), ["Earlier tonight", "Yesterday"])
        XCTAssertEqual(s[0].entries.map(\.id), ["sleep-again", "diaper-d3", "sleep-night", "feed-dream"])
        XCTAssertEqual(s[0].summary, "120 ml taken · 1 diaper")
        XCTAssertEqual(s[1].entries.map(\.id), dayIDs)
        XCTAssertEqual(s[1].summary, "240 ml taken · 2 diapers")
        let ids = s.flatMap(\.entries).map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "no entry in two sections")
    }

    func testByDayNothingChanges() {
        let ev = Array(dayThenNight().prefix(7))   // the day only, at 5:30 PM
        XCTAssertEqual(build(ev, now: t(17, 30)).map(\.id), [.comingUp, .earlier])
        XCTAssertEqual(build(ev, now: t(17, 30)).last?.title, "Earlier today")
    }

    func testAnEmptyDayBeforeTheNightIsHidden() {
        // nothing logged that day before the night began (a first night with the app)
        let s = build([sleep("night", t(19, 10), nil)], now: t(21), usePlan: false)
        XCTAssertEqual(s.map(\.id), [.earlier])
    }

    /// A night that began after midnight (down at 12:30 AM): the day section is still the evening's day, from its midnight, with its
    /// evening, not the half hour since midnight.
    func testANightThatBeganAfterMidnightKeepsTheWholeDayBefore() {
        var ev = Array(dayThenNight(nightDay: 10).prefix(7))            // the 10th: up at 6:50, naps, feeds, diapers
        ev += [bottle("late", t(21, day: 10)), diaper("d9", t(23, day: 10)), sleep("night", t(0, 30), nil)]
        let ids = ["diaper-d9", "feed-late"] + dayIDs
        // no plan: the night's day is the day before 12:30 AM
        let s = build(ev, now: t(2, 14), usePlan: false)
        XCTAssertEqual(s.map(\.id), [.earlier, .day])
        XCTAssertEqual(s[0].entries.map(\.id), ["sleep-night"])
        XCTAssertEqual(s[1].title, "Yesterday")
        XCTAssertEqual(s[1].entries.map(\.id), ids, "the whole 10th, its evening too")
        XCTAssertEqual(s[1].summary, "360 ml taken · 3 diapers")
        // with a plan: anchored on its day start
        let p = PlanDTO(rows: [], dayStart: t(6, 50, day: 10), createdAt: t(6, 50, day: 10))
        let withPlan = TodayTimeline.sections(events: ev, plan: p, now: t(2, 14), calendar: cal, baby: baby, account: account)
        XCTAssertEqual(withPlan.last?.id, .day); XCTAssertEqual(withPlan.last?.entries.map(\.id), ids)
    }

    // MARK: Sums the review asked to pin

    func testADeletedBottleOrDiaperIsNotCounted() {
        var gone = diaper("gone", t(11)); gone.deleted = true
        let ev = [bottle("f1", t(7, 40)), milkBottle("x", t(9), milk: "formula", taken: 200, offered: 200, deleted: true), gone, diaper("d1", t(12))]
        let tot = TodayTimeline.Totals(ev)
        XCTAssertEqual(tot.takenMl, 120); XCTAssertEqual(tot.diapers, 1)
        XCTAssertEqual(build(ev, now: t(13)).last?.summary, "120 ml taken · 1 diaper")
    }

    func testARunningBreastFeedAddsNoMinutes() {
        let running = EventDTO(id: "run", type: EventKind.breast, start: t(12, 30), end: nil, payload: ["sides": ["left"]], updatedAt: t(12, 30))
        XCTAssertEqual(TodayTimeline.Totals([running]).breastSeconds, 0)
        XCTAssertEqual(TodayTimeline.Totals([running, breast("m", t(10), minutes: 14)]).breastSeconds, 14 * 60)
        XCTAssertNil(TodayTimeline.summary(TodayTimeline.Totals([running])))
    }

    func testABottleWithOnlyOfferedAndOneOfNoKindAreInTheTotal() {
        let offeredOnly = milkBottle("o", t(9), milk: "breast_milk", taken: nil, offered: 150)
        let noKind = milkBottle("n", t(10), milk: nil, taken: 40, offered: 60)
        let tot = TodayTimeline.Totals([offeredOnly, noKind])
        XCTAssertEqual(tot.takenMl, 190, "the offered 150 (nothing taken) and the 40 of no kind")
        XCTAssertEqual(TodayTimeline.summary(tot), "190 ml taken")
    }

    // MARK: Daylight saving

    /// Europe/Amsterdam, Sunday 28 March 2027: 2:00 becomes 3:00. Neither the day across the change nor a night across it loses or
    /// repeats a row.
    func testADayAndANightAcrossTheSpringChangeKeepEveryRowOnce() {
        var ams = Calendar(identifier: .gregorian); ams.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        func a(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { ams.date(from: DateComponents(year: 2027, month: 3, day: d, hour: h, minute: m))! }
        func sec(_ ev: [EventDTO], _ now: Date) -> [TodayTimeline.Section] { TodayTimeline.sections(events: ev, plan: nil, now: now, calendar: ams, baby: baby) }
        // the day of the change: a diaper at a quarter past every hour there is, then down at 7:10 PM; now 9 pm
        let hours = [0, 1, 3] + Array(4...18)
        var ev = hours.map { diaper("h\($0)", a(28, $0, 15)) } + [sleep("night", a(28, 19, 10), nil)]
        var s = sec(ev, a(28, 21))
        XCTAssertEqual(s.map(\.id), [.earlier, .day])
        let dayIDs = s[1].entries.map(\.id)
        XCTAssertEqual(Set(dayIDs), Set(hours.map { "diaper-h\($0)" }), "every hour of the short day, none lost")
        XCTAssertEqual(dayIDs.count, hours.count, "none repeated")
        XCTAssertEqual(s[1].summary, "\(hours.count) diapers")
        // the night across the change: down 7:10 PM on the 27th, diapers at 11:30 PM, 1:30 AM and 3:15 AM; now 3:30 AM
        ev = [diaper("day", a(27, 15)), sleep("night", a(27, 19, 10), nil), diaper("n1", a(27, 23, 30)), diaper("n2", a(28, 1, 30)), diaper("n3", a(28, 3, 15))]
        s = sec(ev, a(28, 3, 30))
        XCTAssertEqual(s.map(\.id), [.earlier, .day])
        XCTAssertEqual(s[0].entries.map(\.id), ["sleep-night", "diaper-n3", "diaper-n2", "diaper-n1"])
        XCTAssertEqual(s[1].title, "Yesterday"); XCTAssertEqual(s[1].entries.map(\.id), ["diaper-day"])
        let all = s.flatMap(\.entries).map(\.id)
        XCTAssertEqual(all.count, Set(all).count)
    }

    func testAtNightComingUpHasOnlyWhatIsBeforeTheMorning() {
        // 2:14 AM in the night: tomorrow's nap and bedtime are not "coming up" yet
        let tomorrowNap = PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(9), likely: t(9, 10), latest: t(9, 30))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        let p = PlanDTO(rows: [tomorrowNap, bed], dayStart: nil, createdAt: t(19, 0, day: 10))
        let ev = [sleep("night", t(19, 10, day: 10), nil)]
        let s = TodayTimeline.sections(events: ev, plan: p, now: t(2, 14), calendar: cal, baby: baby)
        XCTAssertEqual(s.map(\.id), [.earlier], "nothing before the morning: no Coming up")
        XCTAssertEqual(s.first?.title, "Earlier tonight")
    }

    func testAnEmptyComingUpIsHiddenByDayToo() {
        XCTAssertEqual(build([bottle("f", t(19, 30))], now: t(21, 5)).map(\.id).first, .earlier, "2 hours past bedtime's row: nothing coming up")
    }

    func testAnOpenNapIsStillGoingAndNothingShowsIdsOrKeys() {
        let s = build([sleep("s", t(11, 4), nil)], now: t(11, 50))
        let nap = s.last!.entries.first { $0.kind == .sleep }
        XCTAssertEqual(nap?.title, "Asleep"); XCTAssertEqual(nap?.detail, "since 11:04 AM"); XCTAssertEqual(nap?.trailing, "46 min so far")
        for entry in s.flatMap(\.entries) { XCTAssertFalse(DecisionText.looksLikeAnId(entry.title + entry.detail), "\(entry)") }
    }

    func testEntriesAtTheSameTimeHaveAStableOrderAndTheWakeUpStaysLast() {
        let ev = [bottle("f-b", t(10)), diaper("d-a", t(10)), bottle("f-a", t(10))]
        let first = build(ev, now: t(13)).last!.entries.map(\.id)
        for order in [ev.reversed(), [ev[1], ev[0], ev[2]]] {
            XCTAssertEqual(build(Array(order), now: t(13)).last!.entries.map(\.id), first, "same-time rows keep one order")
        }
        XCTAssertEqual(first.last, "wake")
    }

    func testAnOpenNapStaysAtTheTopOfEarlierAboveWhatWasLoggedDuringIt() {
        let s = build([sleep("s", t(11, 4), nil), diaper("d1", t(11, 30))], now: t(11, 50))
        XCTAssertEqual(s.last!.entries.first?.kind, .sleep)
    }

    func testADeletedFeedIsNotCounted() {
        var gone = bottle("f2", t(9)); gone.deletedAt = t(9, 5)
        XCTAssertEqual(build([bottle("f1", t(7, 40)), gone], now: t(13)).last?.summary, "120 ml taken")
    }

    func testPastPlanRowsAreNotComingUp() {
        XCTAssertEqual(build([], now: t(17)).first?.entries.filter { $0.kind == .planned }.map(\.title), ["Bedtime"], "the 2:55 nap row is 2 hours past")
    }

    func testDurationsReadShort() {
        XCTAssertEqual(TodayTimeline.shortDuration(54 * 60), "54 min")
        XCTAssertEqual(TodayTimeline.shortDuration(94 * 60), "1 h 34")
        XCTAssertEqual(TodayTimeline.shortDuration(120 * 60), "2 h")
    }

    /// VoiceOver says an overdue feed's row is overdue, with when it was due, not "now".
    func testAnOverdueFeedsRowIsSpokenAsOverdue() throws {
        var f = PlanRow(id: "pf", kind: PlanKind.feed, earliest: t(13, 45), likely: t(14), latest: t(14, 15))
        f.method = "bottle"; f.volumeMl = VolumeRange(min: 110, max: 130)
        let p = PlanDTO(rows: plan().rows + [f], dayStart: t(7, 5), createdAt: t(7))
        func row(_ now: Date) throws -> TodayTimeline.Entry {
            let ev = [
                EventDTO(id: "hb1", type: EventKind.bottle, start: now.addingTimeInterval(-3 * 86_400), end: now.addingTimeInterval(-3 * 86_400), payload: ["takenMl": 120], updatedAt: now.addingTimeInterval(-3 * 86_400)),
                EventDTO(id: "hb2", type: EventKind.bottle, start: now.addingTimeInterval(-2 * 86_400), end: now.addingTimeInterval(-2 * 86_400), payload: ["takenMl": 120], updatedAt: now.addingTimeInterval(-2 * 86_400)),
                EventDTO(id: "hb3", type: EventKind.bottle, start: now.addingTimeInterval(-86_400), end: now.addingTimeInterval(-86_400), payload: ["takenMl": 120], updatedAt: now.addingTimeInterval(-86_400)),
                sleep("s", t(11, 4), t(12, 38)),
            ]
            let feeds = FeedPrediction.list(plan: p, events: ev, home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), now: now)
            let s = TodayTimeline.sections(events: ev, plan: p, now: now, calendar: cal, baby: baby, feeds: feeds)
            return try XCTUnwrap(s.flatMap(\.entries).first { $0.id == "predicted-pf" })
        }
        XCTAssertEqual(try row(t(14, 5)).spoken, "Bottle, now, about 120 ml", "due: now")
        XCTAssertEqual(try row(t(14, 20)).spoken, "Bottle, overdue, was due 2:00 PM, about 120 ml")
    }

    func testActionLoggedDecisionsAreHiddenButOtherAnswersStay() {
        func dec(_ id: String, _ choice: String, _ time: Date) -> EventDTO {
            EventDTO(id: id, type: EventKind.decision, start: time, payload: ["choice": .string(choice)], updatedAt: time)
        }
        let hidden = ["putting_down", "waking_now", "feeding"], shown = ["ten_more", "let_sleep", "not_tired", "skip", "mystery"]
        let all = hidden + shown
        // by day, then at night: tonight (evening of the 10th) and yesterday (daytime of the 10th)
        let scenarios: [(now: Date, hour: Int, day: Int)] = [(t(13), 8, 11), (t(2, 14), 21, 10), (t(2, 14), 9, 10)]
        for (n, sc) in scenarios.enumerated() {
            let ev = all.enumerated().map { dec("\($1)-\(n)", $1, t(sc.hour, 10 + $0, day: sc.day)) }
            let got = Set(build(ev, now: sc.now, usePlan: false).flatMap(\.entries).filter { $0.kind == .decision }.flatMap(\.eventIDs))
            XCTAssertEqual(got, Set(shown.map { "\($0)-\(n)" }), "scenario \(n)")
        }
    }

    // MARK: The header (LUL-71)

    /// A section header's height, laid out at `width`.
    func headerHeight<T: View>(_ section: TodayTimeline.Section, width: CGFloat, size: DynamicTypeSize = .large,
                               @ViewBuilder toggle: () -> T) -> CGFloat {
        let host = UIHostingController(rootView: TimelineSectionHeader(section: section, toggle: toggle).frame(width: width)
            .environment(\.dynamicTypeSize, size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2000)).height
    }
    func earlierSection(summary: String?) -> TodayTimeline.Section {
        TodayTimeline.Section(id: .earlier, title: "Earlier today", summary: summary, entries: [])
    }

    /// The summary is always on its own line under the heading: on the 6.9" iPhone (440 pt) it used to fit on the heading's line, where it
    /// ran across the ambient sun. Same height on every width (the 17 Pro Max, the 17 Pro, the SE, the Duo in portrait, a narrow column):
    /// the heading's line, then the summary's.
    func testTheSummaryIsUnderTheHeadingAt440And402() {
        let summary = "230 ml taken · breast 16 min · 3 diapers"
        let headingOnly = headerHeight(earlierSection(summary: nil), width: 440) { EmptyView() }
        let at375 = headerHeight(earlierSection(summary: summary), width: 375) { EmptyView() }
        XCTAssertGreaterThan(headingOnly, 0)
        XCTAssertGreaterThanOrEqual(at375, headingOnly + 13, "two lines: the heading, then the summary")
        for width: CGFloat in [440, 402, 375, 669, 320] {
            let h = headerHeight(earlierSection(summary: summary), width: width) { EmptyView() }
            XCTAssertEqual(h, at375, accuracy: 0.5, "the summary under the heading at \(width) pt, not beside it")
        }
    }

    /// Coming up has no summary: its "Show all 10" toggle stays on the heading's line, even on the SE.
    func testTheComingUpToggleStaysOnTheHeadingsLine() {
        let up = TodayTimeline.Section(id: .comingUp, title: "Coming up", summary: nil, entries: [])
        let headingOnly = headerHeight(up, width: 375) { EmptyView() }
        let withToggle = headerHeight(up, width: 375) { Text("Show all 10").font(Theme.ui(15, weight: .semibold)).fixedSize() }
        XCTAssertLessThan(withToggle, headingOnly + 10, "one line: the toggle beside the heading")
        // at xxxLarge on a 320 pt column the heading shrinks a little rather than wrap
        let toggle = { Text("Show all 10").font(Theme.ui(15, weight: .semibold)).fixedSize() }
        let bigHeading = headerHeight(up, width: 320, size: .xxxLarge) { EmptyView() }
        let bigWithToggle = headerHeight(up, width: 320, size: .xxxLarge, toggle: toggle)
        XCTAssertLessThan(bigWithToggle, bigHeading + 12, "one line at xxxLarge on 320 pt")
    }

    /// The summary wraps only between its parts, except at accessibility sizes, where a part ("breast 16 min") can be wider than the line:
    /// there it breaks between words, not inside one.
    func testAtAccessibilitySizesTheSummaryCanBreakInsideAPart() {
        let s = "230 ml taken · breast 16 min · 3 diapers"
        let kept = TimelineSectionHeader<EmptyView>.summaryLine(s, accessibilitySize: false)
        XCTAssertEqual(kept, "230\u{00A0}ml\u{00A0}taken · breast\u{00A0}16\u{00A0}min · 3\u{00A0}diapers")
        XCTAssertEqual(TimelineSectionHeader<EmptyView>.summaryLine(s, accessibilitySize: true), s, "plain spaces at accessibility sizes")
    }

    /// At accessibility sizes the heading is alone on its line (the toggle in the footer) and wraps rather than being cut off.
    func testAtAccessibilitySizesALongHeadingWraps() {
        let night = TodayTimeline.Section(id: .earlier, title: "Earlier tonight", summary: nil, entries: [])
        let narrow = headerHeight(night, width: 268, size: .accessibility5) { EmptyView() }
        let wide = headerHeight(night, width: 2000, size: .accessibility5) { EmptyView() }
        XCTAssertGreaterThan(narrow, wide + 10, "two lines on 320 pt at AX5, not one cut off")
    }
}

// MARK: LUL-70 / LUL-159: the pinned Now section

extension TodayTimelineTests {
    func testNowRowAddsASeparateNowSectionAboveComingUp() throws {
        func secs(_ ev: [EventDTO], now: Date, usePlan: Bool = true) -> [TodayTimeline.Section] {
            TodayTimeline.sections(events: ev, plan: usePlan ? plan() : nil, now: now, calendar: cal, baby: baby, account: account, nowRow: true)
        }
        // awake since the nap ended at 12:38: Now section above Coming up
        let day = secs([sleep("s1", t(11, 4), t(12, 38))], now: t(13, 20))
        XCTAssertEqual(day.map(\.id.rawValue), ["now", "comingUp", "earlier"])
        let dayNow = try XCTUnwrap(day.first)
        XCTAssertEqual(dayNow.title, "Now"); XCTAssertNil(dayNow.summary)
        let awake = try XCTUnwrap(dayNow.entries.first)
        XCTAssertEqual(dayNow.entries.map(\.id), ["now"])
        XCTAssertEqual(awake.id, "now"); XCTAssertEqual(awake.kind, .now)
        XCTAssertEqual(awake.title, "Awake now"); XCTAssertEqual(awake.detail, "since 12:38 PM"); XCTAssertEqual(awake.trailing, "42m")
        XCTAssertEqual(awake.spoken, "Awake now, since 12:38 PM, 42 minutes")
        XCTAssertEqual(awake.eventIDs, ["s1"], "LUL-185: tapping Awake now opens the last sleep")
        XCTAssertEqual(awake.accessibilityHint, "Opens the last sleep to edit")
        XCTAssertFalse(awake.isFuture); XCTAssertNil(awake.role)
        if day.count >= 2 {
            XCTAssertEqual(day[1].entries.map(\.title), ["Next nap", "Bedtime"], "Coming up holds only upcoming items")
        }
        // a nap: "Napping now" in its own Now section
        let napSecs = secs([sleep("s1", t(12, 5), nil)], now: t(12, 47))
        XCTAssertEqual(napSecs.first?.id.rawValue, "now")
        let nap = try XCTUnwrap(napSecs.first?.entries.first)
        XCTAssertEqual(nap.title, "Napping now"); XCTAssertEqual(nap.detail, "since 12:05 PM"); XCTAssertEqual(nap.trailing, "42m")
        XCTAssertEqual(nap.spoken, "Napping now, since 12:05 PM, 42 minutes")
        XCTAssertEqual(napSecs.first { $0.id == .comingUp }?.entries.map(\.title), ["Next nap", "Bedtime"])
        // the night's sleep: "Asleep now" in Now; nothing before the morning so Coming up is omitted (plan().dayStart keeps Earlier today as "day")
        let nightSecs = secs([sleep("n", t(19, 10), nil)], now: t(21, 15))
        XCTAssertEqual(nightSecs.map(\.id.rawValue), ["now", "day"])
        let nightNow = try XCTUnwrap(nightSecs.first)
        XCTAssertEqual(nightNow.title, "Now")
        XCTAssertEqual(nightNow.entries.map(\.id), ["now"])
        XCTAssertEqual(nightNow.entries.first?.title, "Asleep now"); XCTAssertEqual(nightNow.entries.first?.trailing, "2h 05m")
        XCTAssertNil(nightSecs.first { $0.id == .comingUp }, "Coming up is omitted when nothing is planned")
        // free tier (no plan, no predicted feeds): Now + Earlier today, no empty Coming up
        let freeDay = secs([sleep("s1", t(11, 4), t(12, 38))], now: t(13, 20), usePlan: false)
        XCTAssertEqual(freeDay.map(\.id.rawValue), ["now", "earlier"], "free tier omits Coming up")
        // nothing says when the day began: no Now section
        XCTAssertTrue(secs([], now: t(13), usePlan: false).isEmpty)
        // not asked (the default): none, as before
        XCTAssertFalse(build([sleep("s1", t(11, 4), t(12, 38))], now: t(13, 20)).flatMap(\.entries).contains { $0.kind == .now })
    }

    /// The Now row is always shown and never counted: not in "Show all N", not hidden by the collapse.
    func testTheNowRowIsNotCountedInShowAll() {
        func entry(_ id: String, _ h: Int, _ role: ComingUp.Role?, kind: TodayTimeline.Entry.Kind = .planned) -> TodayTimeline.Entry {
            TodayTimeline.Entry(id: id, kind: kind, time: t(h), title: id, detail: "", symbol: .sleep, isFuture: kind != .now, role: role)
        }
        let all = [entry("now", 13, nil, kind: .now), entry("nap", 15, .nap), entry("nap2", 17, .nap), entry("bed", 19, .bedtime)]
        XCTAssertEqual(ComingUp.rows(all, expanded: false).map(\.id), ["now", "nap", "bed"], "pinned first, kept collapsed")
        XCTAssertEqual(ComingUp.hiddenCount(all), 1)
        XCTAssertEqual(ComingUp.toggle(all, expanded: false)?.header, "Show all 3", "the planned events only")
        XCTAssertEqual(ComingUp.toggle(all, expanded: false)?.spoken, "Show all 3 planned events")
    }
}

// MARK: LUL-159: deduplicate open sleep when the Now row is pinned

extension TodayTimelineTests {
    func testNightOpenSleepWithNowRowPinsSingleTappableRowAndHidesEmptyEarlierTonight() throws {
        let openNight = sleep("night", t(19, 27), nil, location: "crib", note: "Down smoothly", by: "m-sam")
        let onlyNight = TodayTimeline.sections(events: [openNight], plan: nil, now: t(21, 32), calendar: cal, baby: baby, account: account, nowRow: true)
        XCTAssertEqual(onlyNight.map(\.id.rawValue), ["now"], "Only the Now section shows when nothing is coming up and no other tonight events exist")
        XCTAssertEqual(onlyNight[0].title, "Now"); XCTAssertNil(onlyNight[0].summary)
        XCTAssertEqual(onlyNight[0].entries.map(\.id), ["now"])
        let pinned = try XCTUnwrap(onlyNight[0].entries.first)
        XCTAssertEqual(pinned.kind, .now)
        XCTAssertEqual(pinned.title, "Asleep now")
        XCTAssertEqual(pinned.detail, "since 7:27 PM · crib")
        XCTAssertEqual(pinned.trailing, "2h 05m")
        XCTAssertEqual(pinned.footnote, "Sam · “Down smoothly”")
        XCTAssertEqual(pinned.spokenFootnote, "Logged by Sam, note: Down smoothly")
        XCTAssertEqual(pinned.eventIDs, ["night"], "tapping Asleep now opens the open sleep editor")
        XCTAssertEqual(pinned.spoken, "Asleep now, since 7:27 PM, crib, 2 hours 5 minutes, Logged by Sam, note: Down smoothly")

        // with earlier daytime events and no other tonight events: Now + Earlier today, no empty Coming up or Earlier tonight
        let dayAndNight = Array(dayThenNight().prefix(7)) + [openNight]
        let withDay = TodayTimeline.sections(events: dayAndNight, plan: nil, now: t(21, 32), calendar: cal, baby: baby, account: account, nowRow: true)
        XCTAssertEqual(withDay.map(\.id.rawValue), ["now", "day"])
        XCTAssertEqual(withDay[0].title, "Now")
        XCTAssertEqual(withDay[1].title, "Earlier today")
        XCTAssertEqual(withDay[1].entries.map(\.id), dayIDs)
        XCTAssertEqual(withDay[1].summary, "240 ml taken · 2 diapers")
        XCTAssertFalse(withDay.flatMap(\.entries).contains { $0.id == "sleep-night" || $0.title == "Asleep" })
    }

    func testDayOpenNapWithNowRowPinsSingleTappableRowAndKeepsEarlierTodayEvents() throws {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("f1", t(10, 30)),
                  sleep("s2", t(12, 5), nil, location: "car_seat", note: "Fell asleep on the drive", by: "m-sam")]
        let s = TodayTimeline.sections(events: ev, plan: plan(), now: t(12, 47), calendar: cal, baby: baby, account: account, nowRow: true)
        XCTAssertEqual(s.map(\.id.rawValue), ["now", "comingUp", "earlier"])
        XCTAssertEqual(s[0].title, "Now"); XCTAssertNil(s[0].summary)
        XCTAssertEqual(s[0].entries.map(\.id), ["now"])
        let pinned = try XCTUnwrap(s[0].entries.first)
        XCTAssertEqual(pinned.id, "now")
        XCTAssertEqual(pinned.kind, .now)
        XCTAssertEqual(pinned.title, "Napping now")
        XCTAssertEqual(pinned.detail, "since 12:05 PM · car seat")
        XCTAssertEqual(pinned.trailing, "42m")
        XCTAssertEqual(pinned.footnote, "Sam · “Fell asleep on the drive”")
        XCTAssertEqual(pinned.spokenFootnote, "Logged by Sam, note: Fell asleep on the drive")
        XCTAssertEqual(pinned.eventIDs, ["s2"])
        XCTAssertEqual(pinned.spoken, "Napping now, since 12:05 PM, car seat, 42 minutes, Logged by Sam, note: Fell asleep on the drive")

        XCTAssertEqual(s[1].title, "Coming up")
        XCTAssertEqual(s[1].entries.map(\.title), ["Next nap", "Bedtime"], "Coming up holds only upcoming items")
        XCTAssertFalse(s[1].entries.contains { $0.kind == .now })

        XCTAssertEqual(s[2].title, "Earlier today")
        XCTAssertEqual(s[2].entries.map(\.id), ["feed-f1", "sleep-s1", "wake"], "open nap omitted; prior nap, feed and wake remain")
        XCTAssertEqual(s[2].summary, "120 ml taken")
        XCTAssertEqual(s.flatMap(\.entries).filter { $0.eventIDs.contains("s2") }.count, 1)
    }

    func testNightOpenSleepWithAnotherTonightEventKeepsEarlierTonightWithoutDuplicateSleep() throws {
        var ev = dayThenNight()
        ev[7] = sleep("night", t(19, 10), nil, location: "crib", note: "Quiet put-down", by: "m-me")
        let s = TodayTimeline.sections(events: ev, plan: nil, now: t(21), calendar: cal, baby: baby, account: account, nowRow: true)
        XCTAssertEqual(s.map(\.id.rawValue), ["now", "earlier", "day"], "no Coming up section when nothing is planned before morning")
        XCTAssertEqual(s[0].title, "Now"); XCTAssertNil(s[0].summary)
        let pinned = try XCTUnwrap(s[0].entries.first)
        XCTAssertEqual(s[0].entries.map(\.id), ["now"])
        XCTAssertEqual(pinned.title, "Asleep now")
        XCTAssertEqual(pinned.detail, "since 7:10 PM · crib")
        XCTAssertEqual(pinned.footnote, "“Quiet put-down”", "own entry shows note without caregiver name")
        XCTAssertEqual(pinned.spokenFootnote, "note: Quiet put-down")
        XCTAssertEqual(pinned.eventIDs, ["night"])
        XCTAssertEqual(pinned.spoken, "Asleep now, since 7:10 PM, crib, 1 hour 50 minutes, note: Quiet put-down")

        XCTAssertEqual(s[1].title, "Earlier tonight")
        XCTAssertEqual(s[1].entries.map(\.id), ["feed-dream"], "night feed stays; no duplicate Asleep row")
        XCTAssertEqual(s[1].summary, "120 ml taken")
        XCTAssertEqual(s[2].title, "Earlier today")
        XCTAssertEqual(s[2].entries.map(\.id), dayIDs)
        XCTAssertEqual(s[2].summary, "240 ml taken · 2 diapers")
    }

    func testAwakeNowRemainsNonTappableAndWithoutOpenSleepMetadata() throws {
        let ev = [sleep("s1", t(11, 4), t(12, 38), location: "crib", note: "Good nap", by: "m-sam")]
        let s = TodayTimeline.sections(events: ev, plan: plan(), now: t(13, 20), calendar: cal, baby: baby, account: account, nowRow: true)
        XCTAssertEqual(s.map(\.id.rawValue), ["now", "comingUp", "earlier"])
        XCTAssertEqual(s[0].title, "Now")
        let awake = try XCTUnwrap(s[0].entries.first)
        XCTAssertEqual(awake.id, "now")
        XCTAssertEqual(awake.title, "Awake now")
        XCTAssertEqual(awake.detail, "since 12:38 PM")
        XCTAssertNil(awake.footnote)
        XCTAssertNil(awake.spokenFootnote)
        XCTAssertEqual(awake.eventIDs, ["s1"], "LUL-185: Awake now opens the last sleep without carrying open-sleep metadata")
        XCTAssertEqual(awake.accessibilityHint, "Opens the last sleep to edit")
        XCTAssertEqual(awake.spoken, "Awake now, since 12:38 PM, 42 minutes")
        XCTAssertEqual(s[1].entries.map(\.title), ["Next nap", "Bedtime"])

        let finished = try XCTUnwrap(s.first { $0.id == .earlier }?.entries.first { $0.id == "sleep-s1" })
        XCTAssertEqual(finished.detail, "11:04 AM – 12:38 PM · crib")
        XCTAssertEqual(finished.footnote, "Sam · “Good nap”")

        // When awake since only comes from plan.dayStart (nothing logged), Awake now stays non-tappable.
        let planOnly = TodayTimeline.sections(events: [], plan: plan(), now: t(9, 0), calendar: cal, baby: baby, account: account, nowRow: true)
        let planOnlyAwake = try XCTUnwrap(planOnly.first { $0.id == .now }?.entries.first)
        XCTAssertTrue(planOnlyAwake.eventIDs.isEmpty, "Awake now stays non-tappable without a logged sleep or wake-up")
        XCTAssertFalse(planOnlyAwake.isTappable)
        XCTAssertNil(planOnlyAwake.accessibilityHint)
    }

    func testNowRowFalseKeepsOpenSleepInEarlier() throws {
        let openNight = sleep("night", t(19, 10), nil, location: "crib", note: "Quiet", by: "m-sam")
        let nightSections = TodayTimeline.sections(events: [openNight], plan: nil, now: t(21), calendar: cal, baby: baby, account: account, nowRow: false)
        XCTAssertEqual(nightSections.map(\.id), [.earlier])
        let nightRow = try XCTUnwrap(nightSections[0].entries.first)
        XCTAssertEqual(nightRow.id, "sleep-night")
        XCTAssertEqual(nightRow.title, "Asleep")
        XCTAssertEqual(nightRow.detail, "since 7:10 PM · crib")
        XCTAssertEqual(nightRow.eventIDs, ["night"])
        XCTAssertFalse(nightSections.flatMap(\.entries).contains { $0.kind == .now })

        let openNap = sleep("nap", t(12, 5), nil, location: "crib")
        let daySections = TodayTimeline.sections(events: [openNap], plan: plan(), now: t(12, 47), calendar: cal, baby: baby, account: account, nowRow: false)
        XCTAssertFalse(daySections.flatMap(\.entries).contains { $0.kind == .now })
        XCTAssertTrue(daySections.first { $0.id == .earlier }?.entries.contains { $0.id == "sleep-nap" && $0.title == "Asleep" } == true)
    }

    func testNowEntryThreeArgSignatureRemainsBackwardsCompatibleAndCarriesOpenSleepDetails() throws {
        let openNight = sleep("night", t(19, 27), nil, location: "crib", note: "Settled fast")
        let h = HomeModel.make(events: [openNight], plan: nil, now: t(21, 32), calendar: cal)
        let entry = try XCTUnwrap(TodayTimeline.nowEntry(home: h, now: t(21, 32), calendar: cal))
        XCTAssertEqual(entry.eventIDs, ["night"])
        XCTAssertEqual(entry.detail, "since 7:27 PM · crib")
        XCTAssertEqual(entry.footnote, "“Settled fast”")
        XCTAssertEqual(entry.spokenFootnote, "note: Settled fast")
        XCTAssertEqual(entry.spoken, "Asleep now, since 7:27 PM, crib, 2 hours 5 minutes, note: Settled fast")
    }

    func testComingUpCollapseAndToggleStillExcludeTappableNowRow() throws {
        let nap2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 50), likely: t(14, 55), latest: t(15, 10),
                           gradient: Gradient(idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let nap3 = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(17, 10), likely: t(17, 15), latest: t(17, 30),
                           gradient: Gradient(idealDown: t(17, 15), shouldWakeBy: t(17, 50)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))
        let multiNapPlan = PlanDTO(rows: [nap2, nap3, bed], dayStart: t(7, 5), createdAt: t(7))
        let openNap = sleep("s2", t(12, 5), nil, location: "crib")

        let sections = TodayTimeline.sections(events: [openNap], plan: multiNapPlan, now: t(12, 47), calendar: cal, baby: baby, account: account, nowRow: true)
        XCTAssertEqual(sections.map(\.id.rawValue), ["now", "comingUp", "earlier"])
        let pinnedNow = try XCTUnwrap(sections[0].entries.first)
        XCTAssertEqual(pinnedNow.id, "now")
        XCTAssertEqual(pinnedNow.eventIDs, ["s2"], "pinned Now row is tappable")

        let up = sections[1].entries
        XCTAssertEqual(up.map(\.id), ["plan-n2", "plan-n3", "plan-bed"], "Coming up holds strictly upcoming rows")
        XCTAssertEqual(ComingUp.rows(up, expanded: false).map(\.id), ["plan-n2", "plan-bed"])
        XCTAssertEqual(ComingUp.hiddenCount(up), 1)
        XCTAssertEqual(ComingUp.toggle(up, expanded: false)?.header, "Show all 3")
        XCTAssertEqual(ComingUp.toggle(up, expanded: false)?.footer, "1 more planned")
        XCTAssertEqual(ComingUp.toggle(up, expanded: false)?.spoken, "Show all 3 planned events")

        // defensive: ComingUp still ignores a tappable .now row if passed directly
        let combined = [pinnedNow] + up
        XCTAssertEqual(ComingUp.rows(combined, expanded: false).map(\.id), ["now", "plan-n2", "plan-bed"])
        XCTAssertEqual(ComingUp.hiddenCount(combined), 1)
        XCTAssertEqual(ComingUp.toggle(combined, expanded: false)?.header, "Show all 3")
    }

    /// Rendered-string parity for the evening timeline fixture (21:00 and 02:14): Now section ("Asleep now, since ..."),
    /// "Earlier tonight", then "Earlier today" (before midnight) / "Yesterday" (after midnight) with exact milk/breast/diaper summary
    /// and zero Coming up or planned rows.
    func testAtNightEveningFixtureShowsNowEarlierTonightAndDaySummaryWithNoPlannedRows() throws {
        let dayEvents: [EventDTO] = [
            sleep("wake-night", t(19, 30, day: 10), t(7, 0, day: 11)),
            bottle("b1", t(8, 0, day: 11), ml: 120),
            bottle("b2", t(12, 30, day: 11), ml: 90),
            EventDTO(id: "bf1", type: EventKind.breast, start: t(15, 0, day: 11), end: t(15, 15, day: 11),
                     payload: ["sides": .array([.string("left")])]),
            diaper("d1", t(9, 0, day: 11)),
            diaper("d2", t(14, 0, day: 11)),
            sleep("tonight", t(19, 30, day: 11), nil, location: "crib"),
            diaper("d3", t(19, 40, day: 11)),
        ]
        for (now, dayTitle) in [(t(21, 0, day: 11), "Earlier today"), (t(2, 14, day: 12), "Yesterday")] {
            let s = TodayTimeline.sections(events: dayEvents, plan: nil, now: now, calendar: cal, baby: baby, account: account, nowRow: true)
            XCTAssertEqual(s.map(\.id), [.now, .earlier, .day], "Now, Earlier tonight, then the day")
            XCTAssertEqual(s.map(\.title), ["Now", "Earlier tonight", dayTitle])
            let nowEntry = try XCTUnwrap(s[0].entries.first)
            let spoken = try XCTUnwrap(nowEntry.spoken)
            XCTAssertTrue(spoken.hasPrefix("Asleep now, since "), spoken)
            XCTAssertEqual(s[2].summary, "210 ml taken · breast 15 min · 2 diapers")
            XCTAssertFalse(s.contains { $0.id == .comingUp }, "no Coming up section when nothing is planned before morning")
            let planned = s.flatMap(\.entries).filter { $0.id.hasPrefix("plan-") || $0.id.hasPrefix("predicted-") }
            XCTAssertTrue(planned.isEmpty, "nothing planned before the morning")
        }
    }
}

// MARK: LUL-133: regular-width Now row omits live duration

extension TodayTimelineTests {
    func testShowsNowDurationOnlyOnCompactLayoutMode() {
        XCTAssertTrue(TodayTimeline.showsNowDuration(for: .compact), "compact width (iPhone, folded Duo) keeps live duration in the Now row")
        XCTAssertFalse(TodayTimeline.showsNowDuration(for: .rail), "rail width (iPad portrait, Duo unfolded) omits duplicate live duration")
        XCTAssertFalse(TodayTimeline.showsNowDuration(for: .wide), "wide width (iPad landscape) omits duplicate live duration")
    }

    func testRegularWidthNowRowOmitsDurationAndVoiceOverDurationAcrossAllPhases() throws {
        // 1. Awake during the day (since 7:43 AM, now 9:22 AM = 1h 39m)
        let awakePlan = PlanDTO(rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))],
                                dayStart: t(7, 43), createdAt: t(7, 43))
        let awakeNow = t(9, 22)
        let awakeHome = HomeModel.make(events: [], plan: awakePlan, now: awakeNow, calendar: cal)
        let awakeSections = TodayTimeline.sections(events: [], plan: awakePlan, now: awakeNow, calendar: cal, baby: baby,
                                                   account: account, home: awakeHome, nowRow: true, showNowDuration: false)
        let awakeRow = try XCTUnwrap(awakeSections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(awakeRow.title, "Awake now")
        XCTAssertEqual(awakeRow.detail, "since 7:43 AM")
        XCTAssertNil(awakeRow.trailing, "regular width omits live duration from the Now row")
        XCTAssertNil(awakeRow.footnote)
        XCTAssertTrue(awakeRow.eventIDs.isEmpty, "Awake now remains non-tappable")
        XCTAssertEqual(awakeRow.spoken, "Awake now, since 7:43 AM", "VoiceOver omits live duration on regular width")
        // Ring pill keeps the single live timer on screen
        let awakePill = try XCTUnwrap(RingCentre.elapsedPill(home: awakeHome, now: awakeNow))
        XCTAssertEqual(awakePill.text, "☀ Awake 1h 39m")
        XCTAssertEqual(awakePill.spoken, "Awake for 1 hour 39 minutes")

        // 2. Asleep at night with location + caregiver + note (since 7:27 PM, now 9:32 PM = 2h 05m)
        let openNight = sleep("night", t(19, 27), nil, location: "crib", note: "Down smoothly", by: "m-sam")
        let nightNow = t(21, 32)
        let nightHome = HomeModel.make(events: [openNight], plan: nil, now: nightNow, calendar: cal)
        let nightSections = TodayTimeline.sections(events: [openNight], plan: nil, now: nightNow, calendar: cal, baby: baby,
                                                   account: account, home: nightHome, nowRow: true, showNowDuration: false)
        let nightRow = try XCTUnwrap(nightSections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(nightRow.title, "Asleep now")
        XCTAssertEqual(nightRow.detail, "since 7:27 PM · crib")
        XCTAssertNil(nightRow.trailing, "regular width omits live duration while asleep at night")
        XCTAssertEqual(nightRow.footnote, "Sam · “Down smoothly”")
        XCTAssertEqual(nightRow.spokenFootnote, "Logged by Sam, note: Down smoothly")
        XCTAssertEqual(nightRow.eventIDs, ["night"], "tap-to-edit preserved on regular width")
        XCTAssertEqual(nightRow.spoken, "Asleep now, since 7:27 PM, crib, Logged by Sam, note: Down smoothly")
        let nightPill = try XCTUnwrap(RingCentre.elapsedPill(home: nightHome, now: nightNow))
        XCTAssertEqual(nightPill.text, "☾ Asleep 2h 05m")
        XCTAssertEqual(nightPill.spoken, "Asleep for 2 hours 5 minutes")

        // 3. Daytime nap with location (since 1:05 PM, now 1:47 PM = 42m)
        let openNap = sleep("nap", t(13, 5), nil, location: "crib")
        let napNow = t(13, 47)
        let napHome = HomeModel.make(events: [openNap], plan: plan(), now: napNow, calendar: cal)
        let napEntry = try XCTUnwrap(TodayTimeline.nowEntry(home: napHome, now: napNow, calendar: cal, account: account, showDuration: false))
        XCTAssertEqual(napEntry.title, "Napping now")
        XCTAssertEqual(napEntry.detail, "since 1:05 PM · crib")
        XCTAssertNil(napEntry.trailing, "regular width omits live duration during daytime nap")
        XCTAssertEqual(napEntry.eventIDs, ["nap"], "tap-to-edit preserved for daytime nap")
        XCTAssertEqual(napEntry.spoken, "Napping now, since 1:05 PM, crib")
        let napPill = try XCTUnwrap(RingCentre.elapsedPill(home: napHome, now: napNow))
        XCTAssertEqual(napPill.text, "☾ Asleep 42m")
    }

    func testCompactWidthNowRowKeepsDurationAndVoiceOverDuration() throws {
        // Awake (since 7:43 AM, now 9:22 AM = 1h 39m)
        let awakePlan = PlanDTO(rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))],
                                dayStart: t(7, 43), createdAt: t(7, 43))
        let awakeSections = TodayTimeline.sections(events: [], plan: awakePlan, now: t(9, 22), calendar: cal, baby: baby,
                                                   account: account, nowRow: true, showNowDuration: true)
        let awakeRow = try XCTUnwrap(awakeSections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(awakeRow.title, "Awake now")
        XCTAssertEqual(awakeRow.detail, "since 7:43 AM")
        XCTAssertEqual(awakeRow.trailing, "1h 39m", "compact width keeps live duration")
        XCTAssertEqual(awakeRow.spoken, "Awake now, since 7:43 AM, 1 hour 39 minutes")

        // Asleep at night with location + note
        let openNight = sleep("night", t(19, 27), nil, location: "crib", note: "Down smoothly", by: "m-sam")
        let nightSections = TodayTimeline.sections(events: [openNight], plan: nil, now: t(21, 32), calendar: cal, baby: baby,
                                                   account: account, nowRow: true, showNowDuration: true)
        let nightRow = try XCTUnwrap(nightSections.first { $0.id == .now }?.entries.first)
        XCTAssertEqual(nightRow.trailing, "2h 05m")
        XCTAssertEqual(nightRow.spoken, "Asleep now, since 7:27 PM, crib, 2 hours 5 minutes, Logged by Sam, note: Down smoothly")

        // Daytime nap
        let openNap = sleep("nap", t(13, 5), nil, location: "crib")
        let napHome = HomeModel.make(events: [openNap], plan: plan(), now: t(13, 47), calendar: cal)
        let napRow = try XCTUnwrap(TodayTimeline.nowEntry(home: napHome, now: t(13, 47), calendar: cal, account: account, showDuration: true))
        XCTAssertEqual(napRow.trailing, "42m")
        XCTAssertEqual(napRow.spoken, "Napping now, since 1:05 PM, crib, 42 minutes")
    }

    func testTodayTimelineViewUsesLayoutModeForNowDuration() throws {
        var root = URL(fileURLWithPath: #filePath)
        root.deleteLastPathComponent(); root.deleteLastPathComponent()
        let src = try String(contentsOfFile: root.path + "/Lull/Home/TodayTimeline.swift", encoding: .utf8)
        let start = try XCTUnwrap(src.range(of: "struct TodayTimelineView: View"))
        let viewSrc = String(src[start.lowerBound...])
        XCTAssertTrue(viewSrc.contains("@Environment(\\.layoutMode)"), "TodayTimelineView must read layoutMode from the environment")
        XCTAssertTrue(viewSrc.contains("showNowDuration: TodayTimeline.showsNowDuration(for:"),
                      "TodayTimelineView must forward TodayTimeline.showsNowDuration(for:) into TodayTimeline.sections")
    }
}
