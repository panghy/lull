import XCTest
import SwiftData
@testable import Lull

/// Settings → Babies: the rows, the card (edit, make current, remove) and the add flow for another baby.
@MainActor final class BabiesSettingsTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow = Date()
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
    let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: "2026-03-08", feedingTypes: ["formula"], pronoun: "she")

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func make(twoBabies: Bool = true) async throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.calendar = cal
        mock.baby = theo
        if twoBabies { mock.addBaby(mia, awakeDay: true) }
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.babies.\(UUID().uuidString)")!)
        await store.refresh()
        return (store, mock)
    }

    func day(_ s: String) -> Date { OnboardingModel.date(s, calendar: cal)! }

    // MARK: How a baby reads

    func testTheAgeReadsInWeeksMonthsOrAYear() {
        func age(_ birth: String) -> String { BabyLook.age(birthDate: birth, now: clockNow, calendar: cal) ?? "" }
        XCTAssertEqual(age("2026-12-05"), "3 days")
        XCTAssertEqual(age("2026-12-07"), "1 day")
        XCTAssertEqual(age("2026-11-17"), "3 weeks")
        XCTAssertEqual(age("2026-05-12"), "6 months")
        XCTAssertEqual(age("2026-02-14"), "9 months")
        XCTAssertEqual(age("2025-11-30"), "1 year")
        XCTAssertEqual(age("2025-08-01"), "16 months")
        XCTAssertNil(BabyLook.age(birthDate: nil, now: clockNow, calendar: cal))
    }

    func testThePronounReadsAsAPair() {
        XCTAssertEqual(BabyLook.pronouns("he"), "he/him")
        XCTAssertEqual(BabyLook.pronouns("she"), "she/her")
        XCTAssertEqual(BabyLook.pronouns(nil), "they/them")
    }

    func testEachBabyHasItsOwnColourInTheFamilysOrder() {
        let ids = (1...8).map { "b\($0)" }
        let list = ids.map { BabyDTO(id: $0, name: $0, birthDate: nil, dueDate: nil, feedingTypes: []) }
        let colours = ids.map { BabyLook.colourIndex(of: $0, in: list) }
        XCTAssertEqual(colours, Array(0..<8), "one colour each, the same on every phone")
        XCTAssertEqual(BabyLook.initial("mia"), "M")
        XCTAssertEqual(BabyLook.initial(nil), "?")
    }

    func testTheServersColourSlotWinsOverThePlaceInTheList() {
        var a = BabyDTO(id: "a", name: "A", birthDate: nil, dueDate: nil, feedingTypes: []); a.colorIndex = 0
        var c = BabyDTO(id: "c", name: "C", birthDate: nil, dueDate: nil, feedingTypes: []); c.colorIndex = 2
        // b (slot 1) was removed: c keeps slot 2, it does not move up to b's colour
        XCTAssertEqual(BabyLook.colourIndex(of: "c", in: [a, c]), 2)
        XCTAssertEqual(BabyLook.colourIndex(of: "a", in: [a, c]), 0)
    }

    func testABabyWithoutAValidSlotFallsBackToItsPlace() {
        var a = BabyDTO(id: "a", name: "A", birthDate: nil, dueDate: nil, feedingTypes: [])
        var b = BabyDTO(id: "b", name: "B", birthDate: nil, dueDate: nil, feedingTypes: [])
        XCTAssertEqual(BabyLook.colourIndex(of: "b", in: [a, b]), 1, "an older server sends no colorIndex")
        b.colorIndex = 8; a.colorIndex = -1
        XCTAssertEqual(BabyLook.colourIndex(of: "b", in: [a, b]), 1, "out of range: the place")
        XCTAssertEqual(BabyLook.colourIndex(of: "a", in: [a, b]), 0)
    }

    func testColorIndexIsReadFromTheServerAndOptional() throws {
        let with = try JSONDecoder().decode(BabyDTO.self, from: Data(#"{"id":"a","name":"A","feedingTypes":[],"colorIndex":5}"#.utf8))
        XCTAssertEqual(with.colorIndex, 5)
        let without = try JSONDecoder().decode(BabyDTO.self, from: Data(#"{"id":"a","name":"A","feedingTypes":[]}"#.utf8))
        XCTAssertNil(without.colorIndex)
        let again = try JSONDecoder().decode(BabyDTO.self, from: JSONEncoder().encode(with))
        XCTAssertEqual(again.colorIndex, 5, "the cached list keeps it")
    }

    func testTheMockGivesANewBabyTheLowestFreeSlotLikeTheServer() async throws {
        let (store, mock) = try await make()   // Theo 0, Mia 1
        XCTAssertEqual(store.babies.map(\.colorIndex), [0, 1])
        let m = addModel(store, mock); fill(m); _ = await m.saveBaby()
        XCTAssertEqual(m.addedBaby?.colorIndex, 2)
        try await mock.deleteBaby(id: mia.id)
        let m2 = addModel(store, mock); fill(m2, name: "Noah"); _ = await m2.saveBaby()
        XCTAssertEqual(m2.addedBaby?.colorIndex, 1, "Mia's slot is free again")
    }

    // MARK: The rows

    func testTheCurrentBabyIsFirstThenTheMostRecentlyShown() async throws {
        let (store, mock) = try await make()
        let ava = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b3", name: "Ava", birthDate: "2026-11-17", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        mock.addBaby(ava)
        await store.refreshBabies()
        XCTAssertEqual(BabiesModel.rows(store).map(\.name), ["Theo", "Mia", "Ava"], "never shown: oldest first")
        store.switchBaby(to: ava.id)
        store.switchBaby(to: mia.id)
        XCTAssertEqual(BabiesModel.rows(store).map(\.name), ["Mia", "Ava", "Theo"])
    }

    /// The server says 4: Add baby is off at 4, with a short note.
    func testAddBabyIsOffAtTheServersFour() async throws {
        let (store, mock) = try await make()
        await store.refreshBabies()
        XCTAssertEqual(store.maxBabies, 4)
        XCTAssertTrue(BabiesModel.canAdd(store))
        XCTAssertNil(BabiesModel.footnote(store), "no footer until the limit is reached")
        for i in 3...4 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        await store.refreshBabies()
        XCTAssertEqual(store.babies.count, 4)
        XCTAssertFalse(BabiesModel.canAdd(store))
        XCTAssertEqual(BabiesModel.footnote(store), "Up to 4 babies.")
    }

    /// An older server sends no limit: 8, as it allowed.
    func testAnOlderServerAllowsEight() async throws {
        let (store, mock) = try await make()
        mock.serverMaxBabies = nil
        for i in 3...4 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        await store.refreshBabies()
        XCTAssertNil(store.maxBabies, "this server does not send a limit")
        XCTAssertEqual(BabiesModel.limit(store), 8)
        XCTAssertTrue(BabiesModel.canAdd(store), "4 of 8")
        for i in 5...8 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        await store.refreshBabies()
        XCTAssertFalse(BabiesModel.canAdd(store))
        XCTAssertEqual(BabiesModel.footnote(store), "Up to 8 babies.")
    }

    /// The server's `maxBabies` wins, and is kept for the next launch.
    func testTheServersLimitWins() async throws {
        let (store, mock) = try await make()
        mock.serverMaxBabies = 6
        for i in 3...4 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        await store.refreshBabies()
        XCTAssertEqual(store.maxBabies, 6)
        XCTAssertTrue(BabiesModel.canAdd(store), "4 of 6")
        for i in 5...6 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        await store.refreshBabies()
        XCTAssertFalse(BabiesModel.canAdd(store))
        XCTAssertEqual(BabiesModel.footnote(store), "Up to 6 babies.")
        XCTAssertEqual(store.blob("maxBabies", Int.self), 6, "kept on the phone")
    }

    func testTheBabyListDecodesWithAndWithoutALimit() throws {
        let baby = #"{"id":"b1","name":"Theo","feedingTypes":[],"colorIndex":0}"#
        let with = try LullJSON.decoder.decode(BabyList.self, from: Data(#"{"babies":[\#(baby)],"maxBabies":4}"#.utf8))
        XCTAssertEqual(with.babies.count, 1); XCTAssertEqual(with.maxBabies, 4)
        let without = try LullJSON.decoder.decode(BabyList.self, from: Data(#"{"babies":[\#(baby)]}"#.utf8))
        XCTAssertNil(without.maxBabies)
    }

    /// A 409 baby_limit (another phone added one meanwhile): the same short note, and the list is pulled again.
    func testTheServersRefusalSaysTheSame() async throws {
        let (store, mock) = try await make()
        for i in 3...4 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        let m = addModel(store, mock)
        fill(m)
        let ok = await m.saveBaby()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.error, "Up to 4 babies.")
        XCTAssertEqual(store.babies.count, 4, "the list is pulled again")
    }

    // MARK: The card

    func testTheCardStartsFromTheBabyAndSaveIsOffUntilSomethingChanges() async throws {
        let (store, _) = try await make()
        let card = BabyCardModel(baby: mia, store: store, api: store.api, calendar: cal)
        XCTAssertFalse(card.changed)
        XCTAssertEqual(card.draft.name, "Mia")
        XCTAssertEqual(card.draft.pronoun, .she)
        XCTAssertTrue(card.draft.hasDueDate)
        XCTAssertEqual(card.draft.feeding, ["formula"])
        card.draft.feeding.insert("solids")
        XCTAssertTrue(card.changed)
        card.draft.feeding.remove("solids")
        XCTAssertFalse(card.changed, "back as it was")
    }

    func testSavingChangesThatBabyOnTheServerAndHere() async throws {
        let (store, mock) = try await make()
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        card.draft.name = "Mia Rose"; card.draft.pronoun = .they
        let ok = await card.save()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.allBabies.first { $0.id == mia.id }?.name, "Mia Rose")
        XCTAssertEqual(mock.allBabies.first { $0.id == mia.id }?.pronoun, "they")
        XCTAssertEqual(mock.baby.name, "Theo", "the baby on screen is not touched")
        XCTAssertEqual(store.babies.first { $0.id == mia.id }?.name, "Mia Rose")
        XCTAssertEqual(store.baby?.name, "Theo")
    }

    func testSavingTheCurrentBabyChangesHowTheAppSaysIt() async throws {
        let (store, mock) = try await make()
        var told = 0
        store.onPronounChanged = { told += 1 }
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        card.draft.pronoun = .they
        _ = await card.save()
        XCTAssertEqual(store.baby?.pronoun, "they")
        XCTAssertEqual(store.ref.pronoun, .they)
        XCTAssertEqual(told, 1, "the buttons and alerts say them now")
    }

    func testAnInvalidCardSaysWhyAndSendsNothing() async throws {
        let (store, mock) = try await make()
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        card.draft.name = "  "
        let ok = await card.save()
        XCTAssertFalse(ok)
        XCTAssertEqual(card.error, "Add her name.")
    }

    func testMakeCurrentShowsThatBaby() async throws {
        let (store, mock) = try await make()
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        XCTAssertFalse(card.isCurrent)
        card.makeCurrent()
        XCTAssertEqual(store.currentBabyID, mia.id)
        XCTAssertEqual(store.baby?.name, "Mia")
    }

    func testRemoveDeletesThatBabyForGoodAndKeepsTheOneOnScreen() async throws {
        let (store, mock) = try await make()
        store.switchBaby(to: mia.id); await store.refresh()
        store.switchBaby(to: theo.id); await store.refresh()
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        XCTAssertEqual(card.removeTitle, "Remove Mia?")
        XCTAssertEqual(card.removeMessage, "Her plan, log and chats are deleted from Lull for everyone signed in. This cannot be undone.")
        let ok = await card.remove()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.deletedBabies, [mia.id])
        XCTAssertEqual(store.babies.map(\.id), [theo.id])
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertNil(store.babyNotice, "removed here: no 'removed on another phone'")
        XCTAssertFalse(try store.context.fetch(FetchDescriptor<CachedEvent>()).contains { $0.babyId == mia.id })
    }

    func testRemovingTheCurrentBabyConfirmsThenShowsAnotherAndForgetsIt() async throws {
        let (store, mock) = try await make()
        XCTAssertEqual(store.currentBabyID, theo.id)
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        XCTAssertTrue(card.isCurrent)
        XCTAssertTrue(card.canRemove, "no 'make another baby current first'")
        XCTAssertEqual(card.currentNote, "Lull says he about Theo in its lines and alerts.")
        XCTAssertEqual(card.nextBaby?.id, mia.id)
        XCTAssertEqual(card.removeMessage, "His plan, log and chats are deleted from Lull for everyone signed in. This cannot be undone. Lull then shows Mia.")
        // state of the baby on screen that must not carry over
        store.loggedPredictions["p1"] = "e1"
        store.noteWriteForTesting(eventID: "e1", rev: 7)
        let ok = await card.remove()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.deletedBabies, [theo.id])
        XCTAssertEqual(store.currentBabyID, mia.id, "the other baby shows")
        XCTAssertEqual(store.babies.map(\.id), [mia.id])
        XCTAssertTrue(store.loggedPredictions.isEmpty)
        XCTAssertTrue(store.writeRevs.isEmpty)
        XCTAssertFalse(store.recentBabies.contains(theo.id), "the removed baby is not a recent one")
        XCTAssertNil(store.babyNotice, "removed here: no 'removed on another phone'")
        XCTAssertFalse(try store.context.fetch(FetchDescriptor<CachedEvent>()).contains { $0.babyId == theo.id })
    }

    func testTheNextBabyIsTheMostRecentlyShownElseTheNextInTheList() async throws {
        let (store, mock) = try await make()
        let ava = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b3", name: "Ava", birthDate: "2026-09-01", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        mock.addBaby(ava, awakeDay: true)
        await store.refreshBabies(force: true)
        XCTAssertEqual(store.babies.map(\.id), [theo.id, mia.id, ava.id])
        // never switched: the next one in the list
        XCTAssertEqual(BabyCardModel(baby: theo, store: store, api: mock, calendar: cal).nextBaby?.id, mia.id)
        // Ava was shown last before Theo: Ava
        store.switchBaby(to: ava.id); store.switchBaby(to: theo.id)
        XCTAssertEqual(BabyCardModel(baby: theo, store: store, api: mock, calendar: cal).nextBaby?.id, ava.id)
        XCTAssertNil(BabyCardModel(baby: mia, store: store, api: mock, calendar: cal).nextBaby, "not current: no switch")
    }

    func testTheLastBabyStillCannotBeRemoved() async throws {
        let (store, mock) = try await make(twoBabies: false)
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        XCTAssertFalse(card.canRemove)
        let ok = await card.remove()
        XCTAssertFalse(ok)
        XCTAssertTrue(mock.deletedBabies.isEmpty)
        XCTAssertEqual(store.currentBabyID, theo.id)
    }

    func testAFailedRemoveOfTheCurrentBabyStaysOnTheOtherWithTheError() async throws {
        let (store, mock) = try await make()
        mock.failOnce["deleteBaby"] = .offline
        let card = BabyCardModel(baby: theo, store: store, api: mock, calendar: cal)
        let ok = await card.remove()
        XCTAssertFalse(ok)
        XCTAssertEqual(store.currentBabyID, mia.id, "it stays on the baby it switched to")
        XCTAssertEqual(store.babies.count, 2, "Theo is still there, to try again")
        XCTAssertEqual(card.error, "No connection. Check it and try again.")
    }

    func testAFailedRemoveKeepsTheBabyAndSaysSo() async throws {
        let (store, mock) = try await make()
        mock.failOnce["deleteBaby"] = .offline
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        let ok = await card.remove()
        XCTAssertFalse(ok)
        XCTAssertEqual(store.babies.count, 2)
        XCTAssertEqual(card.error, "No connection. Check it and try again.")
    }

    // MARK: Adding a baby

    func addModel(_ store: AppStore, _ mock: MockAPIClient) -> OnboardingModel {
        let registrar = DeviceRegistrar(api: mock)
        return OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                               registerDevice: { await registrar.registerManifest() }, adding: true)
    }

    func fill(_ m: OnboardingModel, name: String = "Ava") {
        m.baby.name = name; m.baby.pronoun = .she
        m.baby.birthDate = day("2026-11-17"); m.baby.feeding = ["breast"]
    }

    func testAddingIgnoresTheAccountsBackfillFlag() async throws {
        let (store, mock) = try await make()
        store.markBackfillDone()   // the account finished its own first-run setup long ago
        let m = addModel(store, mock)
        m.step = .backfill
        XCTAssertFalse(m.backfillAlreadyDone, "the new baby's day is not saved because the account's was")
        XCTAssertFalse(m.passesBackfillThrough, "its Today step shows its form")
    }

    func testAddingStartsEmptyAndHasThreeSteps() async throws {
        let (store, mock) = try await make()
        let m = addModel(store, mock)
        XCTAssertEqual(m.baby.name, "")
        XCTAssertNil(m.baby.pronoun, "nothing is chosen at the start")
        XCTAssertEqual(m.addSteps, [.baby, .questions, .backfill])
        XCTAssertEqual(m.addStepNumber, 1)
        XCTAssertFalse(m.canContinueBaby)
        fill(m)
        XCTAssertTrue(m.canContinueBaby)
    }

    func testTheNewBabyIsCreatedWithAPhoneMadeIdAndARetryDoesNotMakeTwo() async throws {
        let (store, mock) = try await make()
        let m = addModel(store, mock)
        fill(m)
        mock.failOnce["createBaby"] = .offline
        let first = await m.saveBaby()
        XCTAssertFalse(first)
        let second = await m.saveBaby()
        XCTAssertTrue(second)
        XCTAssertEqual(mock.allBabies.filter { $0.name == "Ava" }.count, 1)
        let id = try XCTUnwrap(m.addedBaby?.id)
        XCTAssertEqual(store.babies.last?.id, id)
        XCTAssertEqual(store.currentBabyID, theo.id, "Theo stays on screen while Ava is set up")
        XCTAssertEqual(m.step, .questions, "the key and the model belong to the account: skipped")
    }

    func testTheNewBabysQuestionsTodayAndPlanAreHersNotTheCurrentBabys() async throws {
        let (store, mock) = try await make()
        let m = addModel(store, mock)
        fill(m)
        _ = await m.saveBaby()
        let ava = try XCTUnwrap(m.addedBaby?.id)
        let theoPlan = store.plan
        let before = mock.babyHeaders.count
        await m.loadQuestions()
        XCTAssertNotNil(m.questionSet)
        while m.currentQuestion != nil { m.skipQuestion() }
        _ = await m.submitAnswers()
        XCTAssertEqual(m.step, .backfill)
        m.backfill.includeNight = true
        _ = await m.writeBackfill()
        XCTAssertEqual(m.step, .plan)
        await m.makePlan()
        XCTAssertEqual(m.planState, .ready)
        let headers = Array(mock.babyHeaders.dropFirst(before))
        XCTAssertFalse(headers.isEmpty)
        XCTAssertEqual(Set(headers.compactMap { $0 }), [ava], "every request was about Ava")
        XCTAssertFalse(headers.contains(nil))
        XCTAssertTrue(mock.events(of: ava).contains { $0.type == EventKind.sleep }, "last night is Ava's")
        XCTAssertFalse(store.events.contains { $0.start == m.backfill.settled(calendar: cal).bedtime }, "and not on Theo's screen")
        XCTAssertEqual(store.plan, theoPlan, "Theo's plan is untouched")
        XCTAssertNotNil(store.blob("plan", PlanDTO.self, baby: ava), "Ava's first plan waits in her cache")
        XCTAssertEqual(m.showNewBabyTitle, "Ava’s first plan is ready")
        XCTAssertEqual(m.showNewBabyMessage, "Show Ava on Home now? Theo’s plan keeps running, and his alerts still come.")
    }

    func testShowTheNewBabySwitchesAndStaySwitchesNothing() async throws {
        let (store, mock) = try await make()
        let m = addModel(store, mock)
        fill(m); _ = await m.saveBaby()
        let ava = try XCTUnwrap(m.addedBaby?.id)
        m.finishAdding(show: false)
        XCTAssertEqual(store.currentBabyID, theo.id)
        XCTAssertTrue(m.addFinished)
        let m2 = addModel(store, mock)
        fill(m2, name: "Noah"); _ = await m2.saveBaby()
        m2.finishAdding(show: true)
        XCTAssertEqual(store.currentBabyID, m2.addedBaby?.id)
        XCTAssertNotEqual(store.currentBabyID, ava)
    }

    func testAnAddWhoseAnswerWasLostDoesNotMakeASecondBabyWhenTheSheetOpensAgain() async throws {
        let (store, mock) = try await make()
        mock.createStoredThenFail = .offline   // the server made Ava, the answer never came
        let first = addModel(store, mock)
        fill(first)
        let ok = await first.saveBaby()
        XCTAssertFalse(ok)
        // the parent closes the sheet and opens Add baby again
        let again = addModel(store, mock)
        fill(again)
        let ok2 = await again.saveBaby()
        XCTAssertTrue(ok2)
        XCTAssertEqual(mock.allBabies.filter { $0.name == "Ava" }.count, 1, "the same id: the server returns the stored baby")
        // once the server's answer arrived, the next Add baby is a new baby
        let next = addModel(store, mock)
        fill(next, name: "Noah")
        _ = await next.saveBaby()
        XCTAssertEqual(mock.allBabies.count, 4)
        XCTAssertNotEqual(next.addedBaby?.id, again.addedBaby?.id)
    }

    /// An older server (no limit sent) refuses the ninth: the same short note, with its 8.
    func testAnOlderServersRefusalAtEightIsSaidPlainly() async throws {
        let (store, mock) = try await make()
        mock.serverMaxBabies = nil
        for i in 3...8 { mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-00000000000\(i)", name: "B\(i)", birthDate: nil, dueDate: nil, feedingTypes: [])) }
        let m = addModel(store, mock)
        fill(m)
        let ok = await m.saveBaby()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.error, "Up to 8 babies.")
    }
}
