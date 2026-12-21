import SwiftData
import XCTest
@preconcurrency import UserNotifications
@testable import Lull

/// LUL-108 r4: the store's `pulledThisForeground` flag (the hint trusts the plan only after this foreground's good pull), and the hint's
/// wiring to LUL-81's bottle card.
@MainActor final class RemindersHintStoreTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow = Date()
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
    let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func make(seed: Bool = true) throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: seed)
        mock.calendar = cal
        mock.baby = theo
        mock.addBaby(mia, awakeDay: true)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.r108.\(UUID().uuidString)")!)
        return (store, mock)
    }

    // MARK: S1 the flag
    func testFalseAtLaunch() throws {
        let (store, _) = try make()
        XCTAssertFalse(store.pulledThisForeground)
    }
    func testTrueAfterAGoodForegroundPull() async throws {
        let (store, _) = try make()
        await store.refresh(showPlanning: true)
        XCTAssertTrue(store.pulledThisForeground)
    }
    func testAPullWithoutShowPlanningDoesNotSetIt() async throws {
        let (store, _) = try make()
        await store.refresh()
        XCTAssertFalse(store.pulledThisForeground, "only the launch / coming-back pull counts")
    }
    func testFalseAfterAFailedPull() async throws {
        let (store, mock) = try make()
        await store.refresh(showPlanning: true)
        XCTAssertTrue(store.pulledThisForeground)
        mock.offline = true
        await store.refresh(showPlanning: true)
        XCTAssertTrue(store.planNotRefreshed)
        XCTAssertFalse(store.pulledThisForeground)
    }
    func testFalseAfterPauseRetries() async throws {
        let (store, _) = try make()
        await store.refresh(showPlanning: true)
        store.pauseRetries()
        XCTAssertFalse(store.pulledThisForeground, "a pull from before the app left the foreground is not this foreground's")
    }
    func testAPullThatEndsWhileInTheBackgroundDoesNotSetIt() async throws {
        let (store, mock) = try make()
        mock.onSync = { [weak mock] in mock?.onSync = nil; store.pauseRetries() }
        await store.refresh(showPlanning: true)
        XCTAssertFalse(store.pulledThisForeground)
        await store.resumeRetries()
        await store.refresh(showPlanning: true)
        XCTAssertTrue(store.pulledThisForeground, "the next foreground's pull counts again")
    }
    func testFalseAfterSwitchBaby() async throws {
        let (store, _) = try make()
        await store.refresh(showPlanning: true)
        XCTAssertTrue(store.pulledThisForeground)
        store.switchBaby(to: mia.id)
        XCTAssertFalse(store.pulledThisForeground, "the other baby's cached plan is not a fresh one")
    }
    func testFalseAfterAnAbandonedPull() async throws {
        let (store, mock) = try make()
        mock.onSync = { [weak mock] in mock?.onSync = nil; store.switchBaby(to: self.mia.id) }
        await store.refresh(showPlanning: true)
        XCTAssertFalse(store.pulledThisForeground, "the pull that ended belongs to the old epoch")
    }
    func testFalseAfterSignOut() async throws {
        let (store, _) = try make()
        await store.refresh(showPlanning: true)
        store.wipeLocal()
        XCTAssertFalse(store.pulledThisForeground)
    }

    // MARK: M1 the bottle card wins
    func hintModel(auth: UNAuthorizationStatus = .denied) async -> RemindersHintModel {
        let m = RemindersHintModel(defaults: UserDefaults(suiteName: "lull.r108h.\(UUID().uuidString)")!, clock: { self.clockNow },
                                   authStatus: { auth }, requestPermission: { false }, registerForPush: {}, openSettings: {})
        await m.refresh()
        return m
    }
    func bottle() -> EventDTO {
        let t = clockNow.addingTimeInterval(-4 * 60)
        return EventDTO(id: "b0000000-0000-4000-8000-000000000108", type: EventKind.bottle, start: t, end: t,
                        payload: ["milk": "formula", "offeredMl": .number(120), "takenMl": .number(120)], updatedAt: t)
    }
    func testTheHintShowsWithNoBottleCard() async throws {
        let (store, _) = try make()
        await store.refresh(showPlanning: true)
        let hint = await hintModel()
        XCTAssertNil(store.bottleFollowUp(now: store.now))
        XCTAssertEqual(RemindersHintCard.decision(store: store, hint: hint, billingBanner: false, freePill: false), .standard,
                       "control: a limit within 3 h, permission off, nothing else showing")
    }
    func testTheHintYieldsToTheBottleFollowUpCard() async throws {
        let (store, mock) = try make()
        mock.serverUpsert(bottle())
        await store.refresh(showPlanning: true)
        let hint = await hintModel()
        XCTAssertNotNil(store.bottleFollowUp(now: store.now), "the bottle card is up")
        XCTAssertEqual(RemindersHintCard.decision(store: store, hint: hint, billingBanner: false, freePill: false), .hidden,
                       "one notice at a time: the hint line does not show under the ring beside the bottle card")
    }
}
