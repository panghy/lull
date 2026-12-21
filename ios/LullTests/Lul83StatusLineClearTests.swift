import XCTest
import SwiftData
@testable import Lull

/// LUL-83: the server (LUL-82) sends an explicit `"statusLine": null` when it clears the Home status line. A missing key keeps
/// the current line; `null` clears it; a string replaces it. This holds for every answer that carries an update: the plan
/// routes (`applyPlanUpdate`, the re-plan pull) and a chat turn.
@MainActor final class Lul83StatusLineClearTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    private func makeStore(container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient, ModelContainer) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.replanPullDelay = 0.05
        return (store, mock, c)
    }

    private func decode(_ json: String) throws -> PlanUpdate {
        try LullJSON.decoder.decode(PlanUpdate.self, from: Data(json.utf8))
    }

    private func turn(_ updateJSON: String) throws -> ChatTurn {
        let json = #"{"messages":[{"id":"m\#(UUID().uuidString)","kind":"model","text":"Done.","createdAt":"2026-12-08T13:10:00Z"}],"update":\#(updateJSON),"events":[]}"#
        return try LullJSON.decoder.decode(ChatTurn.self, from: Data(json.utf8))
    }

    private func plan(at offset: TimeInterval) -> PlanDTO { PlanDTO(rows: [], createdAt: clockNow.addingTimeInterval(offset)) }

    // MARK: DTO decoding

    func testAMissingKeyAndAnExplicitNullDecodeDifferently() throws {
        let missing = try decode(#"{"activeStatuses":[]}"#)
        let null = try decode(#"{"statusLine":null,"activeStatuses":[]}"#)
        XCTAssertNil(missing.statusLine)
        XCTAssertNil(null.statusLine, "there is no line to show")
        XCTAssertNotEqual(missing, null, "a cleared line is not the same answer as one that says nothing about the line")
    }

    func testTheThreeCasesDecodeToTheirChange() throws {
        XCTAssertEqual(try decode(#"{}"#).statusLineChange, .unchanged)
        XCTAssertEqual(try decode(#"{"statusLine":null}"#).statusLineChange, .clear)
        XCTAssertEqual(try decode(#"{"statusLine":"Nap around 2"}"#).statusLineChange, .set("Nap around 2"))
        XCTAssertEqual(try decode(#"{"statusLine":42}"#).statusLineChange, .unchanged, "an unexpected shape is dropped, as before")
    }

    func testTheChangeAppliesToTheCurrentLine() {
        XCTAssertEqual(StatusLineChange.unchanged.applied(to: "old"), "old")
        XCTAssertNil(StatusLineChange.clear.applied(to: "old"))
        XCTAssertEqual(StatusLineChange.set("new").applied(to: "old"), "new")
        XCTAssertNil(StatusLineChange.unchanged.applied(to: nil))
    }

    func testTheInitializerAndSetterKeepTheOldMeaning() {
        XCTAssertEqual(PlanUpdate(statusLine: nil).statusLineChange, .unchanged)
        XCTAssertEqual(PlanUpdate(statusLine: "x").statusLineChange, .set("x"))
        var u = PlanUpdate(); u.statusLineChange = .clear
        XCTAssertNil(u.statusLine)
    }

    func testAStringDecodesAsTheLine() throws {
        XCTAssertEqual(try decode(#"{"statusLine":"Nap around 2"}"#).statusLine, "Nap around 2")
    }

    func testAnExplicitNullSurvivesTheRoundTripThroughTheEncoder() throws {
        // the watch keeps the update it was sent (its snapshot) and the phone caches it: a clear must stay a clear
        let null = try decode(#"{"statusLine":null}"#)
        let again = try LullJSON.decoder.decode(PlanUpdate.self, from: LullJSON.encoder.encode(null))
        XCTAssertEqual(again, null)
        let missing = try decode(#"{}"#)
        XCTAssertEqual(try LullJSON.decoder.decode(PlanUpdate.self, from: LullJSON.encoder.encode(missing)), missing)
        let set = try decode(#"{"statusLine":"x"}"#)
        XCTAssertEqual(try LullJSON.decoder.decode(PlanUpdate.self, from: LullJSON.encoder.encode(set)), set)
    }

    // MARK: AppStore, plan path

    func testPlanPathNullClearsTheLine() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        XCTAssertEqual(store.statusLine, "Nap around 2")
        store.applyPlanUpdate(try decode(#"{"statusLine":null}"#))
        XCTAssertNil(store.statusLine, "the server cleared the line")
        XCTAssertNil(store.visibleStatusLine)
    }

    func testPlanPathMissingKeyKeepsTheLine() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.applyPlanUpdate(try decode(#"{"activeStatuses":[]}"#))
        XCTAssertEqual(store.statusLine, "Nap around 2", "an answer without the key leaves the line alone")
    }

    func testPlanPathStringReplacesTheLine() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.applyPlanUpdate(try decode(#"{"statusLine":"Bedtime around 7"}"#))
        XCTAssertEqual(store.statusLine, "Bedtime around 7")
    }

    func testAReplanPullThatClearsTheLineClearsIt() async throws {
        let (store, mock, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "waiting", replanAt: clockNow.addingTimeInterval(0.1)))
        let cleared = try decode(#"{"plan":{"rows":[],"createdAt":"2026-12-08T13:10:05Z"},"statusLine":null}"#)
        mock.onFetchPlan = { store.applyPlanUpdate(cleared) }
        try? await Task.sleep(for: .seconds(0.6))
        XCTAssertEqual(mock.planPulls, 1)
        XCTAssertNil(store.statusLine, "the pulled plan's cleared line wins")
    }

    func testAClearedLineStaysClearedAfterARelaunch() throws {
        let (store, _, c) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.applyPlanUpdate(try decode(#"{"statusLine":null}"#))
        let (again, _, _) = try makeStore(container: c)
        XCTAssertNil(again.statusLine)
    }

    // MARK: AppStore, chat-turn path

    func testChatTurnNullClearsTheLine() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.receive(turn: try turn(#"{"statusLine":null}"#))
        XCTAssertNil(store.statusLine)
    }

    func testChatTurnMissingKeyKeepsTheLine() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.receive(turn: try turn(#"{"activeStatuses":[]}"#))
        XCTAssertEqual(store.statusLine, "Nap around 2")
    }

    func testChatTurnStringReplacesTheLine() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.receive(turn: try turn(#"{"statusLine":"Moved the nap to 2:30"}"#))
        XCTAssertEqual(store.statusLine, "Moved the nap to 2:30")
    }

    // MARK: Regression

    /// The bug: the parent edits the plan in chat (the turn sets a line), then the server clears the line, and Home kept the
    /// chat turn's old line.
    func testAChatPlanEditFollowedByAClearedLineShowsNoLineOnHome() throws {
        let (store, _, _) = try makeStore()
        store.applyPlanUpdate(PlanUpdate(plan: plan(at: 0), statusLine: "Nap around 2"))
        store.receive(turn: try turn(#"{"plan":{"rows":[],"createdAt":"2026-12-08T13:10:10Z"},"statusLine":"Moved the nap to 2:30, as you asked."}"#))
        XCTAssertEqual(store.visibleStatusLine, "Moved the nap to 2:30, as you asked.")
        store.applyPlanUpdate(try decode(#"{"plan":{"rows":[],"createdAt":"2026-12-08T13:10:20Z"},"statusLine":null}"#))
        XCTAssertNil(store.statusLine)
        XCTAssertNil(store.visibleStatusLine, "Home shows no status line once the server cleared it")
    }
}
