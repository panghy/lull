import XCTest
@testable import Lull

/// Settings → Debug: each model call shows when it ran ("8:13 PM", "Yesterday 10:02 PM", "Dec 12, 10:02 PM") and why a timeout timed out.
@MainActor final class DebugCallTextTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c }()
    let us = Locale(identifier: "en_US")
    func t(_ day: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func call(outcome: String = "ok", validation: String? = nil, at: Date = Date()) -> DebugCall {
        DebugCall(id: "c", createdAt: at, purpose: "plan", model: "m", totalTokens: nil, costUsd: nil, latencyMs: nil, outcome: outcome,
                  tools: nil, validation: validation)
    }

    func testTheTimeIsTodayYesterdayOrTheDate() {
        let now = t(14, 21, 30)
        XCTAssertEqual(DebugCallText.time(t(14, 20, 13), now: now, calendar: cal, locale: us), "8:13 PM")
        XCTAssertEqual(DebugCallText.time(t(14, 0, 5), now: now, calendar: cal, locale: us), "12:05 AM", "just after midnight: today")
        XCTAssertEqual(DebugCallText.time(t(13, 22, 2), now: now, calendar: cal, locale: us), "Yesterday 10:02 PM")
        XCTAssertEqual(DebugCallText.time(t(12, 22, 2), now: now, calendar: cal, locale: us), "Dec 12, 10:02 PM")
    }

    func testTheTimeIsInTheLocalTimeZone() {
        // 04:13 UTC on Dec 15 is 8:13 PM on Dec 14 in California
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let d = utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 4, minute: 13))!
        XCTAssertEqual(DebugCallText.time(d, now: t(14, 21, 0), calendar: cal, locale: us), "8:13 PM")
    }

    func testTwentyFourHourPhones() {
        Fmt.use24hOverride = true
        XCTAssertEqual(DebugCallText.time(t(13, 22, 2), now: t(14, 21, 0), calendar: cal, locale: us), "Yesterday 22:02")
    }

    func testTheOutcomeNamesWhichTimeout() {
        XCTAssertEqual(DebugCallText.outcome(call()), "ok")
        XCTAssertEqual(DebugCallText.outcome(call(outcome: "repaired", validation: "dropped feed-2")), "repaired")
        XCTAssertEqual(DebugCallText.outcome(call(outcome: "timeout", validation: "idle_timeout")), "timeout · idle")
        XCTAssertEqual(DebugCallText.outcome(call(outcome: "timeout", validation: "total_timeout")), "timeout · total")
        XCTAssertEqual(DebugCallText.outcome(call(outcome: "timeout", validation: "dropped feed-2; idle_timeout")), "timeout · idle", "among other notes")
        XCTAssertEqual(DebugCallText.outcome(call(outcome: "timeout", validation: nil)), "timeout", "an older call: no reason")
    }

    func testTheServersValidationIsRead() throws {
        let json = #"[{"id":"c1","createdAt":"2026-12-15T04:13:00.000Z","purpose":"chat","model":"m","totalTokens":null,"costUsd":null,"latencyMs":20012,"outcome":"timeout","tools":[],"validation":"idle_timeout"},{"id":"c2","createdAt":"2026-12-15T04:10:00.000Z","purpose":"plan","model":"m","outcome":"ok"}]"#
        let calls = try LullJSON.decoder.decode([DebugCall].self, from: Data(json.utf8))
        XCTAssertEqual(calls.map(\.validation), ["idle_timeout", nil])
    }

    // MARK: Cached tokens (#174)

    func testCachedTokensDecodeWhenPresentAndNotOtherwise() throws {
        let base = #""id":"c","createdAt":"2026-12-15T04:13:00Z","purpose":"chat","model":"m","totalTokens":19785,"costUsd":0.0091,"latencyMs":6834,"outcome":"ok""#
        let with = try LullJSON.decoder.decode(DebugCall.self, from: Data("{\(base),\"cachedTokens\":16200,\"cacheWriteTokens\":1200}".utf8))
        XCTAssertEqual(with.cachedTokens, 16200); XCTAssertEqual(with.cacheWriteTokens, 1200)
        let nulls = try LullJSON.decoder.decode(DebugCall.self, from: Data("{\(base),\"cachedTokens\":null,\"cacheWriteTokens\":null}".utf8))
        XCTAssertNil(nulls.cachedTokens); XCTAssertNil(nulls.cacheWriteTokens)
        let older = try LullJSON.decoder.decode(DebugCall.self, from: Data("{\(base)}".utf8))
        XCTAssertNil(older.cachedTokens); XCTAssertNil(older.cacheWriteTokens)
    }

    func testTheTokenLine() {
        var c = call()
        c.totalTokens = 19785; c.costUsd = 0.0091; c.latencyMs = 6834
        XCTAssertEqual(DebugCallText.tokens(c, locale: us), "19,785 tok · $0.0091 · 6834 ms", "an older server: no cache part")
        c.cachedTokens = 16200; c.cacheWriteTokens = 0
        XCTAssertEqual(DebugCallText.tokens(c, locale: us), "19,785 tok · 16,200 cached · $0.0091 · 6834 ms", "no cache write: not shown")
        c.cacheWriteTokens = 1200
        XCTAssertEqual(DebugCallText.tokens(c, locale: us), "19,785 tok · 16,200 cached · +1,200 cache write · $0.0091 · 6834 ms")
        c.cachedTokens = 0
        XCTAssertEqual(DebugCallText.tokens(c, locale: us), "19,785 tok · 0 cached · +1,200 cache write · $0.0091 · 6834 ms", "a miss shows as 0")
        c.tools = ["update_plan", "reply"]
        XCTAssertTrue(DebugCallText.tokens(c, locale: us).hasSuffix(" · update_plan, reply"))
    }

    // MARK: Turns (LUL-68)

    /// `GET /debug/calls?group=turn`, as `recentTurns` answers: a BYOK plan turn that needed a correction, and a redacted managed
    /// turn (no `costUsd`, `estimated` or `model`) whose old rows have null token sums.
    static let turnsJSON = #"""
    {"turns":[
     {"turnId":"t1","createdAt":"2026-12-15T04:13:00.000Z","purpose":"plan","label":"Plan · 2 model calls (correction: feed inside nap)",
      "callCount":2,"retryReasons":["bounds"],"promptTokens":26000,"completionTokens":1885,"reasoningTokens":null,"cachedTokens":22518,
      "cacheWriteTokens":0,"totalTokens":27885,"costUsd":0.14,"estimated":false,"latencyMs":41000,"outcome":"ok","calls":[
       {"id":"c1","createdAt":"2026-12-15T04:13:00.000Z","purpose":"plan","model":"m","reasoning":"medium","promptTokens":13000,
        "completionTokens":900,"reasoningTokens":null,"cachedTokens":11000,"cacheWriteTokens":0,"totalTokens":13900,"costUsd":0.07,
        "estimated":false,"latencyMs":20000,"outcome":"ok","tools":["update_plan"],"validation":"bounds: feed_inside_nap",
        "turnId":"t1","step":1,"retryReason":null},
       {"id":"c2","createdAt":"2026-12-15T04:13:20.000Z","purpose":"plan","model":"m","reasoning":"medium","promptTokens":13000,
        "completionTokens":985,"reasoningTokens":null,"cachedTokens":11518,"cacheWriteTokens":0,"totalTokens":13985,"costUsd":0.07,
        "estimated":false,"latencyMs":21000,"outcome":"ok","tools":["update_plan"],"validation":null,
        "turnId":"t1","step":2,"retryReason":"bounds"}]},
     {"turnId":"t2","createdAt":"2026-12-14T04:13:00.000Z","purpose":"chat","label":"Chat","callCount":1,"retryReasons":[],
      "promptTokens":null,"completionTokens":null,"reasoningTokens":null,"cachedTokens":null,"cacheWriteTokens":null,"totalTokens":null,
      "latencyMs":null,"outcome":"ok","calls":[
       {"id":"t2","createdAt":"2026-12-14T04:13:00.000Z","purpose":"chat","promptTokens":null,"completionTokens":null,
        "reasoningTokens":null,"cachedTokens":null,"cacheWriteTokens":null,"totalTokens":null,"latencyMs":null,"outcome":"ok",
        "tools":null,"validation":null,"turnId":null,"step":null,"retryReason":null}]}
    ]}
    """#

    func testAGroupedAnswerDecodesWithAndWithoutCost() throws {
        let turns = try LullJSON.decoder.decode(DebugTurns.self, from: Data(Self.turnsJSON.utf8)).turns
        XCTAssertEqual(turns.map(\.id), ["t1", "t2"])
        let plan = turns[0]
        XCTAssertEqual(plan.label, "Plan · 2 model calls (correction: feed inside nap)")
        XCTAssertEqual(plan.callCount, 2); XCTAssertEqual(plan.retryReasons, ["bounds"])
        XCTAssertEqual(plan.totalTokens, 27885); XCTAssertEqual(plan.cachedTokens, 22518)
        XCTAssertEqual(plan.costUsd, 0.14); XCTAssertEqual(plan.estimated, false); XCTAssertEqual(plan.latencyMs, 41000)
        XCTAssertEqual(plan.calls.map(\.step), [1, 2]); XCTAssertEqual(plan.calls.map(\.retryReason), [nil, "bounds"])
        XCTAssertEqual(plan.calls.map(\.turnId), ["t1", "t1"])
        let redacted = turns[1]
        XCTAssertNil(redacted.costUsd, "a redacted turn has no cost"); XCTAssertNil(redacted.estimated)
        XCTAssertNil(redacted.totalTokens); XCTAssertNil(redacted.latencyMs)
        XCTAssertNil(redacted.calls[0].model); XCTAssertNil(redacted.calls[0].step)
    }

    func testOldCallsStillDecodeWithoutTurnKeys() throws {
        let base = #""id":"c","createdAt":"2026-12-15T04:13:00Z","purpose":"plan","model":"m","totalTokens":100,"outcome":"ok""#
        let old = try LullJSON.decoder.decode(DebugCall.self, from: Data("{\(base)}".utf8))
        XCTAssertNil(old.turnId); XCTAssertNil(old.step); XCTAssertNil(old.retryReason)
        let new = try LullJSON.decoder.decode(DebugCall.self, from: Data("{\(base),\"turnId\":\"t1\",\"step\":2,\"retryReason\":\"bounds\"}".utf8))
        XCTAssertEqual(new.turnId, "t1"); XCTAssertEqual(new.step, 2); XCTAssertEqual(new.retryReason, "bounds")
    }

    func testTheTurnTokenLineSumsAndOmitsCostWhenRedacted() throws {
        var t = try LullJSON.decoder.decode(DebugTurns.self, from: Data(Self.turnsJSON.utf8)).turns[0]
        XCTAssertEqual(DebugCallText.tokens(t, locale: us), "27,885 tok · 22,518 cached · $0.1400 · 41000 ms")
        t.costUsd = nil; t.estimated = nil
        XCTAssertEqual(DebugCallText.tokens(t, locale: us), "27,885 tok · 22,518 cached · 41000 ms")
        t.cacheWriteTokens = 1200
        XCTAssertEqual(DebugCallText.tokens(t, locale: us), "27,885 tok · 22,518 cached · +1,200 cache write · 41000 ms")
        let empty = try LullJSON.decoder.decode(DebugTurns.self, from: Data(Self.turnsJSON.utf8)).turns[1]
        XCTAssertEqual(DebugCallText.tokens(empty, locale: us), "", "old rows: nothing to show (the row hides the line)")
    }

    func testTheCallTokenLineIsUnchangedByTheSharedBuilder() {
        var c = call()
        c.totalTokens = 2400; c.cachedTokens = 1800; c.cacheWriteTokens = 0; c.costUsd = 0.004; c.latencyMs = 3100; c.tools = ["update_plan"]
        XCTAssertEqual(DebugCallText.tokens(c, locale: us), "2,400 tok · 1,800 cached · $0.0040 · 3100 ms · update_plan")
    }

    func testTheStepLineNamesTheRetry() {
        var c = call()
        c.step = 2; c.retryReason = "bounds"
        XCTAssertEqual(DebugCallText.step(c), "Step 2 · correction")
        c.retryReason = "repair"; XCTAssertEqual(DebugCallText.step(c), "Step 2 · repair")
        c.retryReason = "leak"; XCTAssertEqual(DebugCallText.step(c), "Step 2 · rewrite")
        c.retryReason = "read"; XCTAssertEqual(DebugCallText.step(c), "Step 2 · read data")
        c.retryReason = "unknown_tool"; XCTAssertEqual(DebugCallText.step(c), "Step 2 · unknown tool")
        c.retryReason = "something_new"; XCTAssertEqual(DebugCallText.step(c), "Step 2", "an unknown reason is not shown raw")
        c.step = 1; c.retryReason = nil
        XCTAssertEqual(DebugCallText.step(c), "Step 1")
        c.step = nil
        XCTAssertNil(DebugCallText.step(c), "an older call: no step")
    }

    func testATurnsOutcomeNamesItsTimeout() throws {
        var t = try LullJSON.decoder.decode(DebugTurns.self, from: Data(Self.turnsJSON.utf8)).turns[0]
        XCTAssertEqual(DebugCallText.outcome(t), "ok")
        t.outcome = "timeout"; t.calls[1].outcome = "timeout"; t.calls[1].validation = "idle_timeout"
        XCTAssertEqual(DebugCallText.outcome(t), "timeout · idle", "the failed call says which timeout")
        t.calls[1].validation = nil
        XCTAssertEqual(DebugCallText.outcome(t), "timeout")
    }
}
