import XCTest
@testable import Lull

/// The 1.0.2 App Store screenshot demo: the authored before/after re-plan decodes as the planner's real `PlanUpdate`, its time math
/// agrees with every screenshot at the fixed 3:30 PM clock, and the mock serves the authored text unchanged.
@MainActor final class ScreenshotDemoTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c
    }()

    func day(_ h: Int, _ m: Int = 0, _ d: Int = 8) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
    func hm(_ date: Date?) -> String {
        guard let date else { return "nil" }
        let c = cal.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour!, c.minute!)
    }

    func mock() -> MockAPIClient {
        let now = day(15, 30)
        let m = MockAPIClient(clock: { now }, seed: false)
        m.calendar = cal
        return m
    }

    // MARK: The authored fixture

    func testFixtureIsLabelledAsAuthored() {
        XCTAssertEqual(ScreenshotDemo.label, "authored planner-style example for App Store screenshots")
        XCTAssertTrue(ScreenshotDemo.replanJSON.contains(ScreenshotDemo.label), "the JSON itself carries the label")
    }

    func testFixtureDecodesAsPlannerUpdates() throws {
        let r = try ScreenshotDemo.replan()
        XCTAssertEqual(r.before.plan?.rows.map(\.id), ["nap-1", "nap-2", "nap-3", "feed-1", "feed-2", "bedtime"])
        XCTAssertEqual(r.after.plan?.rows.map(\.id), ["nap-2", "nap-3", "feed-1", "feed-2", "bedtime"], "row ids stay stable across the re-plan")
        XCTAssertEqual(r.before.plan?.status, "fresh")
        XCTAssertEqual(r.after.plan?.status, "fresh")
        for u in [r.before, r.after] {
            for row in u.plan?.rows ?? [] {
                XCTAssertLessThanOrEqual(row.earliest, row.likely, row.id)
                XCTAssertLessThanOrEqual(row.likely, row.latest, row.id)
                XCTAssertFalse((row.why ?? "").isEmpty, "\(row.id) explains itself")
            }
        }
    }

    func testReplanTimeMathMatchesEveryScreenshot() throws {
        let r = try ScreenshotDemo.replan()
        func row(_ u: PlanUpdate, _ id: String) -> PlanRow? { u.plan?.rows.first { $0.id == id } }
        // after a 45-minute morning nap (9:10–9:55): nap 2 moves earlier, to 12:05, and bedtime stays around 7:00
        XCTAssertEqual(hm(row(r.before, "nap-2")?.gradient?.idealDown), "12:35")
        XCTAssertEqual(hm(row(r.after, "nap-2")?.gradient?.idealDown), "12:05")
        XCTAssertLessThan(row(r.after, "nap-3")!.likely, row(r.before, "nap-3")!.likely, "the next naps move earlier")
        // Home, the re-plan and Ask Lull at 3:30 PM: next nap near 3:35, sleepy cues from 3:20, bedtime around 7:00
        XCTAssertEqual(hm(row(r.after, "nap-3")?.gradient?.idealDown), "15:35")
        XCTAssertEqual(hm(row(r.after, "nap-3")?.gradient?.cueFrom), "15:20")
        XCTAssertEqual(hm(row(r.after, "bedtime")?.gradient?.idealDown), "19:00")
        XCTAssertEqual(hm(row(r.before, "bedtime")?.gradient?.idealDown), "19:00")
        // a predicted feed is never inside a planned nap
        let feed = row(r.after, "feed-1")!
        XCTAssertGreaterThan(feed.earliest, row(r.after, "nap-3")!.gradient!.mustDownBy!.addingTimeInterval(40 * 60))
    }

    func testStatusLineIsOneCalmSentenceWithNoPromises() throws {
        let r = try ScreenshotDemo.replan()
        let line = try XCTUnwrap(r.after.statusLine)
        XCTAssertEqual(line, "His morning nap was short, so I moved his next nap a little earlier, to 12:05, and kept bedtime around 7:00.")
        XCTAssertEqual(line.filter { $0 == "." || $0 == "!" || $0 == "?" }.count, 1, "one sentence")
        let texts = [line] + (r.after.plan?.rows ?? []).compactMap(\.why) + (r.before.plan?.rows ?? []).compactMap(\.why)
            + ScreenshotDemo.askLullChat.map(\.text)
        for t in texts { XCTAssertNil(ScreenshotDemo.bannedPhrase(in: t), "\"\(t)\" makes an outcome or medical claim") }
    }

    // MARK: What the mock serves

    /// Compares the served rows with the fixture's by equality, times included. That holds only because `mock()` uses the fixture's own
    /// time zone (America/New_York) and LULL_NOW's day, where the rebase is the identity; `testMockRebasesToTheSimulatorsDay` covers
    /// another zone.
    func testMockServesTheAuthoredReplanUnchanged() async throws {
        let m = mock()
        m.useScreenshotDemo(replan: true)
        let r = try ScreenshotDemo.replan()
        let u = try await m.fetchPlan()
        XCTAssertEqual(u.statusLine, r.after.statusLine)
        // at 3:30 PM nap 2 is done: the rows still to come, exactly as authored
        let expected = (r.after.plan?.rows ?? []).filter { $0.id != "nap-2" }
        XCTAssertEqual(u.plan?.rows, expected)
        XCTAssertEqual(u.plan?.createdAt, r.after.plan?.createdAt)
    }

    func testMockDayPlanHasNoReplanLine() async throws {
        let m = mock()
        m.useScreenshotDemo(replan: false)
        let u = try await m.fetchPlan()
        XCTAssertNil(u.statusLine)
        XCTAssertEqual(u.plan?.rows.map(\.id), ["nap-3", "feed-1", "feed-2", "bedtime"])
    }

    func testMockRebasesToTheSimulatorsDay() async throws {
        // a simulator in another time zone: the same wall-clock times on LULL_NOW's day
        var la = Calendar(identifier: .gregorian); la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = la.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15, minute: 30))!
        let m = MockAPIClient(clock: { now }, seed: false)
        m.calendar = la
        m.useScreenshotDemo(replan: true)
        let nap3 = try await m.fetchPlan().plan?.rows.first { $0.id == "nap-3" }
        let c = la.dateComponents([.hour, .minute], from: try XCTUnwrap(nap3?.gradient?.idealDown))
        XCTAssertEqual([c.hour, c.minute], [15, 35])
    }

    func testDemoFamilyIsNamedAndLogged() async throws {
        let m = mock()
        m.useScreenshotDemo(replan: false)
        XCTAssertEqual(m.baby.name, ScreenshotDemo.babyName)
        XCTAssertEqual(m.baby.pronoun, "he")
        XCTAssertFalse(m.members.contains { $0.displayName == "Clement" }, "demo names only")
        XCTAssertTrue(m.members.contains { $0.displayName == "Sam" })
        let events = m.liveEvents
        let naps = events.filter { $0.type == EventKind.sleep && $0.start > day(8) }.sorted { $0.start < $1.start }
        XCTAssertEqual(naps.map { "\(hm($0.start))-\(hm($0.end))" }, ["09:10-09:55", "12:05-13:25"])
        XCTAssertTrue(events.contains { $0.memberId == "m-sam" }, "the second caregiver logged entries")
        XCTAssertTrue(events.contains { $0.type == EventKind.diaper })
        XCTAssertTrue(events.contains { $0.type == EventKind.bottle })
    }

    func testUseScreenshotDemoPreservesBottleHistoryForPredictedVolume() async throws {
        let m = mock()
        m.seedBottleHistory(count: 3)
        m.useScreenshotDemo(replan: false)
        let now = day(15, 30)
        XCTAssertTrue(
            WatchNowState.hasBottleVolumeHistory(events: m.liveEvents, now: now),
            "LUL-150: useScreenshotDemo must preserve LULL_BOTTLE_HISTORY bottles for LUL-137's 3-bottles-in-7d rule"
        )
        let plan = try await m.fetchPlan().plan
        let home = HomeModel.make(events: m.liveEvents, plan: plan, now: now, calendar: cal)
        let preds = FeedPrediction.list(plan: plan, events: m.liveEvents, home: home, now: now, unit: .ml, feedingTypes: m.baby.feedingTypes)
        let bottle = try XCTUnwrap(preds.first { $0.id == "feed-1" })
        XCTAssertEqual(bottle.amountMl, 120, "LUL-150: Shot 1/2 predicted bottle should show ~120 ml")
    }

    func testZeroBottleHistoryWithStatsHistoryAddsNoExtraSeedBottles() {
        let m = mock()
        m.seedHistory(days: 14)
        m.seedBottleHistory(count: 0)
        m.useScreenshotDemo(replan: false)
        let extra = m.liveEvents.filter { $0.id.hasPrefix("seed-bottle-hist-") }
        XCTAssertTrue(extra.isEmpty, "LUL-150: LULL_BOTTLE_HISTORY=0 with seedHistory(days: 14) must add zero seed-bottle-hist-* events")
        XCTAssertTrue(
            WatchNowState.hasBottleVolumeHistory(events: m.liveEvents, now: day(15, 30)),
            "14-day stats history already provides >= 3 bottles in the last 7 days"
        )
    }

    func testMockServesTheAuthoredAskLullChatUnchanged() async throws {
        let m = mock()
        m.seedScreenshotChat()
        let h = try await m.chatHistory()
        XCTAssertEqual(h.messages.map(\.id), ScreenshotDemo.askLullChat.map(\.id))
        XCTAssertEqual(h.messages.map(\.kind), ScreenshotDemo.askLullChat.map(\.kind))
        XCTAssertEqual(h.messages.map(\.text), ScreenshotDemo.askLullChat.map(\.text))
        XCTAssertEqual(h.messages.first { $0.id == "sc6" }?.text,
                       "Logged. His next nap is planned near 3:35. Watch for sleepy cues from around 3:20.")
        XCTAssertNotNil(h.messages.first { $0.id == "sc5" }?.undo, "the receipt keeps its Undo")
    }

    // MARK: Determinism

    func testScreenshotModeDrawsTheSkyStill() {
        // the sky's 15 fps loop runs on the real clock: a screenshot would catch a different frame every run
        XCTAssertEqual(AmbientMotion.of(reduceMotion: false, lowPower: false, environment: ["LULL_SCREENSHOT": "1"]), .still)
        XCTAssertEqual(AmbientMotion.of(reduceMotion: false, lowPower: false, environment: [:]), .live(fps: 15))
        XCTAssertEqual(AmbientMotion.of(reduceMotion: false, lowPower: true, environment: [:]), .live(fps: 5))
    }

    func testAskLullTimesAgreeWithTheReplan() async throws {
        // the plan changed at 9:56, when the 45-minute morning nap ended; the parent wrote about it after that, and Lull answered
        let m = mock()
        m.seedScreenshotChat()
        let msgs = try await m.chatHistory().messages
        func at(_ id: String) -> String { hm(msgs.first { $0.id == id }?.createdAt) }
        XCTAssertEqual(at("sc1"), "09:56", "Lull updated the plan when the re-plan was made")
        XCTAssertEqual(at("sc2"), "09:58")
        XCTAssertEqual(at("sc3"), "09:58")
        let r = try ScreenshotDemo.replan()
        XCTAssertEqual(hm(r.after.plan?.createdAt), at("sc1"))
        XCTAssertEqual(msgs.map(\.createdAt), msgs.map(\.createdAt).sorted(), "the thread reads in order")
        XCTAssertLessThan(msgs.last!.createdAt, day(15, 30))
    }
}
