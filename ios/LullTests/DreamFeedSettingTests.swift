import XCTest
import SwiftData
@testable import Lull

/// The baby's dream feed setting: "open" (Lull may plan one if it helps), "off", or not set.
@MainActor final class DreamFeedSettingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c }()
    var clockNow = Date(timeIntervalSince1970: 1_800_000_000)
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")

    private func json(_ f: BabyFields) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: LullJSON.encoder.encode(f)) as? [String: Any])
    }

    // MARK: The baby and the request body

    func testTheBabyDecodesTheSettingAndToleratesAnOlderServerAndOddValues() throws {
        func baby(_ extra: String) throws -> BabyDTO {
            try LullJSON.decoder.decode(BabyDTO.self, from: Data(#"{"id":"b","name":"Mia","feedingTypes":[]\#(extra)}"#.utf8))
        }
        XCTAssertEqual(try baby(#","dreamFeed":"open""#).dreamFeed, .open)
        XCTAssertEqual(try baby(#","dreamFeed":"off""#).dreamFeed, .off)
        XCTAssertNil(try baby(#","dreamFeed":null"#).dreamFeed)
        XCTAssertNil(try baby("").dreamFeed, "an older server sends none")
        XCTAssertNil(try baby(#","dreamFeed":"sometimes""#).dreamFeed, "an unknown value is not set")
    }

    func testTheBodyCarriesTheChoiceAndNullClearsItAndNothingIsSentWhenItIsUntouched() throws {
        var f = BabyFields(name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: .she)
        XCTAssertNil(try json(f)["dreamFeed"], "unset and untouched: the key is left out (an older server would refuse it)")
        f.dreamFeed = .open
        XCTAssertEqual(try json(f)["dreamFeed"] as? String, "open")
        f.dreamFeed = .off
        XCTAssertEqual(try json(f)["dreamFeed"] as? String, "off")
        f.dreamFeed = nil; f.clearsDreamFeed = true
        XCTAssertTrue(try json(f)["dreamFeed"] is NSNull, "Not set after a choice is null")
    }

    func testTheDraftKnowsWhenItClearsASavedChoice() throws {
        var saved = theo; saved.dreamFeed = .open
        var d = BabyDraft(baby: saved, now: clockNow, calendar: cal)
        XCTAssertEqual(d.dreamFeed, .open)
        XCTAssertEqual(d.fields(calendar: cal).dreamFeed, .open)
        d.dreamFeed = nil
        XCTAssertTrue(d.fields(calendar: cal).clearsDreamFeed)
        let fresh = BabyDraft(baby: theo, now: clockNow, calendar: cal)
        XCTAssertFalse(fresh.fields(calendar: cal).clearsDreamFeed, "nothing saved, nothing to clear")
    }

    func testTheWordsOfTheChoices() {
        XCTAssertEqual(DreamFeedText.title(.open), "Open to it")
        XCTAssertEqual(DreamFeedText.title(.off), "No dream feed")
        XCTAssertEqual(DreamFeedText.title(nil), "Not set")
        XCTAssertEqual(DreamFeedText.detail(.open), "Lull may plan one if it helps.")
        XCTAssertFalse(DreamFeedText.detail(.off).isEmpty); XCTAssertFalse(DreamFeedText.detail(nil).isEmpty)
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

    func testChoosingOpenToItChangesTheCardAndSavingKeepsIt() async throws {
        let (store, mock) = try await make()
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        XCTAssertFalse(card.changed)
        card.draft.dreamFeed = .open
        XCTAssertTrue(card.changed, "Save is on")
        let ok = await card.save()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.allBabies.first?.dreamFeed, .open, "the server has it")
        XCTAssertEqual(store.babies.first?.dreamFeed, .open, "and so does the phone")
        // the card opened again shows it
        let again = BabyCardModel(baby: try XCTUnwrap(store.babies.first), store: store, api: mock, calendar: cal)
        XCTAssertEqual(again.draft.dreamFeed, .open)
        XCTAssertFalse(again.changed)
    }

    func testNotSetClearsAChoiceAndOffIsKept() async throws {
        let (store, mock) = try await make()
        var card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeed = .off
        _ = await card.save()
        XCTAssertEqual(store.babies.first?.dreamFeed, .off)
        card = BabyCardModel(baby: try XCTUnwrap(store.babies.first), store: store, api: mock, calendar: cal)
        card.draft.dreamFeed = nil
        _ = await card.save()
        XCTAssertNil(store.babies.first?.dreamFeed, "Not set sends null and the server clears it")
        XCTAssertNil(mock.allBabies.first?.dreamFeed)
    }

    func testOfflineTheSaveSaysSoAndTheChoiceStaysInTheCard() async throws {
        let (store, mock) = try await make()
        mock.failOnce["baby"] = .offline
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.dreamFeed = .open
        let ok = await card.save()
        XCTAssertFalse(ok)
        XCTAssertNotNil(card.error)
        XCTAssertEqual(card.draft.dreamFeed, .open, "still chosen, so Save can be tried again")
        XCTAssertTrue(card.changed)
    }
}
