import XCTest
import SwiftData
@testable import Lull

/// The baby's dream feed switch: on sends "open", off sends "off"; a baby with none shows off, and the key is sent only when the switch changed.
@MainActor final class DreamFeedSettingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c }()
    var clockNow = Date(timeIntervalSince1970: 1_800_000_000)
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

    func testTheLabelIsJustDreamFeed() {
        XCTAssertEqual(DreamFeedText.label, "Dream feed")
    }

    // MARK: The card

    func make() async throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal; mock.baby = theo
        let c = try LullSchema.container(inMemory: true)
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
}
