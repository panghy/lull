import XCTest
import SwiftData
@testable import Lull

/// Home's pull to refresh and the "Plan not refreshed · Try again" line. A fresh plan pulls only. A stale one pulls, then asks the server for
/// a new plan (POST /plan, "manual") only when the pull worked, nothing is on its way (no `replanAt`) and the plan is shifted or flagged.
/// One re-plan at a time. The line shows after two failures in a row (#105's rule), and VoiceOver hears how it ended.
@MainActor final class StalePlanRetryTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    var spoken: [String] = []

    func makeStore(seed: Bool = true) async throws -> (AppStore, MockAPIClient) {
        let now = self.now
        let mock = MockAPIClient(clock: { now }, seed: seed); mock.calendar = cal
        try await mock.registerDevice(DeviceInfo(appBuild: "1.0 (1)"))
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        s.announce = { [weak self] in self?.spoken.append($0) }
        return (s, mock)
    }
    /// The server's plan was shifted (the model did not answer): a new plan is worth asking for.
    func shift(_ mock: MockAPIClient, _ status: String = "shifted") { var p = mock.plan; p.status = status; mock.usePlan(p) }
    /// Two pulls failed in a row (503): the plan is stale and the line shows.
    func makeStale(shifted: Bool = true, seed: Bool = true) async throws -> (AppStore, MockAPIClient) {
        let (s, mock) = try await makeStore(seed: seed)
        if shifted && seed { shift(mock) }
        await s.refresh()
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.refresh(); await s.refresh()
        mock.failAlways["snapshot"] = nil
        XCTAssertTrue(s.planStaleShown); XCTAssertTrue(s.staleLineShown)
        return (s, mock)
    }

    // MARK: When to ask for a new plan

    func testAPullOnAFreshPlanOnlySyncs() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        let pulls = mock.syncRequests.count
        await s.pullToRefresh()
        XCTAssertGreaterThan(mock.syncRequests.count, pulls, "it pulls")
        XCTAssertEqual(mock.planReasons, [], "no model call for a fresh plan")
    }

    func testAStaleShiftedPlanIsReplannedAfterThePullWorks() async throws {
        let (s, mock) = try await makeStale()
        let pulls = mock.syncRequests.count
        await s.pullToRefresh()
        XCTAssertGreaterThan(mock.syncRequests.count, pulls)
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertFalse(s.planStaleShown); XCTAssertFalse(s.staleLineShown)
        XCTAssertEqual(spoken, ["Plan refreshed."])
    }

    func testAFlaggedPlanIsReplannedToo() async throws {
        let (s, mock) = try await makeStale()
        shift(mock, "flagged")
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
    }

    func testWhenThePullBringsAFreshPlanThereIsNoModelCall() async throws {
        let (s, mock) = try await makeStale(shifted: false)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "the pull brought a fresh plan: nothing to ask for")
        XCTAssertFalse(s.staleLineShown)
        XCTAssertEqual(spoken, ["Plan refreshed."])
    }

    func testWhenTheServerIsAlreadyPlanningTheReplanAtPullBringsIt() async throws {
        let (s, mock) = try await makeStale()
        mock.replanAt = now.addingTimeInterval(30)   // the pull's answer: one more model call is on its way
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "no second turn alongside the server's")
        XCTAssertTrue(s.isPlanning, "the planning light stays on for the plan on its way")
        XCTAssertEqual(spoken, ["The new plan is on its way."])
    }

    func testWhenThePullFailsThereIsNoModelCall() async throws {
        let (s, mock) = try await makeStale()
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [])
        XCTAssertTrue(s.staleLineShown)
        XCTAssertEqual(s.staleNote, AppStore.replanUnreachableNote)
        XCTAssertEqual(spoken, [AppStore.replanUnreachableNote])
    }

    func testAFailedReplanKeepsItStaleWithANoteThenTryAgainWorks() async throws {
        let (s, mock) = try await makeStale()
        mock.failOnce["plan"] = .server(504, #"{"error":{"code":"model_timeout"}}"#)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "the call failed")
        XCTAssertTrue(s.planStaleShown); XCTAssertTrue(s.staleLineShown, "still stale: the line stays")
        XCTAssertEqual(s.staleNote, AppStore.replanSlowNote)
        XCTAssertFalse(s.replanning)
        s.allowReplanNowForTesting()
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertFalse(s.staleLineShown); XCTAssertNil(s.staleNote, "the note goes on success")
        XCTAssertEqual(spoken, [AppStore.replanSlowNote, "Plan refreshed."])
    }

    /// A 409 setup refusal from the re-plan: a note that says setup isn't finished, and what is missing, not "the model is slow".
    func testASetupRefusalSaysWhatIsMissing() async throws {
        for (code, expected) in [("no_key", AppStore.replanSetupNote(code: "no_key", message: nil, babyName: nil)),
                                 ("no_birth_date", AppStore.replanSetupNote(code: "no_birth_date", message: nil, babyName: nil))] {
            let (s, mock) = try await makeStale()
            mock.failOnce["plan"] = .server(409, #"{"error":{"code":"\#(code)","message":"refused"}}"#)
            await s.retryPlan()
            XCTAssertEqual(s.staleNote, expected, code)
            XCTAssertNotEqual(s.staleNote, AppStore.replanSlowNote)
            XCTAssertTrue(s.staleLineShown, "the plan is still not refreshed")
            XCTAssertEqual(spoken.last, expected)
            spoken = []
        }
    }

    func testTheSetupNotesWording() {
        XCTAssertEqual(AppStore.replanSetupNote(code: "no_key", message: nil, babyName: "Theo"),
                       "Setup isn't finished: add your OpenRouter key in Settings, then try again.")
        XCTAssertEqual(AppStore.replanSetupNote(code: "no_birth_date", message: nil, babyName: "Theo"),
                       "Setup isn't finished: add Theo's birth date in Settings, then try again.")
        XCTAssertEqual(AppStore.replanSetupNote(code: "no_birth_date", message: nil, babyName: nil),
                       "Setup isn't finished: add your baby's birth date in Settings, then try again.")
        XCTAssertEqual(AppStore.replanSetupNote(code: "tools_missing", message: "The app does not list update_plan@1.", babyName: nil),
                       "Setup isn't finished: this phone hasn't told Lull what it can do yet. Try again in a minute.")
        XCTAssertEqual(AppStore.replanSetupNote(code: "something_new", message: "Choose a model first.", babyName: nil),
                       "Setup isn't finished: Choose a model first.", "an unknown refusal: the server's own words")
        XCTAssertEqual(AppStore.replanSetupNote(code: nil, message: nil, babyName: nil), "Setup isn't finished, so Lull can't plan yet.")
    }

    /// The phone's tool list is missing on the server: the app sends it again, so the next try can work.
    func testToolsMissingSendsTheToolListAgain() async throws {
        let (s, mock) = try await makeStale()
        var registered = 0
        s.registerTools = { registered += 1 }
        mock.failOnce["plan"] = .server(409, #"{"error":{"code":"tools_missing","message":"The app does not list update_plan@1."}}"#)
        await s.retryPlan()
        XCTAssertEqual(s.staleNote, AppStore.replanSetupNote(code: "tools_missing", message: nil, babyName: nil))
        XCTAssertEqual(registered, 1)
    }

    /// tools_missing again after the tool list was sent again: this version lacks a tool the server now needs; a re-send cannot fix it.
    func testToolsMissingAgainAfterAResendSaysToUpdate() async throws {
        let (s, mock) = try await makeStale()
        var registered = 0
        s.registerTools = { registered += 1 }
        let refusal = APIError.server(409, #"{"error":{"code":"tools_missing","message":"The app does not list update_plan@2."}}"#)
        mock.failOnce["plan"] = refusal
        await s.retryPlan()
        XCTAssertEqual(s.staleNote, AppStore.replanSetupNote(code: "tools_missing", message: nil, babyName: nil), "the first time: send it again")
        XCTAssertEqual(registered, 1)
        s.allowReplanNowForTesting()
        mock.failOnce["plan"] = refusal
        await s.retryPlan()
        XCTAssertEqual(s.staleNote, "Update Lull to keep planning. The app does not list update_plan@2.")
        XCTAssertEqual(spoken.last, s.staleNote)
        // a plan that works clears it: a later tools_missing is a first time again
        s.allowReplanNowForTesting()
        await s.retryPlan()
        XCTAssertNil(s.staleNote)
        // stale again (a shifted plan and failed pulls, as at the start), then tools_missing once more
        shift(mock)
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.refresh(); await s.refresh()
        mock.failAlways["snapshot"] = nil
        s.allowReplanNowForTesting()
        mock.failOnce["plan"] = refusal
        await s.retryPlan()
        XCTAssertEqual(s.staleNote, AppStore.replanSetupNote(code: "tools_missing", message: nil, babyName: nil), "a first time again")
        XCTAssertEqual(registered, 2, "and the list is sent again")
    }

    func testTheUpdateNoteWithoutAServerMessage() {
        XCTAssertEqual(AppStore.replanUpdateNote(message: nil), "Update Lull to keep planning.")
        XCTAssertEqual(AppStore.replanUpdateNote(message: "  "), "Update Lull to keep planning.")
    }

    func testOfflineSaysSoAndMakesNoModelCall() async throws {
        let (s, mock) = try await makeStale()
        mock.offline = true
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [])
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote)
        XCTAssertTrue(s.planStaleShown)
        XCTAssertEqual(spoken, [AppStore.replanOfflineNote])
    }

    // MARK: One at a time

    func testAPullWhileTryAgainRunsJoinsIt() async throws {
        let (s, mock) = try await makeStale()
        var release: CheckedContinuation<Void, Never>?
        let entered = expectation(description: "the re-plan is running")
        mock.onPlan = { entered.fulfill(); await withCheckedContinuation { release = $0 } }
        let first = Task { await s.retryPlan() }
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertTrue(s.replanning); XCTAssertTrue(s.isPlanning, "the planning light is on")
        let pull = Task { await s.pullToRefresh() }
        let again = Task { await s.retryPlan() }
        try await Task.sleep(for: .milliseconds(100))
        release?.resume()
        await first.value; await pull.value; await again.value
        XCTAssertEqual(mock.planReasons, ["manual"], "one model call")
        XCTAssertFalse(s.replanning)
        XCTAssertEqual(spoken, ["Plan refreshed."], "announced once")
    }

    func testARepeatedTapRightAfterIsDebounced() async throws {
        let (s, mock) = try await makeStale()
        mock.failOnce["plan"] = .server(503, "unavailable")
        await s.retryPlan()
        await s.retryPlan()   // straight after: ignored
        XCTAssertEqual(mock.planReasons, [], "one attempt (it failed), no second call")
        XCTAssertEqual(s.replanAttempts, 1)
    }

    // MARK: Two failures in a row (#105)

    func testOneFailureThenASuccessNeverShowsTheLine() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertTrue(s.planStaleShown, "the plan may be old")
        XCTAssertFalse(s.staleLineShown, "but one blip shows no line")
        XCTAssertNil(s.staleNote)
        await s.refresh()
        XCTAssertFalse(s.staleLineShown)
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertFalse(s.staleLineShown, "a failure after a success counts from one again")
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertTrue(s.staleLineShown, "two in a row: the line")
    }

    /// At most one quiet line: while the stale line shows, the offline line steps aside; offline, the stale line's note says so.
    func testWhileStaleOnlyTheStaleLineShowsAndOfflineIsItsNote() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        XCTAssertFalse(s.offlineLineShown); XCTAssertNil(s.staleNote)
        mock.offline = true
        await s.refresh(); await s.refresh()   // two failed pulls in a row, offline
        XCTAssertTrue(s.staleLineShown)
        XCTAssertFalse(s.offlineLineShown, "the stale line shows instead")
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote, "its note says offline, before any tap")
        // a server error (not offline): the plain stale line, no note until a Try again fails
        mock.offline = false
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.refresh(); await s.refresh()
        XCTAssertTrue(s.staleLineShown); XCTAssertFalse(s.offlineLineShown)
        XCTAssertNil(s.staleNote)
        mock.failAlways["snapshot"] = nil
        await s.refresh()
        XCTAssertFalse(s.planStaleShown); XCTAssertFalse(s.staleLineShown); XCTAssertNil(s.staleNote)
    }

    // MARK: Minors

    /// On its way: the planning light (`updating`) stays on until the replanAt pull brings the plan, then goes off.
    func testOnItsWayTheLightGoesOffWhenTheReplanAtPullBringsThePlan() async throws {
        let (s, mock) = try await makeStale()
        // a short real wait: with none, the pulls (all still answering `replanAt`) run back to back before `retryPlan` returns, the chain
        // gives up at its cap and the light goes off before it can be checked
        s.replanPullDelay = 0.5
        mock.replanAt = now   // the pull's answer: the server is planning
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "no forced turn")
        XCTAssertTrue(s.updating, "the light is on for the plan on its way")
        mock.replanAt = nil   // the GET /plan answer has the plan, nothing more on its way
        let deadline = Date().addingTimeInterval(5)
        while s.updating && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(mock.planPulls, 1, "the replanAt pull ran")
        XCTAssertFalse(s.updating, "and the light went off")
        XCTAssertFalse(s.isPlanning)
    }

    /// No plan at all after a pull that worked: ask for one (not "Plan refreshed.").
    func testWithNoPlanAtAllAPullThatWorksAsksForOne() async throws {
        let (s, mock) = try await makeStale(seed: false)
        XCTAssertNil(s.plan)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertNotNil(s.plan)
        XCTAssertEqual(spoken, ["Plan refreshed."], "said once the plan came")
    }

    /// Returning with an old plan shows the planning light (`updating`) rather than `planStale` while the first pull runs,
    /// and clears both once the pull succeeds.
    func testReturningWithAnOldPlanShowsPlanningLightNotStaleWhilePullRuns() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        s.markStaleForTesting()
        let started = expectation(description: "snapshot started")
        var release: CheckedContinuation<Void, Never>?
        mock.onSnapshot = {
            started.fulfill()
            await withCheckedContinuation { release = $0 }
        }
        let task = Task { await s.refresh(showPlanning: true) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(s.isPlanning, "planning light on while first pull runs")
        XCTAssertEqual(PlanningIndicator.mode(planning: s.isPlanning, reduceMotion: false, visible: true), .shimmer)
        XCTAssertEqual(PlanningIndicator.labelText, "Updating plan…")
        XCTAssertFalse(s.planStaleShown, "no stale state while foreground pull runs")
        release?.resume()
        await task.value
        XCTAssertFalse(s.isPlanning, "light goes off once pull works")
        XCTAssertFalse(s.planStaleShown, "no stale state after a fresh pull")
    }

    /// When the backend fails on an old plan, the planning light stays on with no `planRetry` / banner interruption.
    func testWhenBackendFailsOnOldPlanPlanningLightStaysWithNoRetryBanner() async throws {
        let (s, mock) = try await makeStore()
        s.retryWait = { _ in try await Task.sleep(for: .seconds(3600)) }
        await s.refresh()
        s.markStaleForTesting()
        mock.offline = true
        await s.refresh(showPlanning: true)
        XCTAssertTrue(s.isPlanning, "planning light stays on after the pull fails")
        XCTAssertEqual(PlanningIndicator.mode(planning: s.isPlanning, reduceMotion: false, visible: true), .shimmer)
        XCTAssertEqual(PlanningIndicator.labelText, "Updating plan…")
        XCTAssertFalse(s.replanning)
        s.pauseRetries()
    }
}
