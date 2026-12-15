import XCTest
@testable import Lull

/// Settings → Debug: each model call shows when it ran ("8:13 pm", "Yesterday 10:02 pm", "Dec 12, 10:02 pm") and why a timeout timed out.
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
        XCTAssertEqual(DebugCallText.time(t(14, 20, 13), now: now, calendar: cal, locale: us), "8:13 pm")
        XCTAssertEqual(DebugCallText.time(t(14, 0, 5), now: now, calendar: cal, locale: us), "12:05 am", "just after midnight: today")
        XCTAssertEqual(DebugCallText.time(t(13, 22, 2), now: now, calendar: cal, locale: us), "Yesterday 10:02 pm")
        XCTAssertEqual(DebugCallText.time(t(12, 22, 2), now: now, calendar: cal, locale: us), "Dec 12, 10:02 pm")
    }

    func testTheTimeIsInTheLocalTimeZone() {
        // 04:13 UTC on Dec 15 is 8:13 pm on Dec 14 in California
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let d = utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 4, minute: 13))!
        XCTAssertEqual(DebugCallText.time(d, now: t(14, 21, 0), calendar: cal, locale: us), "8:13 pm")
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
}
