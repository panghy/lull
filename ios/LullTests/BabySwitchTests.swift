import XCTest
import SwiftData
@testable import Lull

/// Switching on Home (the chip's menu, the toast with Undo), alerts that switch to their baby, and the silent sync push
/// pulling the babies it names.
@MainActor final class BabySwitchTests: XCTestCase {
    var cal = Calendar.current
    var clockNow = Date()
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
    let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func make() async throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.calendar = cal
        mock.baby = theo
        mock.addBaby(mia, awakeDay: true)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.switch.\(UUID().uuidString)")!)
        await store.refresh()
        return (store, mock)
    }

    // MARK: The switcher

    func testEachBabysStateComesFromItsOwnCache() async throws {
        let (store, _) = try await make()
        await store.pullOther(mia.id)
        XCTAssertEqual(store.homeModel(forBaby: mia.id)?.phase, .awake)
        XCTAssertEqual(BabySwitcher.stateText(store.homeModel(forBaby: mia.id), now: clockNow), "Awake · 42 min")
        XCTAssertEqual(store.homeModel(forBaby: theo.id)?.phase, store.home.phase)
    }

    func testTheStateTextSaysAsleepOrAwakeAndHowLong() {
        let asleep = HomeModel.make(events: [EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-46 * 60))], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(BabySwitcher.stateText(asleep, now: clockNow), "Asleep · 46 min")
        let stir = EventDTO(type: EventKind.stir, start: clockNow.addingTimeInterval(-60), payload: ["level": "stirring"])
        let stirring = HomeModel.make(events: [EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-50 * 60)), stir], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(BabySwitcher.stateText(stirring, now: clockNow), "Asleep · 50 min", "stirring is asleep: how long since the sleep began")
        XCTAssertNil(BabySwitcher.stateText(nil, now: clockNow), "never pulled: nothing said")
        let unknown = HomeModel.make(events: [], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(BabySwitcher.stateText(unknown, now: clockNow), "Awake")
    }

    func testTheToastUndoesTheSwitch() async throws {
        let (store, _) = try await make()
        var toast = BabySwitcher.switchTo(mia.id, store: store)
        XCTAssertEqual(store.currentBabyID, mia.id)
        XCTAssertEqual(toast?.text, "Now showing Mia")
        XCTAssertTrue(toast?.visible(at: clockNow) == true)
        XCTAssertFalse(toast?.visible(at: clockNow.addingTimeInterval(5.1)) == true, "for 5 seconds")
        toast?.undo(store)
        XCTAssertEqual(store.currentBabyID, theo.id)
        toast = BabySwitcher.switchTo(theo.id, store: store)
        XCTAssertNil(toast, "the baby on screen: nothing to switch")
    }

    // MARK: Alerts

    func testTappingAnAlertShowsItsBaby() async throws {
        let (store, _) = try await make()
        await store.openBaby(fromAlert: ["babyId": mia.id.uppercased()])
        XCTAssertEqual(store.currentBabyID, mia.id)
        await store.openBaby(fromAlert: [:])
        XCTAssertEqual(store.currentBabyID, mia.id, "an alert without a baby changes nothing")
    }

    func testAnAlertForABabyThisPhoneDoesNotKnowYetReadsTheListFirst() async throws {
        let (store, mock) = try await make()
        let ava = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b3", name: "Ava", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "she")
        mock.addBaby(ava)
        await store.openBaby(fromAlert: ["babyId": ava.id])
        XCTAssertEqual(store.currentBabyID, ava.id)
        await store.openBaby(fromAlert: ["babyId": "9b1d2c3e-0000-4000-8000-0000000000ff"])
        XCTAssertEqual(store.currentBabyID, ava.id, "a removed baby: stay")
    }

    func testANotificationButtonActsForThePushsBaby() async throws {
        let (store, mock) = try await make()
        store.switchBaby(to: mia.id); await store.refresh()
        store.switchBaby(to: theo.id); await store.refresh()
        // Mia asleep, on the server
        let sleep = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-90 * 60), payload: ["location": "crib"], updatedAt: clockNow)
        mock.serverUpsert(sleep, baby: mia.id)
        let before = mock.pushHeaders.count
        await store.handleNotificationAction("WAKING_NOW", category: "WAKE", userInfo: ["babyId": mia.id, "sleepId": sleep.id, "decisionId": "nap-2:should_wake_by"])
        await store.flush()
        let pushes = Array(mock.pushHeaders.dropFirst(before)) + []
        let patched = mock.patchRequests.filter { $0.id == sleep.id }
        XCTAssertFalse(patched.isEmpty || pushes.isEmpty, "the sleep ended and the decision was logged")
        XCTAssertEqual(Set(pushes.map(\.baby)), [mia.id], "with Mia's header, though Theo was on screen")
        XCTAssertNotNil(mock.events(of: mia.id).first { $0.id == sleep.id }?.end)
        XCTAssertTrue(mock.events(of: mia.id).contains { $0.type == EventKind.decision })
        XCTAssertFalse(mock.events(of: theo.id).contains { $0.type == EventKind.decision })
    }

    func testAButtonForABabyThisPhoneCannotShowWritesNothing() async throws {
        let (store, mock) = try await make()
        let open = store.log(EventKind.sleep, start: clockNow.addingTimeInterval(-50 * 60), payload: ["location": "crib"])
        await store.flush()
        let pendingBefore = store.pendingCount
        mock.offline = true   // a baby added on another phone: the list cannot be read
        await store.handleNotificationAction("WAKING_NOW", category: "WAKE",
                                             userInfo: ["babyId": "9b1d2c3e-0000-4000-8000-0000000000b9", "decisionId": "nap-2:should_wake_by"])
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertNil(store.event(id: open.id)?.end, "Theo's sleep was not ended for another baby's alert")
        XCTAssertFalse(store.events.contains { $0.type == EventKind.decision }, "no decision logged for Theo")
        XCTAssertEqual(store.pendingCount, pendingBefore, "nothing queued")
        mock.offline = false
        await store.handleNotificationAction("WAKING_NOW", category: "WAKE", userInfo: ["babyId": theo.id])
        XCTAssertNotNil(store.event(id: open.id)?.end, "the baby on screen's own alert still acts")
    }

    // MARK: The phone's backup alerts

    func testBackupAlertsLeadWithTheNameAndCarryTheBabyWhenTheFamilyHasSeveral() {
        func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
        let g = Gradient(mustDownBy: t(15, 10), shouldWakeBy: t(16), mustWakeBy: t(16, 30))
        let p = PlanDTO(rows: [PlanRow(id: "n", kind: "nap", earliest: t(14), likely: t(14, 30), latest: t(15), gradient: g)], dayStart: t(7), createdAt: t(7))
        let n = LocalNudges()
        n.calendar = cal
        n.baby = { BabyRef(name: "Mia", pronoun: .she) }
        XCTAssertTrue(n.points(plan: p, events: [], now: t(12)).map(\.title).contains("Wake Mia now"), "one baby: as before")
        n.severalBabies = { true }
        n.babyID = { self.mia.id }
        let titles = n.points(plan: p, events: [], now: t(12)).map(\.title)
        XCTAssertTrue(titles.contains("Mia: Put her down now"), "\(titles)")
        XCTAssertTrue(titles.contains("Mia: Wake her now"))
        XCTAssertTrue(titles.contains { $0.hasPrefix("Mia: Wake her by") })
        let req = n.requests(plan: p, events: [], now: t(12)).first
        XCTAssertEqual(req?.content.userInfo["babyId"] as? String, mia.id, "a tap or a button acts for Mia")
    }

    // MARK: The silent sync push

    func testASyncPushPullsTheBabiesItNamesAndTheListWhenBabiesChanged() async throws {
        let (store, mock) = try await make()
        let note = EventDTO(type: EventKind.note, start: clockNow, payload: ["text": "from the other phone"], updatedAt: clockNow)
        mock.serverUpsert(note, baby: mia.id)
        let ava = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b3", name: "Ava", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "she")
        mock.addBaby(ava)
        let syncsBefore = mock.syncRequests.count
        await store.handleSyncPush(["kind": "sync", "babyIds": [mia.id], "babiesChanged": true])
        XCTAssertEqual(store.babies.map(\.name), ["Theo", "Mia", "Ava"], "the list was read again")
        XCTAssertTrue(store.events(ofBaby: mia.id).contains { $0.id == note.id }, "Mia's cache has the other phone's note")
        XCTAssertFalse(store.events.contains { $0.id == note.id }, "and Theo's screen does not")
        XCTAssertEqual(mock.syncRequests.count - syncsBefore, 1, "Theo was not named: only Mia was pulled")
    }

    func testASyncPushForTheBabyOnScreenRefreshesIt() async throws {
        let (store, mock) = try await make()
        let note = EventDTO(type: EventKind.note, start: clockNow, payload: ["text": "hi"], updatedAt: clockNow)
        mock.serverUpsert(note, baby: theo.id)
        await store.handleSyncPush(["kind": "sync", "babyIds": [theo.id]])
        XCTAssertNotNil(store.event(id: note.id))
    }

    func testASyncPushWithoutBabyIdsRefreshesTheBabyOnScreen() async throws {
        let (store, mock) = try await make()
        let note = EventDTO(type: EventKind.note, start: clockNow, payload: ["text": "old server"], updatedAt: clockNow)
        mock.serverUpsert(note, baby: theo.id)
        await store.handleSyncPush(["kind": "sync"])
        XCTAssertNotNil(store.event(id: note.id))
    }
}
