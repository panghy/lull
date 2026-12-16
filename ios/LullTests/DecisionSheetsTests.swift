import XCTest
import SwiftData
@testable import Lull

/// Decisions: "Putting down", "Waking now" and "Feeding" open the normal sheets and log only on confirm; a decision is shown as a plain
/// question and answer, never as ids or keys.
@MainActor final class DecisionSheetsTests: XCTestCase {
    var cal = Calendar.current
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func makeStore(decision: Bool = true) throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, decision: decision)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal), mock)
    }

    func action(_ choice: String, _ label: String) -> DecisionAction { DecisionAction(id: "a-" + choice, label: label, choice: choice) }
    func overduePrompt() -> DecisionDTO {
        DecisionDTO(id: "nap-3:must_down_by", text: "Time to put Arden down.", actions: [action("putting_down", "Putting down"), action("ten_more", "10 more min")], deadline: nil)
    }
    func decisions(_ s: AppStore) -> [EventDTO] { s.events.filter { $0.type == EventKind.decision } }

    // MARK: the sheets

    func testPuttingDownOpensTheSleepSheetAndLogsNothingYet() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(overduePrompt())
        let follow = store.choose(action("putting_down", "Putting down"))
        guard case .asleep? = follow else { return XCTFail("expected the sleep sheet, got \(String(describing: follow))") }
        XCTAssertTrue(store.events.filter { $0.type == EventKind.sleep }.isEmpty, "no sleep until the parent confirms")
        XCTAssertTrue(decisions(store).isEmpty)
        XCTAssertNotNil(store.decision, "the banner stays until it is answered")
    }

    func testConfirmingTheSleepLogsTheSleepAndTheDecisionAtTheChosenTime() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(overduePrompt())
        store.choose(action("putting_down", "Putting down"))
        let earlier = clockNow.addingTimeInterval(-10 * 60)   // she forgot to log it ten minutes ago
        var c = SleepConfirm.asleep(now: clockNow, location: "crib"); c.start = earlier
        XCTAssertNotNil(store.confirm(c))
        let d = try XCTUnwrap(decisions(store).first)
        XCTAssertEqual(d.start, earlier)
        XCTAssertEqual(d.payload["choice"]?.stringValue, "putting_down")
        XCTAssertEqual(d.payload["question"]?.stringValue, "Time to put Arden down.")
        XCTAssertEqual(d.payload["answer"]?.stringValue, "Putting down")
        XCTAssertNil(store.decision, "answered")
        XCTAssertNil(store.pendingDecision)
    }

    func testCancellingTheSheetKeepsTheBannerAndLogsNoDecision() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(overduePrompt())
        store.choose(action("putting_down", "Putting down"))
        store.cancelPendingDecision()
        XCTAssertNotNil(store.decision)
        XCTAssertTrue(decisions(store).isEmpty)
        // a later, unrelated Asleep does not log the decision
        store.confirm(SleepConfirm.asleep(now: clockNow, location: "crib"))
        XCTAssertTrue(decisions(store).isEmpty)
    }

    func testWakingNowOpensTheWakeSheetForTheOpenSleep() async throws {
        let (store, _) = try makeStore(decision: false)
        let s = store.log(EventKind.sleep, start: clockNow.addingTimeInterval(-50 * 60))
        store.setDecisionForTesting(DecisionDTO(id: "nap-2:should_wake_by", text: "Wake Arden by 3:00.", actions: [action("waking_now", "Waking now")], deadline: nil))
        guard case .awake(let c)? = store.choose(action("waking_now", "Waking now")) else { return XCTFail("expected the wake sheet") }
        XCTAssertEqual(c.sleepID, s.id)
        XCTAssertNil(store.event(id: s.id)?.end, "still asleep until confirmed")
        store.confirm(c)
        XCTAssertNotNil(store.event(id: s.id)?.end)
        XCTAssertEqual(decisions(store).first?.payload["choice"]?.stringValue, "waking_now")
    }

    func testFeedingOpensTheFeedSheetAndTheFirstFeedLogsTheDecision() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(DecisionDTO(id: "r1:dream_feed", text: "Dream feed?", actions: [action("feeding", "Feeding"), action("skip", "Skip")], deadline: nil))
        guard case .feed? = store.choose(action("feeding", "Feeding")) else { return XCTFail("expected the feed sheet") }
        XCTAssertTrue(store.events.filter { $0.type == EventKind.breast }.isEmpty)
        store.startFeed(side: "left", at: clockNow)
        XCTAssertEqual(decisions(store).count, 1)
        XCTAssertEqual(decisions(store).first?.payload["answer"]?.stringValue, "Feeding")
    }

    func testTheOtherChoicesAreLoggedAtOnce() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(overduePrompt())
        XCTAssertNil(store.choose(action("ten_more", "10 more min")))
        XCTAssertEqual(decisions(store).first?.payload["answer"]?.stringValue, "10 more min")
        XCTAssertNotEqual(store.homeDecision(now: clockNow)?.id, "nap-3:must_down_by", "hidden for 10 minutes")
        XCTAssertEqual(store.homeDecision(now: clockNow.addingTimeInterval(10 * 60 + 1))?.id, "nap-3:must_down_by", "then back")
    }

    func testNotificationButtonsStillLogDirectly() async throws {
        let (store, _) = try makeStore(decision: false)
        await store.handleNotificationAction("PUTTING_DOWN", category: NudgeCategory.putDown, userInfo: ["decisionId": "nap-3:must_down_by"])
        XCTAssertEqual(store.home.phase, .asleep)
        let d = try XCTUnwrap(decisions(store).first)
        XCTAssertEqual(DecisionText.answer(d), "Putting down")
        XCTAssertEqual(DecisionText.question(d, baby: BabyRef(name: "Arden", pronoun: .he)), "Put Arden down?")
    }

    // MARK: plain words

    func testAnOldDecisionGetsPlainWords() {
        let baby = BabyRef(name: "Arden", pronoun: .he)
        func e(_ choice: String, _ prompt: String?) -> EventDTO {
            var p: [String: JSONValue] = ["choice": .string(choice)]; if let prompt { p["promptId"] = .string(prompt) }
            return EventDTO(type: EventKind.decision, start: Date(), payload: p)
        }
        XCTAssertEqual(DecisionText.answer(e("ten_more", nil)), "10 more minutes")
        XCTAssertEqual(DecisionText.answer(e("waking_now", nil)), "Wake now")
        XCTAssertEqual(DecisionText.answer(e("let_sleep", nil), baby: baby), "Let him sleep")
        XCTAssertEqual(DecisionText.answer(e("let_sleep", nil), baby: BabyRef(name: nil, pronoun: .she)), "Let her sleep")
        XCTAssertEqual(DecisionText.answer(e("let_sleep", nil)), "Let them sleep")
        XCTAssertEqual(DecisionText.answer(e("putting_down", nil)), "Putting down")
        XCTAssertEqual(DecisionText.answer(e("not_tired", nil)), "Not tired")
        XCTAssertEqual(DecisionText.answer(e("feeding", nil)), "Feeding")
        XCTAssertEqual(DecisionText.answer(e("skip", nil)), "Skip")
        XCTAssertEqual(DecisionText.answer(e("something_new", nil)), "Something new", "an unknown key is still words")
        XCTAssertEqual(DecisionText.question(e("ten_more", "nap-3:should_wake_by"), baby: baby), "Wake Arden?")
        XCTAssertEqual(DecisionText.question(e("ten_more", "nap-3:must_down_by"), baby: baby), "Put Arden down?")
        XCTAssertEqual(DecisionText.question(e("skip", "x:dream_feed"), baby: baby), "Feed Arden?")
        XCTAssertEqual(DecisionText.question(e("waking_now", nil), baby: BabyRef(name: nil, pronoun: .she)), "Wake her?")
    }

    func testNoDecisionStringShowsAnIdOrAKey() throws {
        let baby = BabyRef(name: "Arden", pronoun: .he)
        let uuid = UUID().uuidString.lowercased()
        let e = EventDTO(type: EventKind.decision, start: Date(), payload: [
            "choice": "ten_more", "promptId": "nap-3:should_wake_by", "sleepId": .string(uuid), "category": "WAKE"])
        let shown = [EventText.title(e), EventText.detail(e), DecisionText.question(e, baby: baby), DecisionText.answer(e)] + DecisionDetail.lines(for: e, baby: baby, now: Date()).map(\.value)
        for s in shown {
            XCTAssertFalse(DecisionText.looksLikeAnId(s), "\"\(s)\" looks like an id or a key")
            XCTAssertFalse(s.contains(uuid))
            for bad in ["promptId", "sleepId", "choice", "category", "nap-3", "should_wake_by", "ten_more"] { XCTAssertFalse(s.contains(bad), "\"\(s)\" shows \(bad)") }
        }
        XCTAssertEqual(EventText.title(e, baby: baby), "Wake Arden?", "the Log row is the question")
        XCTAssertEqual(EventText.detail(e), "10 more minutes", "and the answer")
    }

    func testTheOtherPlainTypesShowNoKeysEither() {
        let cases: [(String, [String: JSONValue], String, String)] = [(EventKind.cue, ["kind": "yawning"], "Cue", "Yawning"), (EventKind.stir, ["level": "light"], "Stir", "Light"),
                                                                       (EventKind.status, ["kind": "teething"], "Status", "Teething")]
        for (type, payload, label, value) in cases {
            let lines = EventText.plainLines(EventDTO(type: type, start: Date(), payload: payload))
            XCTAssertEqual(lines.map(\.label), [label]); XCTAssertEqual(lines.map(\.value), [value])
        }
    }

    // MARK: a sleep change hides the sleep decisions

    func wakeDecision() -> DecisionDTO {
        DecisionDTO(id: "nap-2:should_wake_by", text: "Wake Arden by 3:00.", actions: [action("waking_now", "Waking now"), action("ten_more", "10 more min"), action("let_sleep", "Let sleep")], deadline: nil)
    }
    func dreamDecision() -> DecisionDTO {
        DecisionDTO(id: "r1:dream_feed", text: "Dream feed?", actions: [action("feeding", "Feeding"), action("skip", "Skip")], deadline: nil)
    }

    func testEachSleepChangeHidesASleepDecisionForGood() async throws {
        for change in ["asleep", "awake", "stirring"] {
            let (store, _) = try makeStore(decision: false)
            let open = change == "asleep" ? nil : store.log(EventKind.sleep, start: clockNow.addingTimeInterval(-50 * 60))
            store.setDecisionForTesting(wakeDecision())
            switch change {
            case "asleep": store.confirm(SleepConfirm.asleep(now: clockNow, location: "crib"))
            case "awake": store.confirm(try XCTUnwrap(SleepConfirm.awake(sleep: try XCTUnwrap(open), now: clockNow)))
            default: store.logStir(sleepID: open?.id)
            }
            XCTAssertNil(store.decision, "\(change): the sleep decision is gone at once")
            store.setDecisionForTesting(wakeDecision())   // the next pull brings the same prompt again
            await store.refresh()
            XCTAssertNil(store.decision, "\(change): answered locally, so a pull does not bring it back")
        }
    }

    func testAFeedDecisionStaysWhenSleepChanges() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(dreamDecision())
        store.confirm(SleepConfirm.asleep(now: clockNow, location: "crib"))
        XCTAssertEqual(store.decision?.id, "r1:dream_feed")
    }

    func testSleepControlsAreLockedWhileThePlanUpdatesForAtMost15Seconds() async throws {
        let (store, _) = try makeStore(decision: false)
        XCTAssertFalse(store.sleepControlsLocked(now: clockNow), "nothing changed")
        store.logStir(sleepID: nil)
        XCTAssertTrue(store.isPlanning)
        XCTAssertTrue(store.sleepControlsLocked(now: clockNow))
        XCTAssertTrue(store.sleepControlsLocked(now: clockNow.addingTimeInterval(14)))
        XCTAssertFalse(store.sleepControlsLocked(now: clockNow.addingTimeInterval(16)), "never longer than ~15 s")
    }

    func testAFeedChangeDoesNotLockTheSleepControls() async throws {
        let (store, _) = try makeStore(decision: false)
        store.log(EventKind.bottle, payload: ["offeredMl": 90])
        XCTAssertFalse(store.sleepControlsLocked(now: clockNow))
    }

    func testOnlyTheActionLoggedChoicesAreHiddenInTheTimeline() {
        func dec(_ choice: String?) -> EventDTO {
            EventDTO(id: "x", type: EventKind.decision, start: clockNow, payload: choice.map { ["choice": .string($0)] } ?? [:], updatedAt: clockNow)
        }
        for c in ["putting_down", "waking_now", "feeding"] { XCTAssertTrue(DecisionText.hidesInTimeline(dec(c)), c) }
        for c in ["ten_more", "let_sleep", "not_tired", "skip", "mystery"] { XCTAssertFalse(DecisionText.hidesInTimeline(dec(c)), c) }
        XCTAssertFalse(DecisionText.hidesInTimeline(dec(nil)))
        let bottle = EventDTO(id: "b", type: EventKind.bottle, start: clockNow, payload: ["choice": "feeding"], updatedAt: clockNow)
        XCTAssertFalse(DecisionText.hidesInTimeline(bottle), "only decisions")
    }

    func testHiddenDecisionsAreStillStored() async throws {
        let (store, _) = try makeStore(decision: false)
        store.setDecisionForTesting(overduePrompt())
        store.choose(action("putting_down", "Putting down"))
        XCTAssertNotNil(store.confirm(SleepConfirm.asleep(now: clockNow, location: "crib")))
        XCTAssertEqual(decisions(store).count, 1)
        store.applyDecision(choice: "feeding")
        XCTAssertEqual(decisions(store).count, 2)
    }
}
