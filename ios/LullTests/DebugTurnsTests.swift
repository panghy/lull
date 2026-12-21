import XCTest
import SwiftData
@testable import Lull

/// Settings → Debug lists planner turns (LUL-68), and falls back to the flat list of calls on a server without them.
final class DebugTurnsTests: XCTestCase {
    var cal = Calendar.current
    var now: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    @MainActor func makeStore() throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = MockAPIClient(clock: { self.now })
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.now }, calendar: cal)
        return (store, mock, session)
    }

    @MainActor func testLoadCallsShowsTurnsWhenTheServerGroupsThem() async throws {
        let (store, mock, _) = try makeStore()
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        let turns = try XCTUnwrap(model.turns, "the grouped answer is used")
        XCTAssertTrue(turns.contains { $0.label == "Plan · 2 model calls (correction: feed inside nap)" && $0.callCount == 2 && $0.calls.count == 2 })
        XCTAssertTrue(turns.contains { $0.costUsd == nil }, "the mock has a redacted managed turn")
        XCTAssertTrue(turns.contains { DebugCallText.outcome($0) == "timeout · idle" }, "and a turn that timed out idle")
    }

    @MainActor func testLoadCallsFallsBackToTheFlatListWhenGroupingFails() async throws {
        let (store, mock, session) = try makeStore()
        mock.missingRoutes = ["debugTurns"]   // an older server: 404 on ?group=turn
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        XCTAssertNil(model.turns, "no turns: the flat list shows")
        XCTAssertFalse(model.calls.isEmpty, "the flat calls are loaded")
        XCTAssertNotNil(session.token, "a 404 never signs out")
    }

    @MainActor func testAnUndecodableGroupedAnswerAlsoFallsBack() async throws {
        let (store, mock, _) = try makeStore()
        mock.failAlways["debugTurns"] = .undecodable
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        XCTAssertNil(model.turns)
        XCTAssertFalse(model.calls.isEmpty)
    }

    @MainActor func testAFailedRefreshDropsOldTurnsForTheFlatList() async throws {
        let (store, mock, _) = try makeStore()
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        XCTAssertNotNil(model.turns)
        mock.missingRoutes = ["debugTurns"]
        await model.loadCalls()   // pull to refresh tries the grouped call again
        XCTAssertNil(model.turns)
        XCTAssertFalse(model.calls.isEmpty)
    }

    @MainActor func testOfflineKeepsTheLoadedTurns() async throws {
        let (store, mock, session) = try makeStore()
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        let before = try XCTUnwrap(model.turns)
        mock.offline = true   // a refresh with no network: not an older server
        await model.loadCalls()
        XCTAssertEqual(model.turns, before, "the turns stay; they are not replaced by an empty flat list")
        XCTAssertTrue(model.calls.isEmpty, "and no fallback to the flat list")
        XCTAssertNotNil(session.token)
    }

    @MainActor func testA500OnTheFirstLoadFallsBackToTheFlatList() async throws {
        let (store, mock, _) = try makeStore()
        mock.failAlways["debugTurns"] = .server(500, "boom")
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        XCTAssertNil(model.turns)
        XCTAssertFalse(model.calls.isEmpty, "nothing shown yet: any error but a 401 falls back to the flat list")
    }

    @MainActor func testA500OnRefreshKeepsTheTurns() async throws {
        let (store, mock, _) = try makeStore()
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        let before = try XCTUnwrap(model.turns)
        mock.failAlways["debugTurns"] = .server(500, "boom")
        await model.loadCalls()
        XCTAssertEqual(model.turns, before, "a failed refresh keeps the turns on screen")
        XCTAssertTrue(model.calls.isEmpty, "and does not switch to the flat list")
    }

    @MainActor func testA401StillSignsOut() async throws {
        let (store, mock, session) = try makeStore()
        mock.failAlways["debugTurns"] = .unauthorized
        let model = SettingsModel(api: mock, store: store)
        await model.loadCalls()
        XCTAssertNil(session.token, "a 401 signs out, as before")
        XCTAssertNil(model.turns)
        XCTAssertTrue(model.calls.isEmpty, "and no fallback call is made")
    }
}
