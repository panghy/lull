import XCTest
import SwiftData
@testable import Lull

/// Home's own decision cards at the ideal time: put down from the row's ideal put-down time while awake, wake from the ideal wake time while
/// a nap runs. Answers are decision events (`<row id>:ideal_down` / `:ideal_wake`); a server decision wins; a logged sleep or wake closes them.
@MainActor final class IdealTimeCardsTests: XCTestCase {
    let cal = Calendar.current
    var day: Date!
    let theo = BabyRef(name: "Theo", pronoun: .he)

    override func setUp() async throws {
        day = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 0, minute: 0))!
    }
    func at(_ h: Int, _ m: Int) -> Date { day.addingTimeInterval(Double(h * 3600 + m * 60)) }

    /// A nap: cue 13:55, ideal down 14:10, down by 14:35, can wake 15:00, should wake by 15:55 (a 1 h 45 nap).
    func nap(_ id: String = "nap-3", kind: String = PlanKind.nap, sleepEventId: String? = nil) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: at(14, 0), likely: at(14, 20), latest: at(14, 40), hardLimit: at(14, 35), why: nil,
                gradient: Gradient(cueFrom: at(13, 55), idealDown: at(14, 10), mustDownBy: at(14, 35), canWakeFrom: at(15, 0),
                                   shouldWakeBy: at(15, 55), mustWakeBy: at(16, 10)),
                sleepEventId: sleepEventId)
    }
    func sleep(_ start: Date, end: Date? = nil, id: String = "s1") -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: start, end: end) }
    func answer(_ choice: String, _ prompt: String, at t: Date, sleepId: String? = nil) -> EventDTO {
        var p: [String: JSONValue] = ["choice": .string(choice), "promptId": .string(prompt)]
        if let sleepId { p["sleepId"] = .string(sleepId) }
        return EventDTO(type: EventKind.decision, start: t, payload: p)
    }
    func card(_ rows: [PlanRow], open: EventDTO? = nil, events: [EventDTO] = [], now: Date, baby: BabyRef? = nil) -> DecisionDTO? {
        IdealTimeCards.card(rows: rows, openSleep: open, events: events + [open].compactMap { $0 }, now: now, baby: baby ?? theo)
    }

    // MARK: put down

    func testThePutDownCardShowsFromTheIdealTimeWhileAwake() throws {
        XCTAssertNil(card([nap()], now: at(14, 9)), "not before the ideal put-down time")
        let c = try XCTUnwrap(card([nap()], now: at(14, 10)))
        XCTAssertEqual(c.id, "nap-3:ideal_down")
        XCTAssertEqual(c.text, "Time for Theo's nap")
        XCTAssertEqual(c.actions.map(\.choice), ["putting_down", "ten_more", "skip"], "Skip is the server's skip: it silences the put-down push")
        XCTAssertEqual(c.actions.map(\.label), ["Putting down", "10 more minutes", "Skip"])
        XCTAssertNil(c.deadline)
        XCTAssertNotNil(card([nap()], now: at(15, 0)), "still there past the down-by time, until a sleep is logged")
        XCTAssertNil(card([nap()], now: at(15, 41)), "an old row (90 min past its ideal time) asks nothing")
    }

    func testBedtimeAndNoName() throws {
        XCTAssertEqual(card([nap("bed", kind: PlanKind.bedtime)], now: at(14, 15))?.text, "Bedtime for Theo")
        XCTAssertEqual(card([nap()], now: at(14, 15), baby: BabyRef(name: nil, pronoun: .she))?.text, "Time for her nap")
        XCTAssertEqual(card([nap("bed", kind: PlanKind.bedtime)], now: at(14, 15), baby: BabyRef(name: nil, pronoun: .he))?.text, "Bedtime for him")
    }

    func testASleepSinceTheCueClosesThePutDownCard() {
        XCTAssertNil(card([nap()], open: sleep(at(14, 5)), now: at(14, 15)), "asleep: no put-down card")
        XCTAssertNil(card([nap()], events: [sleep(at(14, 0), end: at(14, 12))], now: at(14, 15)), "a sleep since the cue (even a short one)")
        XCTAssertNotNil(card([nap()], events: [sleep(at(11, 0), end: at(12, 0))], now: at(14, 15)), "an earlier nap does not count")
        XCTAssertNil(card([nap(sleepEventId: "s9")], now: at(14, 15)), "a row the planner already matched to a sleep")
    }

    func testTenMoreHidesItForTenMinutes() {
        let ten = answer("ten_more", "nap-3:ideal_down", at: at(14, 12))
        XCTAssertNil(card([nap()], events: [ten], now: at(14, 15)))
        XCTAssertNil(card([nap()], events: [ten], now: at(14, 21)))
        XCTAssertEqual(card([nap()], events: [ten], now: at(14, 22))?.id, "nap-3:ideal_down", "back after 10 minutes")
    }

    func testSkipClosesItForThatRow() {
        // the card's Skip goes on the server's own prompt (must_down_by), so the server silences the put-down push too
        let open = card([nap()], events: [], now: at(14, 15))
        XCTAssertEqual(open?.actions.first { $0.choice == "skip" }?.label, "Skip")
        let skip = answer("skip", "nap-3:must_down_by", at: at(14, 12))
        XCTAssertNil(card([nap()], events: [skip], now: at(14, 40)))
        XCTAssertTrue([skip].filter { $0.type == EventKind.sleep }.isEmpty, "Skip logs no sleep")
        XCTAssertEqual(card([nap(), nap("nap-4")], events: [skip], now: at(14, 40))?.id, "nap-4:ideal_down", "another row is asked on its own")
    }

    func testAnAnswerToTheServersPromptForTheRowCounts() {
        XCTAssertNil(card([nap()], events: [answer("not_tired", "nap-3:must_down_by", at: at(14, 36))], now: at(14, 40)))
        XCTAssertNil(card([nap()], events: [answer("ten_more", "nap-3:must_down_by", at: at(14, 36))], now: at(14, 40)), "its 10 more too")
    }

    func testAnAnswerBeforeTheCueIsAnOlderRowWithTheSameId() {
        // the server reuses row ids ("nap-3" each day): yesterday's Skip is not this one's
        let old = answer("not_tired", "nap-3:ideal_down", at: at(14, 12).addingTimeInterval(-86400))
        XCTAssertNotNil(card([nap()], events: [old], now: at(14, 15)))
    }

    // MARK: wake

    func testTheWakeCardShowsFromTheIdealWakeWhileTheNapRuns() throws {
        let s = sleep(at(14, 0))
        // planned length 1 h 45 (should wake by - ideal down): 14:00 + 1:45 = 15:45, before 15:55
        XCTAssertNil(card([nap(sleepEventId: "s1")], open: s, now: at(15, 44)))
        let c = try XCTUnwrap(card([nap(sleepEventId: "s1")], open: s, now: at(15, 45)))
        XCTAssertEqual(c.id, "nap-3:ideal_wake")
        XCTAssertEqual(c.text, "Time to wake Theo")
        XCTAssertEqual(c.actions.map(\.choice), ["waking_now", "ten_more", "let_sleep"])
        XCTAssertEqual(c.actions.map(\.label), ["Wake now", "10 more minutes", "Let him sleep"])
    }

    func testTheIdealWakeIsNeverLaterThanShouldWakeBy() {
        let late = sleep(at(14, 30))   // 14:30 + 1:45 = 16:15, capped at 15:55
        XCTAssertNil(card([nap()], open: late, now: at(15, 54)))
        XCTAssertEqual(card([nap()], open: late, now: at(15, 55))?.id, "nap-3:ideal_wake", "matched by the clock without a sleep id too")
    }

    func testWakeTenMoreAndLetSleep() {
        let s = sleep(at(14, 0))
        let ten = answer("ten_more", "nap-3:ideal_wake", at: at(15, 46))
        XCTAssertNil(card([nap()], open: s, events: [ten], now: at(15, 50)))
        XCTAssertNotNil(card([nap()], open: s, events: [ten], now: at(15, 56)))
        XCTAssertNil(card([nap()], open: s, events: [answer("let_sleep", "nap-3:ideal_wake", at: at(15, 46))], now: at(16, 30)), "closed for the nap")
        XCTAssertNil(card([nap()], open: s, events: [answer("let_sleep", "nap-3:should_wake_by", at: at(15, 56), sleepId: "s1")], now: at(16, 0)),
                     "the server's prompt for this nap answered")
    }

    func testAWakeClosesTheWakeCardAndANightSleepHasNone() {
        XCTAssertNil(card([nap()], events: [sleep(at(14, 0), end: at(15, 50))], now: at(15, 50)), "awake: no wake card (and no put-down: a sleep since the cue)")
        XCTAssertNil(card([nap("bed", kind: PlanKind.bedtime)], open: sleep(at(14, 0)), now: at(16, 30)), "a bedtime sleep is not woken")
    }

    // MARK: dream feed

    /// The dream feed: 22:00 – 23:00, likely 22:30; due from 22:30, overdue from 22:45, on the ring until 23:30 (`feedEnd`: an hour after it
    /// was due, LUL-64).
    func dreamRow() -> PlanRow {
        var r = PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: at(22, 0), likely: at(22, 30), latest: at(23, 0))
        r.method = "bottle"
        return r
    }
    func bed() -> PlanRow {
        PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: at(18, 45), likely: at(19, 0), latest: at(19, 20))
    }
    /// Asleep for the night since 19:05 (or awake from `wokeAt`, a night waking).
    func nightEvents(wokeAt: Date? = nil) -> [EventDTO] { [sleep(at(19, 5), end: wokeAt, id: "n1")] }
    func dreamCard(events extra: [EventDTO] = [], wokeAt: Date? = nil, now: Date, isNight: Bool = true, overdueWake: Bool = false,
                   baby: BabyRef? = nil) -> DecisionDTO? {
        let ev = nightEvents(wokeAt: wokeAt) + extra
        let plan = PlanDTO(rows: [bed(), dreamRow()], createdAt: at(19, 0))
        let home = HomeModel.make(events: ev, plan: plan, now: now, calendar: cal)
        let feeds = FeedPrediction.list(plan: plan, events: ev, home: home, now: now)
        return IdealTimeCards.card(rows: plan.rows, openSleep: home.openSleep, events: ev, now: now, baby: baby ?? theo,
                                   feeds: feeds, isNight: isNight, overdueWake: overdueWake)
    }

    func testTheDreamFeedCardShowsFromItsLikelyTimeUntilTheEndOfItsOverdueWindow() throws {
        XCTAssertNil(dreamCard(now: at(22, 29)), "before its time: the ring counts down")
        let c = try XCTUnwrap(dreamCard(now: at(22, 30)), "Dream feed now")
        XCTAssertEqual(c.id, "df:ideal_dream_feed")
        XCTAssertEqual(c.text, "Time for Theo's dream feed")
        XCTAssertEqual(c.actions.map(\.choice), ["feeding", "skip"])
        XCTAssertEqual(c.actions.map(\.label), ["Feeding", "Skip"])
        XCTAssertNil(c.deadline, "it goes with the window, not a deadline")
        XCTAssertEqual(DecisionBanner.topic(c), .feed, "the bottle glyph")
        XCTAssertEqual(dreamCard(now: at(23, 5))?.id, "df:ideal_dream_feed", "Dream feed overdue: the card stays")
        XCTAssertEqual(dreamCard(now: at(23, 29))?.id, "df:ideal_dream_feed", "a minute before the end of its window")
        XCTAssertNil(dreamCard(now: at(23, 30)), "past its window: gone with the ring's Dream feed overdue")
        XCTAssertEqual(dreamCard(now: at(22, 30), baby: BabyRef(name: nil, pronoun: .she))?.text, "Time for her dream feed")
    }

    /// LUL-64: the card goes an hour after the dream feed's time, as the server's `show_decision` deadline, even with `latest` later.
    func testTheDreamFeedCardEndsAnHourAfterItsTime() {
        XCTAssertEqual(dreamCard(now: at(23, 0))?.id, "df:ideal_dream_feed", "likely + 30 min")
        XCTAssertNil(dreamCard(now: at(23, 30)), "likely + 60 min: gone (it was 01:00)")
    }

    func testTheDreamFeedCardNeedsTheNightAndNoMustWake() {
        XCTAssertNil(dreamCard(now: at(23, 5), isNight: false), "the day: never")
        XCTAssertNil(dreamCard(now: at(23, 5), overdueWake: true), "never over Must wake")
    }

    func testTheDreamFeedCardStaysThroughANightWaking() {
        XCTAssertEqual(dreamCard(wokeAt: at(22, 20), now: at(22, 35))?.id, "df:ideal_dream_feed", "awake in the night: still Feeding or Skip")
    }

    func testAFeedOrAnAnswerClosesTheDreamFeedCard() {
        let bottle = EventDTO(id: "b", type: EventKind.bottle, start: at(22, 40), end: at(22, 40), payload: ["takenMl": 120])
        XCTAssertNil(dreamCard(events: [bottle], now: at(22, 45)), "fed")
        XCTAssertNil(dreamCard(events: [answer("skip", "df:dream_feed", at: at(22, 35))], now: at(22, 45)), "skipped")
        XCTAssertNil(dreamCard(events: [answer("feeding", "df:dream_feed", at: at(22, 35))], now: at(22, 45)),
                     "Feeding on another phone, before its feed arrives")
        XCTAssertEqual(dreamCard(events: [answer("skip", "df:dream_feed", at: at(22, 35) - 86400)], now: at(22, 45))?.id, "df:ideal_dream_feed",
                       "last night's skip is not this one")
    }

    func testTheDreamFeedCardsAnswersGoOnTheServersPrompt() {
        XCTAssertTrue(IdealTimeCards.isLocal("df:ideal_dream_feed"))
        for choice in ["feeding", "skip"] {
            let c = IdealTimeCards.answerContext(cardID: "df:ideal_dream_feed", choice: choice, openSleepID: "N1")
            XCTAssertEqual(c.promptId, "df:dream_feed"); XCTAssertNil(c.sleepId); XCTAssertEqual(c.category, NudgeCategory.dreamFeed)
        }
        let skip = IdealTimeCards.answerContext(cardID: "nap-3:ideal_down", choice: "skip", openSleepID: nil)
        XCTAssertEqual(skip.promptId, "nap-3:must_down_by"); XCTAssertNil(skip.category)
        let let_ = IdealTimeCards.answerContext(cardID: "nap-3:ideal_wake", choice: "let_sleep", openSleepID: "S1")
        XCTAssertEqual(let_.promptId, "nap-3:should_wake_by"); XCTAssertEqual(let_.sleepId, "s1"); XCTAssertNil(let_.category)
    }

    // MARK: the banner

    func testTheBannersShortWordsAndIcons() throws {
        let ten = DecisionAction(id: "t", label: "10 more minutes", choice: "ten_more")
        XCTAssertEqual(DecisionBanner.label(ten), "10 more min", "short on Home")
        // Voice Control: what is shown and what VoiceOver reads both work ("10 more min", "10 more minutes")
        XCTAssertEqual(DecisionBanner.inputLabels(ten), ["10 more min", "10 more minutes"])
        XCTAssertEqual(DecisionBanner.inputLabels(DecisionAction(id: "w", label: "Wake now", choice: "waking_now")), ["Wake now"])
        XCTAssertEqual(DecisionBanner.label(DecisionAction(id: "w", label: "Wake now", choice: "waking_now")), "Wake now")
        XCTAssertEqual(DecisionBanner.topic(try XCTUnwrap(card([nap()], now: at(14, 15)))), .putDown)
        XCTAssertEqual(DecisionBanner.topic(try XCTUnwrap(card([nap()], open: sleep(at(14, 0)), now: at(15, 50)))), .wake)
        XCTAssertEqual(DecisionBanner.topic(DecisionDTO(id: "r1:dream_feed", text: "", actions: [], deadline: nil)), .feed)
        XCTAssertEqual(DecisionBanner.topic(DecisionDTO(id: "d1", text: "", actions: [ten], deadline: nil)), .other)
    }

    // MARK: in the store

    var clockNow: Date!
    var containers: [ModelContainer] = []
    func makeStore() throws -> AppStore {
        let mock = MockAPIClient(clock: { self.clockNow }, decision: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        s.setPlanForTesting(PlanDTO(rows: [nap()], createdAt: at(13, 0)))
        return s
    }
    func decisions(_ s: AppStore) -> [EventDTO] { s.events.filter { $0.type == EventKind.decision } }

    func testAServerDecisionWinsOverTheLocalCard() throws {
        clockNow = at(14, 15)
        let s = try makeStore()
        XCTAssertEqual(s.homeDecision(now: clockNow)?.id, "nap-3:ideal_down")
        s.setDecisionForTesting(DecisionDTO(id: "nap-3:must_down_by", text: "Nap is overdue. Put Theo down by 2:35.", actions: [], deadline: nil))
        let shown = try XCTUnwrap(s.homeDecision(now: clockNow))
        XCTAssertEqual(shown.id, "nap-3:must_down_by", "one card: the server's")
        XCTAssertTrue(shown.text.contains("overdue"), "the server's rendered words win: \(shown.text)")
    }

    func testLocalAnswersAreDecisionEventsWithTheIdealPromptAndNoSleepId() throws {
        clockNow = at(14, 15)
        let s = try makeStore()
        let d = try XCTUnwrap(s.homeDecision(now: clockNow))
        XCTAssertNil(s.choose(try XCTUnwrap(d.actions.first { $0.choice == "ten_more" }), in: d))
        let e = try XCTUnwrap(decisions(s).last)
        XCTAssertEqual(e.text("promptId"), "nap-3:ideal_down")
        XCTAssertEqual(e.text("question"), d.text, "the words on the card")
        XCTAssertEqual(e.text("answer"), "10 more minutes")
        XCTAssertNil(s.homeDecision(now: clockNow), "hidden for 10 minutes")
        clockNow = at(14, 26)
        XCTAssertEqual(s.homeDecision(now: clockNow)?.id, "nap-3:ideal_down", "and back")

        // the wake card's Let him sleep answers the server's should-wake prompt for this nap (it silences that push)
        let open = s.log(EventKind.sleep, start: at(14, 30))
        s.setPlanForTesting(PlanDTO(rows: [nap(sleepEventId: open.id)], createdAt: at(14, 31)))
        clockNow = at(15, 56)
        let w = try XCTUnwrap(s.homeDecision(now: clockNow))
        XCTAssertEqual(w.id, "nap-3:ideal_wake")
        s.choose(try XCTUnwrap(w.actions.first { $0.choice == "let_sleep" }), in: w)
        let l = try XCTUnwrap(decisions(s).last)
        XCTAssertEqual(l.text("promptId"), "nap-3:should_wake_by")
        XCTAssertEqual(l.text("sleepId"), open.id.lowercased())
        XCTAssertNil(s.homeDecision(now: clockNow.addingTimeInterval(3600)), "Let him sleep: closed for the nap")
        XCTAssertEqual(s.home.phase, .asleep, "and nothing else logged")
    }

    /// Skip and Let him sleep answer the server's own prompts, so the server silences the pushes for that row (must_put_down,
    /// should_wake; the hard must-wake reminder stays); 10 more and Putting down stay on Home's ideal prompts and name no sleep, so a
    /// 10-minute snooze here is independent of the push snoozes.
    func testSkipAndLetSleepAnswerTheServersPromptsAndSilenceItsPushes() throws {
        clockNow = at(14, 15)
        let s = try makeStore()
        let d = try XCTUnwrap(s.homeDecision(now: clockNow))
        XCTAssertNil(s.choose(try XCTUnwrap(d.actions.first { $0.choice == "skip" }), in: d))
        let skip = try XCTUnwrap(decisions(s).last)
        XCTAssertEqual(skip.text("choice"), "skip")
        XCTAssertEqual(skip.text("promptId"), "nap-3:must_down_by")
        XCTAssertNil(skip.text("sleepId"))
        XCTAssertNil(s.homeDecision(now: at(15, 0)), "Skip: closed for the row")

        let open = s.log(EventKind.sleep, start: at(15, 1))
        s.setPlanForTesting(PlanDTO(rows: [nap(sleepEventId: open.id)], createdAt: at(15, 2)))
        clockNow = at(16, 0)
        let w = try XCTUnwrap(s.homeDecision(now: clockNow))
        XCTAssertNil(s.choose(try XCTUnwrap(w.actions.first { $0.choice == "ten_more" }), in: w))
        let ten = try XCTUnwrap(decisions(s).last)
        XCTAssertEqual(ten.text("promptId"), "nap-3:ideal_wake", "10 more stays on Home's own prompt")
        XCTAssertNil(ten.text("sleepId"), "and names no sleep")
        clockNow = at(16, 11)
        let w2 = try XCTUnwrap(s.homeDecision(now: clockNow))
        s.choose(try XCTUnwrap(w2.actions.first { $0.choice == "let_sleep" }), in: w2)
        let let_ = try XCTUnwrap(decisions(s).last)
        XCTAssertEqual(let_.text("choice"), "let_sleep")
        XCTAssertEqual(let_.text("promptId"), "nap-3:should_wake_by")
        XCTAssertEqual(let_.text("sleepId"), open.id.lowercased(), "names the nap, so the server cancels its wake snoozes")
        XCTAssertEqual(s.home.phase, .asleep, "and nothing else logged")
    }

    func testPuttingDownOpensTheSleepCardAndLogsOnConfirm() throws {
        clockNow = at(14, 15)
        let s = try makeStore()
        let d = try XCTUnwrap(s.homeDecision(now: clockNow))
        XCTAssertEqual(s.choose(try XCTUnwrap(d.actions.first), in: d), .asleep, "the log card, to adjust the time")
        XCTAssertTrue(decisions(s).isEmpty, "nothing logged yet")
        s.confirm(SleepConfirm.asleep(now: at(14, 12), location: "crib"))
        XCTAssertEqual(decisions(s).last?.text("promptId"), "nap-3:ideal_down")
        XCTAssertNil(s.homeDecision(now: clockNow), "asleep: the card is gone")
    }

    func testWakeNowOpensTheWakeCard() throws {
        clockNow = at(14, 0)
        let s = try makeStore()
        let open = s.log(EventKind.sleep, start: at(14, 0))
        s.setPlanForTesting(PlanDTO(rows: [nap(sleepEventId: open.id)], createdAt: at(14, 1)))
        clockNow = at(15, 50)
        let w = try XCTUnwrap(s.homeDecision(now: clockNow))
        guard case .awake? = s.choose(try XCTUnwrap(w.actions.first), in: w) else { return XCTFail("expected the wake card") }
        XCTAssertTrue(decisions(s).isEmpty)
    }

    func testTenMoreOnAServerDecisionBringsItBackAfterTenMinutes() throws {
        clockNow = at(14, 40)
        let s = try makeStore()
        let server = DecisionDTO(id: "nap-3:must_down_by", text: "Put Theo down now.",
                                 actions: [DecisionAction(id: "a", label: "Putting down", choice: "putting_down"),
                                           DecisionAction(id: "b", label: "10 more min", choice: "ten_more")], deadline: nil)
        s.setDecisionForTesting(server)
        XCTAssertNil(s.choose(server.actions[1], in: server))
        XCTAssertEqual(decisions(s).last?.text("promptId"), "nap-3:must_down_by")
        XCTAssertNil(s.homeDecision(now: clockNow), "neither the server's card nor the local one for the row")
        clockNow = at(14, 51)
        XCTAssertEqual(s.homeDecision(now: clockNow)?.id, "nap-3:must_down_by", "the server's card again after 10 minutes")
    }
}
