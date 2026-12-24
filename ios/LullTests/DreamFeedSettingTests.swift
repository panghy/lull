import XCTest
import SwiftData
@testable import Lull

/// The baby's dream feed switch: on sends "open", off sends "off"; a baby with none shows off, and the key is sent only when the switch changed.
@MainActor final class DreamFeedSettingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c }()
    var clockNow = Date(timeIntervalSince1970: 1_800_000_000)
    /// The store's context needs its container alive for the whole test (a container that goes out of scope crashes the next fetch).
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")

    private func json(_ f: BabyFields) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: LullJSON.encoder.encode(f)) as? [String: Any])
    }
    private func baby(_ dream: DreamFeed?) -> BabyDTO { var b = theo; b.dreamFeed = dream; return b }

    // MARK: The baby and the request body

    func testTheBabyDecodesTheSettingAndToleratesAnOlderServerAndOddValues() throws {
        func decode(_ extra: String) throws -> BabyDTO {
            try LullJSON.decoder.decode(BabyDTO.self, from: Data(#"{"id":"b","name":"Mia","feedingTypes":[]\#(extra)}"#.utf8))
        }
        XCTAssertEqual(try decode(#","dreamFeed":"open""#).dreamFeed, .open)
        XCTAssertEqual(try decode(#","dreamFeed":"off""#).dreamFeed, .off)
        XCTAssertNil(try decode(#","dreamFeed":null"#).dreamFeed)
        XCTAssertNil(try decode("").dreamFeed, "an older server sends none")
        XCTAssertNil(try decode(#","dreamFeed":"sometimes""#).dreamFeed)
    }

    func testTheBodyCarriesOpenOrOffAndLeavesTheKeyOutOtherwise() throws {
        var f = BabyFields(name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: .she)
        XCTAssertNil(try json(f)["dreamFeed"], "untouched: no key (an older server would refuse it)")
        f.dreamFeed = .open
        XCTAssertEqual(try json(f)["dreamFeed"] as? String, "open")
        f.dreamFeed = .off
        XCTAssertEqual(try json(f)["dreamFeed"] as? String, "off")
    }

    // MARK: The draft

    func testABabyWithNoneShowsOffAndSendsNothingUntilTheSwitchChanges() {
        let d = BabyDraft(baby: baby(nil), now: clockNow, calendar: cal)
        XCTAssertFalse(d.dreamFeedOn, "null shows off")
        XCTAssertNil(d.fields(calendar: cal).dreamFeed)
    }

    func testSwitchingOnSendsOpenAndSwitchingBackSendsNothing() {
        var d = BabyDraft(baby: baby(nil), now: clockNow, calendar: cal)
        d.dreamFeedOn = true
        XCTAssertEqual(d.fields(calendar: cal).dreamFeed, .open)
        d.dreamFeedOn = false
        XCTAssertNil(d.fields(calendar: cal).dreamFeed, "back to what it was: nothing changed")
    }

    func testSwitchingOffASavedOpenSendsOffAndAnOffBabyShowsOff() {
        var d = BabyDraft(baby: baby(.open), now: clockNow, calendar: cal)
        XCTAssertTrue(d.dreamFeedOn)
        XCTAssertNil(d.fields(calendar: cal).dreamFeed, "untouched")
        d.dreamFeedOn = false
        XCTAssertEqual(d.fields(calendar: cal).dreamFeed, .off)
        let off = BabyDraft(baby: baby(.off), now: clockNow, calendar: cal)
        XCTAssertFalse(off.dreamFeedOn)
        XCTAssertNil(off.fields(calendar: cal).dreamFeed)
    }

    func testTheSwitchLabelFollowsThePronounAndTheCardKeepsItsTitle() {
        XCTAssertEqual(DreamFeedText.label(BabyRef(name: "Theo", pronoun: .he)), "Can dream feed him")
        XCTAssertEqual(DreamFeedText.label(BabyRef(name: "Mia", pronoun: .she)), "Can dream feed her")
        XCTAssertEqual(DreamFeedText.label(BabyRef(name: nil, pronoun: .they)), "Can dream feed them")
        XCTAssertEqual(DreamFeedText.cardTitle, "Dream feed")
        XCTAssertEqual(DreamFeedText.infoLabel, "About dream feeds")
    }

    func testEveryScreenThatMakesABabyStartsWithTheSwitchOff() {
        XCTAssertFalse(BabyDraft(now: clockNow, calendar: cal).dreamFeedOn, "a new baby: off")
        XCTAssertFalse(BabyDraft(baby: baby(nil), now: clockNow, calendar: cal).dreamFeedOn, "an existing baby with none: off")
        XCTAssertFalse(BabyDraft(baby: baby(.off), now: clockNow, calendar: cal).dreamFeedOn)
        XCTAssertTrue(BabyDraft(baby: baby(.open), now: clockNow, calendar: cal).dreamFeedOn, "only an existing baby's saved open shows on")
    }

    // MARK: The hint card

    func testTheHintUsesTheBabysPronoun() {
        XCTAssertEqual(DreamFeedText.explanation(BabyRef(name: "Theo", pronoun: .he)),
                       "A dream feed is a feed you give while he stays asleep, usually before your own bedtime, so his next stretch of sleep lasts longer. When it\u{2019}s on, Lull may plan one when it fits his nights. Night feeds still show when he wakes.")
        XCTAssertEqual(DreamFeedText.explanation(BabyRef(name: "Mia", pronoun: .she)),
                       "A dream feed is a feed you give while she stays asleep, usually before your own bedtime, so her next stretch of sleep lasts longer. When it\u{2019}s on, Lull may plan one when it fits her nights. Night feeds still show when she wakes.")
        XCTAssertEqual(DreamFeedText.explanation(BabyRef(name: nil, pronoun: .they)),
                       "A dream feed is a feed you give while they stay asleep, usually before your own bedtime, so their next stretch of sleep lasts longer. When it\u{2019}s on, Lull may plan one when it fits their nights. Night feeds still show when they wake.")
    }

    func testTheVerbAgreesWithThey() {
        XCTAssertEqual(BabyRef(name: nil, pronoun: .he).verb("stay"), "stays")
        XCTAssertEqual(BabyRef(name: nil, pronoun: .she).verb("wake"), "wakes")
        XCTAssertEqual(BabyRef(name: nil, pronoun: .they).verb("wake"), "wake")
    }

    // MARK: A new baby

    func testANewBabyCarriesTheSwitchOnlyWhenItWasTurnedOn() throws {
        let n = NewBaby(id: "i", name: "Ava", pronoun: .she, birthDate: "2026-11-17", dueDate: nil, feedingTypes: ["breast"])
        let none = try XCTUnwrap(JSONSerialization.jsonObject(with: LullJSON.encoder.encode(n)) as? [String: Any])
        XCTAssertNil(none["dreamFeed"])
        var on = n; on.dreamFeed = .open
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: LullJSON.encoder.encode(on)) as? [String: Any])
        XCTAssertEqual(o["dreamFeed"] as? String, "open")
    }

    func addModel(_ store: AppStore, _ mock: MockAPIClient) -> OnboardingModel {
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() }, adding: true)
        m.baby.name = "Ava"; m.baby.pronoun = .she; m.baby.birthDate = Date(timeIntervalSince1970: 1_790_000_000); m.baby.feeding = ["breast"]
        return m
    }

    func testAddingABabyAlwaysSendsTheValueOffByDefault() async throws {
        let (store, mock) = try await make()
        let m = addModel(store, mock)
        XCTAssertFalse(m.baby.dreamFeedOn, "off by default")
        _ = await m.saveBaby()
        XCTAssertEqual(mock.otherBabies.last?.dreamFeed, .off, "the create body carries off, so the setup chat does not ask")
    }

    func testAddingABabyWithTheSwitchOnCreatesItWithOpen() async throws {
        let (store, mock) = try await make()
        let m = addModel(store, mock)
        m.baby.dreamFeedOn = true
        _ = await m.saveBaby()
        XCTAssertEqual(mock.otherBabies.last?.dreamFeed, .open)
    }

    func testTheFirstRunBabySendsNoDreamFeedKeyBecauseTheSetupChatAsks() async throws {
        let (store, mock) = try await make()
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.baby.name = "Mika"; m.baby.pronoun = .she; m.baby.birthDate = Date(timeIntervalSince1970: 1_790_000_000); m.baby.feeding = ["breast"]
        XCTAssertFalse(m.adding, "first-run onboarding sets showsDreamFeed = model.adding == false (hides dreamFeedToggle and dreamFeedInfo)")
        XCTAssertFalse(m.baby.dreamFeedOn)
        _ = await m.saveBaby()
        XCTAssertNil(mock.baby.dreamFeed, "nothing sent: the server's dream feed question in the setup chat decides")
    }

    // MARK: The card

    func make() async throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal; mock.baby = theo
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        await store.refresh()
        return (store, mock)
    }

    func testOnSavesOpenAndTheCardShowsItAgain() async throws {
        let (store, mock) = try await make()
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        XCTAssertFalse(card.changed)
        card.draft.dreamFeedOn = true
        XCTAssertTrue(card.changed, "Save is on")
        let ok = await card.save()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.allBabies.first?.dreamFeed, .open, "the server has open")
        XCTAssertEqual(store.babies.first?.dreamFeed, .open)
        let again = BabyCardModel(baby: try XCTUnwrap(store.babies.first), store: store, api: mock, calendar: cal)
        XCTAssertTrue(again.draft.dreamFeedOn)
        XCTAssertFalse(again.changed)
    }

    func testOffSavesOffAndAnUntouchedSwitchSendsNoKey() async throws {
        let (store, mock) = try await make()
        var card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeedOn = true
        _ = await card.save()
        card = BabyCardModel(baby: try XCTUnwrap(store.babies.first), store: store, api: mock, calendar: cal)
        card.draft.dreamFeedOn = false
        _ = await card.save()
        XCTAssertEqual(store.babies.first?.dreamFeed, .off, "off is saved as off, not cleared")
        XCTAssertEqual(mock.allBabies.first?.dreamFeed, .off)
        // another edit with the switch untouched leaves the setting alone
        card = BabyCardModel(baby: try XCTUnwrap(store.babies.first), store: store, api: mock, calendar: cal)
        card.draft.name = "Theodore"
        _ = await card.save()
        XCTAssertEqual(mock.allBabies.first?.dreamFeed, .off)
    }

    func testAnEditWithoutTouchingTheSwitchLeavesNoneAsNone() async throws {
        let (store, mock) = try await make()
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.name = "Theodore"
        _ = await card.save()
        XCTAssertNil(mock.allBabies.first?.dreamFeed, "the server still has none: only a changed switch is sent")
    }

    func testOfflineTheSaveSaysSoAndTheSwitchStaysOn() async throws {
        let (store, mock) = try await make()
        mock.failOnce["baby"] = .offline
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeedOn = true
        let ok = await card.save()
        XCTAssertFalse(ok)
        XCTAssertNotNil(card.error)
        XCTAssertTrue(card.draft.dreamFeedOn)
        XCTAssertTrue(card.changed)
    }

    // MARK: The re-plan after the switch (server #180)

    /// Changing the switch: the server answers with `replanAt` and plans again; the phone shows the planning light and pulls the plan after
    /// that time, as after an event write.
    func testTheSwitchsReplanAtShowsThePlanningLightAndPullsThePlan() async throws {
        let (store, mock) = try await make()
        store.replanPullDelay = 0.05
        mock.dreamFeedReplanIn = 0.1
        let pulls = mock.planPulls
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeedOn = true
        let saved = await card.save(); XCTAssertTrue(saved)
        XCTAssertTrue(store.isPlanning, "the planning light, as after a write")
        try? await Task.sleep(for: .seconds(0.6))
        XCTAssertGreaterThan(mock.planPulls, pulls, "the plan was pulled after replanAt")
        XCTAssertFalse(store.isPlanning, "and the light is off once it came")
    }

    /// An older server sends no `replanAt`: nothing changes.
    func testAnOlderServerSendsNoReplanAt() async throws {
        let (store, mock) = try await make()
        store.replanPullDelay = 0.05
        mock.dreamFeedReplanIn = nil
        let pulls = mock.planPulls
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeedOn = true
        let saved = await card.save(); XCTAssertTrue(saved)
        XCTAssertFalse(store.isPlanning)
        try? await Task.sleep(for: .seconds(0.4))
        XCTAssertEqual(mock.planPulls, pulls)
    }

    /// A name change (no re-plan on the server): no light.
    func testAnotherEditDoesNotWaitForAPlan() async throws {
        let (store, mock) = try await make()
        mock.dreamFeedReplanIn = 0.1
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.name = "Theodore"
        let saved = await card.save(); XCTAssertTrue(saved)
        XCTAssertFalse(store.isPlanning)
    }

    func testTheAnswerDecodesWithAndWithoutReplanAt() throws {
        let baby = #"{"id":"b1","name":"Theo","feedingTypes":[],"colorIndex":0}"#
        let with = try LullJSON.decoder.decode(BabyResponse.self, from: Data(#"{"baby":\#(baby),"replanAt":"2026-12-15T14:20:05Z"}"#.utf8))
        XCTAssertNotNil(with.replanAt)
        XCTAssertNil(try LullJSON.decoder.decode(BabyResponse.self, from: Data(#"{"baby":\#(baby)}"#.utf8)).replanAt)
    }

    /// The re-plan left the plan as it was (no newer `createdAt`): the light ends at the first pull whose answer has no `replanAt`, not at
    /// the chain's cap.
    func testAnUnchangedPlanEndsTheWaitAtTheFirstPull() async throws {
        let (store, mock) = try await make()
        store.replanPullDelay = 0.05
        mock.usePlan(PlanDTO(rows: [PlanRow(id: "n1", kind: PlanKind.nap, earliest: clockNow.addingTimeInterval(3000), likely: clockNow.addingTimeInterval(3600), latest: clockNow.addingTimeInterval(4200))], dayStart: clockNow.addingTimeInterval(-3600), createdAt: clockNow.addingTimeInterval(-600)))
        await store.refresh()
        let created = store.plan?.createdAt
        mock.dreamFeedReplanIn = 0.1
        let pulls = mock.planPulls
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeedOn = true
        let saved = await card.save(); XCTAssertTrue(saved)
        XCTAssertTrue(store.isPlanning)
        let deadline = Date().addingTimeInterval(3)
        while store.isPlanning && Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(store.isPlanning, "the light ends at the first answer without replanAt")
        XCTAssertEqual(mock.planPulls, pulls + 1, "one pull, not a chain")
        XCTAssertEqual(store.plan?.createdAt, created, "the same plan")
    }

    /// Switched off: the server copies the plan without its dream-feed row, keeping `createdAt`. The pull shows that copy and ends the wait.
    func testTheOffCopyWithTheSameCreatedAtShowsAndEndsTheWait() async throws {
        let (store, mock) = try await make()
        store.replanPullDelay = 0.05
        let created = clockNow.addingTimeInterval(-600)
        let df = PlanRow(id: "dream-feed", kind: PlanKind.dreamFeed, earliest: clockNow.addingTimeInterval(7200), likely: clockNow.addingTimeInterval(9000),
                         latest: clockNow.addingTimeInterval(10_800))
        mock.usePlan(PlanDTO(rows: [PlanRow(id: "n1", kind: PlanKind.nap, earliest: clockNow.addingTimeInterval(3000), likely: clockNow.addingTimeInterval(3600), latest: clockNow.addingTimeInterval(4200)), df], dayStart: clockNow.addingTimeInterval(-3600), createdAt: created))
        await store.refresh()
        XCTAssertEqual(store.plan?.rows.map(\.id), ["n1", "dream-feed"])
        // the switch is on (saved, no re-plan asked for yet)
        let on = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        on.draft.dreamFeedOn = true
        let first = await on.save(); XCTAssertTrue(first)
        // switched off: the server re-plans by copying the plan without its dream-feed row, with the same createdAt
        mock.dreamFeedReplanIn = 0.1
        mock.usePlan(PlanDTO(rows: [PlanRow(id: "n1", kind: PlanKind.nap, earliest: clockNow.addingTimeInterval(3000), likely: clockNow.addingTimeInterval(3600), latest: clockNow.addingTimeInterval(4200))], dayStart: clockNow.addingTimeInterval(-3600), createdAt: created))
        let off = BabyCardModel(baby: try XCTUnwrap(store.babies.first), store: store, api: mock, calendar: cal)
        off.draft.dreamFeedOn = false
        let saved = await off.save(); XCTAssertTrue(saved)
        XCTAssertTrue(store.isPlanning)
        let deadline = Date().addingTimeInterval(3)
        while store.isPlanning && Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(store.isPlanning)
        XCTAssertEqual(store.plan?.rows.map(\.id), ["n1"], "the copy without the dream feed shows")
    }
}
