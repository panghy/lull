import XCTest
import SwiftData
@testable import Lull

/// First-run flow (spec section 7, no QR): sign-in, baby, key, model, model questions, today back-fill, first plan,
/// notification permission.
@MainActor final class OnboardingTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        clockNow = now
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (200, "{}") }
    }

    func day(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))!
    }

    func makeStore(api: MockAPIClient? = nil, container: ModelContainer? = nil, signedIn: Bool = true) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        if signedIn { session.token = "t1" }
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock, session)
    }

    func makeModel(store: AppStore, mock: MockAPIClient, notifications: @escaping () async -> Bool = { true }) -> OnboardingModel {
        // The same registrar the app uses: it sends the tool manifest the planner needs.
        let registrar = DeviceRegistrar(api: mock)
        return OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: notifications,
                               registerDevice: { await registrar.registerManifest() })
    }

    func http() -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
    }

    // MARK: Baby

    func testBabyFieldsAreWhatThePatchRouteTakes() throws {
        var d = BabyDraft(now: now, calendar: cal)
        d.name = "  Mika "
        d.birthDate = day(15, 9, month: 9)
        d.hasDueDate = true; d.dueDate = day(25, 9, month: 9)
        d.feeding = ["breast", "formula"]; d.pronoun = .he
        let f = d.fields(calendar: cal)
        let o = try XCTUnwrap(try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(f)) as? [String: Any])
        XCTAssertEqual(o["name"] as? String, "Mika")
        XCTAssertEqual(o["birthDate"] as? String, "2026-09-15", "a calendar day, in the phone's time zone")
        XCTAssertEqual(o["dueDate"] as? String, "2026-09-25")
        XCTAssertEqual((o["feedingTypes"] as? [String])?.sorted(), ["breast", "formula"])
        XCTAssertEqual(Set(o.keys), ["name", "birthDate", "dueDate", "feedingTypes", "pronoun"])
        d.hasDueDate = false
        let o2 = try XCTUnwrap(try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(d.fields(calendar: cal))) as? [String: Any])
        XCTAssertTrue(o2["dueDate"] is NSNull, "no due date is sent as null, so a date saved earlier is cleared")
    }

    func testBirthDateIsTheCalendarDayEvenLateAtNight() {
        var d = BabyDraft(now: now, calendar: cal)
        d.birthDate = cal.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 23, minute: 50))!
        XCTAssertEqual(d.fields(calendar: cal).birthDate, "2026-09-15")
    }

    func testBabyValidation() {
        var d = BabyDraft(now: now, calendar: cal)
        XCTAssertNotNil(d.validationError(now: now, calendar: cal), "a name is needed")
        d.name = "Mika"; d.birthDate = day(1, 8, month: 10)
        XCTAssertNotNil(d.validationError(now: now, calendar: cal), "pick how he is fed")
        d.feeding = ["breast"]; d.pronoun = .he
        XCTAssertNil(d.validationError(now: now, calendar: cal))
        d.birthDate = now.addingTimeInterval(3 * 86400)
        XCTAssertNotNil(d.validationError(now: now, calendar: cal), "born in the future")
        d.birthDate = day(1, 8, month: 10)
        d.birthDate = cal.date(byAdding: .month, value: -30, to: now)!
        XCTAssertNotNil(d.validationError(now: now, calendar: cal), "Lull plans for babies up to 24 months")
        d.birthDate = day(1, 8, month: 10)
        d.hasDueDate = true; d.dueDate = day(1, 8, month: 3)
        XCTAssertNotNil(d.validationError(now: now, calendar: cal), "a due date far from the birth date")
        d.dueDate = day(20, 8, month: 10)
        XCTAssertNil(d.validationError(now: now, calendar: cal))
        d.name = String(repeating: "a", count: 101)
        XCTAssertNotNil(d.validationError(now: now, calendar: cal))
    }

    func testSavingTheBabyPatchesTheServer() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Mika"; m.baby.birthDate = day(1, 8, month: 10); m.baby.feeding = ["breast", "solids"]; m.baby.pronoun = .he
        let ok = await m.saveBaby()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.baby.name, "Mika")
        XCTAssertEqual(mock.baby.birthDate, "2026-10-01")
        XCTAssertEqual(Set(mock.baby.feedingTypes), ["breast", "solids"])
        XCTAssertEqual(m.step, .key)
    }

    func testBabyPatchOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"baby":{"id":"b1","name":"Mika","birthDate":"2026-10-01","dueDate":null,"feedingTypes":["breast"]}}"#) }
        var d = BabyDraft(now: now, calendar: cal); d.name = "Mika"; d.birthDate = day(1, 8, month: 10); d.feeding = ["breast"]; d.pronoun = .he
        let b = try await http().updateBaby(d.fields(calendar: cal))
        XCTAssertEqual(b.name, "Mika"); XCTAssertEqual(b.feedingTypes, ["breast"]); XCTAssertNil(b.dueDate)
        let req = HTTPStub.requests[0]
        XCTAssertEqual(req.request.httpMethod, "PATCH"); XCTAssertEqual(req.request.url?.path, "/api/baby")
    }

    func testTheServerRefusesWhatTheMockRefuses() async throws {
        let mock = MockAPIClient(clock: { self.now }, seed: false)
        for bad in [BabyFields(name: "", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["breast"]),
                    BabyFields(name: "M", birthDate: "2027-12-01", dueDate: nil, feedingTypes: ["breast"]),
                    BabyFields(name: "M", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["bottle"]),
                    BabyFields(name: "M", birthDate: "10/01/2026", dueDate: nil, feedingTypes: ["breast"])] {
            do { _ = try await mock.updateBaby(bad); XCTFail("expected 400 for \(bad)") }
            catch let e as APIError { XCTAssertTrue(AppStore.isRefusal(e)) }
        }
    }

    func testBabyErrorsStayOnTheStep() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Mika"; m.baby.birthDate = day(1, 8, month: 10); m.baby.feeding = ["breast"]; m.baby.pronoun = .he
        mock.failOnce["baby"] = .offline
        let ok = await m.saveBaby()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.step, .baby)
        XCTAssertNotNil(m.error)
    }

    // MARK: Sign-in and the gate

    func testNewAccountStartsOnboardingAndAnExistingOneDoesNot() throws {
        let (store, _, _) = try makeStore()
        store.afterSignIn(baby: BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: []))
        XCTAssertTrue(store.onboardingPending)
        store.afterSignIn(baby: BabyDTO(id: "b", name: "Mika", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["breast"]))
        XCTAssertFalse(store.onboardingPending, "a second phone of the same family goes straight to Home")
    }

    func testSigningInToJoinSkipsOnboardingUntilTheJoinIsAbandoned() throws {
        let unnamed = BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: [])
        let (store, _, _) = try makeStore()
        store.afterSignIn(baby: unnamed, joining: true)
        XCTAssertFalse(store.onboardingPending, "someone who signs in to join has no baby to set up")
        store.startOnboardingAfterAbandonedJoin()
        XCTAssertTrue(store.onboardingPending, "nothing was joined: the first-run setup takes over")
    }

    func testAnAbandonedJoinStartsOnboardingEvenWhenTheNewBabyWasAlreadyLoaded() throws {
        let unnamed = BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: [])
        let (store, _, _) = try makeStore()
        store.afterSignIn(baby: unnamed, joining: true)
        store.applyBabies([unnamed])   // a refresh already loaded the new account's empty baby
        XCTAssertFalse(store.babies.isEmpty)
        store.startOnboardingAfterAbandonedJoin()
        XCTAssertTrue(store.onboardingPending)
    }

    func testAnAccountWithANamedBabyIsNotSentToOnboardingByAnAbandonedJoin() throws {
        let named = BabyDTO(id: "b", name: "Mika", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["breast"])
        let (store, _, _) = try makeStore()
        store.afterSignIn(baby: named, joining: true)
        store.applyBabies([named])
        store.startOnboardingAfterAbandonedJoin()
        XCTAssertFalse(store.onboardingPending, "an existing account that scanned and cancelled keeps its Home")
    }

    func testPendingSurvivesARelaunchAndSignOutClearsIt() throws {
        let (store, _, _) = try makeStore()
        store.afterSignIn(baby: BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: []))
        let (again, _, _) = try makeStore(container: containers.last!)
        XCTAssertTrue(again.onboardingPending)
        again.wipeLocal()
        XCTAssertFalse(again.onboardingPending)
    }

    func testSignedInWithoutAFlagIsNotOnboarding() throws {
        let (store, _, _) = try makeStore()
        XCTAssertFalse(store.onboardingPending, "an install from before onboarding existed goes to Home")
    }

    func testSignInAnswerCarriesTheBaby() throws {
        let s = try LullJSON.decoder.decode(SessionDTO.self, from: Data(Fixtures.signInResponse.utf8))
        XCTAssertNil(s.baby?.name)
        XCTAssertEqual(s.created, true)
        XCTAssertEqual(s.baby?.feedingTypes, [])
    }

    // MARK: Key, model, reasoning

    func testKeyIsCheckedAndThenClearedFromTheField() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key
        m.keyText = "sk-or-v1-abcdef123456"
        let ok = await m.saveKey()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.keyReceived, "sk-or-v1-abcdef123456")
        XCTAssertEqual(m.keyText, "", "the key is not kept on the phone")
        XCTAssertNotNil(m.settings?.keyMasked)
        XCTAssertEqual(m.step, .model)
    }

    func testRefusedKeyStaysOnTheStepWithAnExplanation() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key; m.keyText = "bad-key"
        let ok = await m.saveKey()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.step, .key)
        XCTAssertEqual(m.error, "OpenRouter did not accept that key. Check it and paste it again.")
        XCTAssertEqual(m.keyText, "bad-key", "the text stays so a typo can be fixed")
    }

    func testOpenRouterOutageCanBeRetried() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key; m.keyText = "sk-or-v1-abcdef123456"
        mock.failOnce["key"] = .server(503, #"{"error":{"code":"openrouter_unavailable"}}"#)
        let first = await m.saveKey()
        XCTAssertFalse(first)
        XCTAssertEqual(m.error, "Lull could not reach OpenRouter. Try again in a moment.")
        let second = await m.saveKey()
        XCTAssertTrue(second)
    }

    func testMissingSettingsRouteCanBeSkippedCalmly() async throws {
        let (store, mock, session) = try makeStore()
        mock.missingRoutes = ["settings"]
        let m = makeModel(store: store, mock: mock)
        m.step = .key; m.keyText = "sk-or-v1-abcdef123456"
        let ok = await m.saveKey()
        XCTAssertFalse(ok)
        XCTAssertTrue(m.canSkipForNow, "the server cannot take a key yet")
        XCTAssertEqual(m.error, "The server cannot take a key yet. You can go on and add it in Settings later.")
        XCTAssertNotNil(session.token, "a 404 never signs out")
        m.skipForNow()
        XCTAssertEqual(m.step, .backfill, "no key means no model questions and no plan: on to the back-fill")
    }

    func testReasoningDefaultsToMediumAndTheChoiceIsSent() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key; m.keyText = "sk-or-v1-abcdef123456"
        _ = await m.saveKey()
        XCTAssertEqual(m.reasoning, "medium")
        m.chosenModel = "google/gemini-3-flash"; m.reasoning = "high"
        let ok = await m.saveModel()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.lastSettingsUpdate?.model, "google/gemini-3-flash")
        XCTAssertEqual(mock.lastSettingsUpdate?.reasoning, "high")
        XCTAssertEqual(m.step, .questions)
    }

    func testModelThatCannotUseToolsIsWarnedAbout() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key; m.keyText = "sk-or-v1-abcdef123456"
        _ = await m.saveKey()
        m.chosenModel = "vendor/no-tools-model"
        _ = await m.saveModel()
        XCTAssertTrue(m.toolWarning)
    }

    // MARK: Back inside the question set

    func sixQuestions(_ m: OnboardingModel) {
        let items = (1...6).map { QuestionItem(id: "i\($0)", text: "Q\($0)", options: ["a", "b"]) }
        m.questionSet = QuestionDTO(id: "set", items: items, askedAt: now, expiresAt: now.addingTimeInterval(3600))
        m.questionIndex = 0; m.questionAnswers = []
    }

    func testBackOnQuestionsTwoToSixGoesToThePreviousQuestion() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        for target in 2...6 {
            m.step = .questions
            sixQuestions(m)
            for _ in 1..<target { m.answerQuestion(option: "a") }
            XCTAssertEqual(m.questionIndex, target - 1)
            m.back()
            XCTAssertEqual(m.step, .questions, "Back on question \(target)")
            XCTAssertEqual(m.questionIndex, target - 2)
            XCTAssertEqual(m.questionAnswers.count, target - 2, "the earlier answers stay, the one being redone goes")
            XCTAssertEqual(m.currentQuestion?.id, "i\(target - 1)")
        }
    }

    func testBackOnTheFirstQuestionGoesToTheModelStep() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        sixQuestions(m)
        m.back()
        XCTAssertEqual(m.step, .model)
    }

    func testBackAfterTheLastAnswerReopensTheLastQuestion() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        sixQuestions(m)
        for _ in 1...6 { m.answerQuestion(option: "a") }
        XCTAssertTrue(m.questionsAnswered)
        m.back()
        XCTAssertEqual(m.step, .questions)
        XCTAssertEqual(m.currentQuestion?.id, "i6")
        XCTAssertEqual(m.questionAnswers.count, 5)
    }

    func testBackWhileTheQuestionsLoadGoesToTheModelStep() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        m.back()
        XCTAssertEqual(m.step, .model)
    }

    func testRedoneAnswerIsSentInPlaceOfTheOldOne() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        sixQuestions(m)
        m.answerQuestion(option: "a"); m.answerQuestion(option: "a")
        m.back()
        m.answerQuestion(option: "b")
        XCTAssertEqual(m.questionAnswers.map(\.option), ["a", "b"])
        XCTAssertEqual(m.questionAnswers.map(\.itemId), ["i1", "i2"])
    }

    // MARK: Back and forward over the whole flow

    func testBackFromTodayReopensTheLastQuestionThenStepsBackToTheModel() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        sixQuestions(m)
        for _ in 1...6 { m.answerQuestion(option: "a") }
        m.step = .backfill
        m.back()
        XCTAssertEqual(m.step, .questions)
        XCTAssertEqual(m.currentQuestion?.id, "i6", "today goes back to the last question, not past the questions")
        for expected in [5, 4, 3, 2, 1] { m.back(); XCTAssertEqual(m.currentQuestion?.id, "i\(expected)") }
        m.back()
        XCTAssertEqual(m.step, .model)
    }

    // MARK: Today already saved is never shown

    func testAnAccountWithTodayAlreadySavedPassesTheBackfillThroughWithoutWritingAgain() async throws {
        let (store, mock, _) = try makeStore()
        store.markBackfillDone()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        XCTAssertTrue(m.passesBackfillThrough, "nothing to ask: the step is passed through, not shown")
        let before = store.events.count
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(m.step, .plan, "straight on to the plan")
        XCTAssertEqual(store.events.count, before, "nothing was written twice")
    }

    func testAFirstRunWithASleepAlreadyLoggedTodayPassesTheBackfillThrough() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        let t = m.now()
        store.log(EventKind.sleep, start: t.addingTimeInterval(-3600), end: t.addingTimeInterval(-1800), payload: ["location": "crib"])
        m.step = .backfill
        XCTAssertTrue(m.passesBackfillThrough, "today is already in the log: no form whose times would be dropped")
    }

    func testTheFormStaysWhileTheBackfillIsBeingWritten() throws {
        let (store, mock, _) = try makeStore()
        store.markBackfillDone()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.busy = true
        XCTAssertFalse(m.passesBackfillThrough, "while it is written the form stays: no flash of a done state")
    }

    func testAFirstRunThatWritesTodayGoesStraightToThePlan() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        XCTAssertFalse(m.passesBackfillThrough, "the form shows the first time")
        m.addNap()
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(m.step, .plan)
        XCTAssertFalse(m.busy)
    }

    func testBackFromTodayWithNoQuestionsGoesToTheModel() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.questionsSkipped = true
        m.step = .backfill
        m.back()
        XCTAssertEqual(m.step, .model)
    }

    func testAfterTheAnswersWereSentBackSkipsTheQuestionsAndForwardDoesToo() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        await m.loadQuestions()
        for item in m.questionSet!.items { m.answerQuestion(option: item.options.first ?? "x") }
        let first = await m.submitAnswers()
        XCTAssertTrue(first)
        XCTAssertEqual(mock.answerCalls, 1)
        XCTAssertEqual(m.step, .backfill)
        m.back()
        XCTAssertEqual(m.step, .model, "the questions were sent: nothing to ask again")
        let saved = await m.saveModel()
        XCTAssertTrue(saved)
        XCTAssertEqual(m.step, .backfill, "forward from the model goes to today, not to questions that are done")
        XCTAssertEqual(mock.answerCalls, 1, "the set was sent once")
        XCTAssertNil(m.error)
    }

    func testAClosedSetCountsAsSentAndBackSkipsIt() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        sixQuestions(m)
        for _ in 1...6 { m.answerQuestion(option: "a") }
        mock.failOnce["answer"] = .server(409, #"{"error":{"code":"question_closed"}}"#)
        let ok = await m.submitAnswers()
        XCTAssertTrue(ok)
        XCTAssertEqual(m.step, .backfill)
        m.back()
        XCTAssertEqual(m.step, .model)
        XCTAssertEqual(mock.answerCalls, 1)
    }

    func testBackIsOffWhileTheAnswersAreBeingSent() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        sixQuestions(m)
        for _ in 1...6 { m.answerQuestion(option: "a") }
        var during: (canGoBack: Bool, step: OnboardingModel.Step)?
        mock.onAnswer = { m.back(); during = (m.canGoBack, m.step) }
        _ = await m.submitAnswers()
        XCTAssertEqual(during?.canGoBack, false)
        XCTAssertEqual(during?.step, .questions, "Back did nothing while sending")
        XCTAssertEqual(m.step, .backfill)
        XCTAssertTrue(m.canGoBack, "and it is back on afterwards")
    }

    func testAFailedSendShowsARealMessageNotSending() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        sixQuestions(m)
        for _ in 1...6 { m.answerQuestion(option: "a") }
        mock.failOnce["answer"] = .server(500, "boom")
        let ok = await m.submitAnswers()
        XCTAssertFalse(ok)
        XCTAssertNotNil(m.error)
        XCTAssertEqual(m.sendingSubtitle, "Your answers were not sent.", "not 'Sending your answers…' next to the error")
        m.error = nil; m.busy = true
        XCTAssertEqual(m.sendingSubtitle, "Sending your answers…")
    }

    // MARK: The today step

    func testPickingATimeCommitsAtOnce() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.addNap()
        let id = m.backfill.naps[0].id
        let t = clockNow.addingTimeInterval(-3 * 3600)
        m.setNapStart(id, t)
        XCTAssertEqual(m.backfill.naps[0].start, t)
        m.setNapEnd(id, t.addingTimeInterval(1800))
        XCTAssertEqual(m.backfill.naps[0].end, t.addingTimeInterval(1800))
        m.setBedtime(t); m.setWakeTime(t.addingTimeInterval(7200))
        XCTAssertEqual(m.backfill.bedtime, t); XCTAssertEqual(m.backfill.wakeTime, t.addingTimeInterval(7200))
    }

    func testStillAsleepAndRemovingANapNeedNoBindingIntoTheList() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.addNap(); m.addNap()
        let a = m.backfill.naps[0].id, b = m.backfill.naps[1].id
        m.setNapStillAsleep(b, true)
        XCTAssertTrue(m.backfill.naps[1].stillAsleep); XCTAssertNil(m.backfill.naps[1].end)
        m.setNapStillAsleep(b, false)
        XCTAssertNotNil(m.backfill.naps[1].end)
        m.removeNap(a)
        XCTAssertEqual(m.backfill.naps.map(\.id), [b])
        m.removeNap(UUID()) // an old tap: nothing happens
        XCTAssertEqual(m.backfill.naps.count, 1)
    }

    func testPickersReadTheModelByIdNotACopy() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.addNap()
        let id = m.backfill.naps[0].id
        let t = clockNow.addingTimeInterval(-5 * 3600)
        m.setNapStart(id, t)
        XCTAssertEqual(m.nap(id)?.start, t)
        m.removeNap(id)
        XCTAssertNil(m.nap(id))
    }

    func testOneLineBoxComesBackWhenNoTimeIsLeft() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        XCTAssertTrue(m.oneLineVisible)
        m.addNap()
        XCTAssertFalse(m.oneLineVisible)
        m.removeNap(m.backfill.naps[0].id)
        XCTAssertTrue(m.oneLineVisible, "no nap and no time changed: the box is back")
        let original = m.backfill.bedtime
        m.setBedtime(original.addingTimeInterval(-3600))
        XCTAssertFalse(m.oneLineVisible)
        m.setBedtime(original)
        XCTAssertTrue(m.oneLineVisible, "the time is back to the default")
    }

    func testTouchingATimeWhileTheLineHasTextAsksNothingYet() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.backfill.freeText = "he napped from 9 to 10"
        m.setBedtime(m.backfill.bedtime.addingTimeInterval(-3600))
        XCTAssertTrue(m.lineConflict)
        XCTAssertFalse(m.askWhichToKeep, "nothing opens while a picker is in use")
        XCTAssertEqual(m.backfill.freeText, "he napped from 9 to 10", "nothing is erased")
    }

    func conflicted() throws -> (OnboardingModel, AppStore) {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.freeText = "he was a bit grumpy this morning"
        m.addNap()
        return (m, store)
    }

    func testContinueWithALineAndTimesAsksAndWritesNothingYet() async throws {
        let (m, store) = try conflicted()
        let ok = await m.writeBackfill()
        XCTAssertFalse(ok)
        XCTAssertTrue(m.askWhichToKeep)
        XCTAssertEqual(m.step, .backfill)
        XCTAssertTrue(store.events.filter { $0.type == EventKind.sleep }.isEmpty)
        XCTAssertFalse(store.chat.contains { $0.text == "he was a bit grumpy this morning" })
    }

    func testDismissingTheQuestionNeverSendsTheHiddenLine() async throws {
        let (m, store) = try conflicted()
        _ = await m.writeBackfill()
        m.askWhichToKeep = false // closed some other way than a choice
        let ok = await m.writeBackfill()
        XCTAssertFalse(ok, "Continue asks again: the line is still there")
        XCTAssertTrue(m.askWhichToKeep)
        XCTAssertFalse(store.chat.contains { $0.text == "he was a bit grumpy this morning" })
    }

    func testChoosingTheTimesWritesThemAndDropsTheLine() async throws {
        let (m, store) = try conflicted()
        _ = await m.writeBackfill()
        await m.chooseTimes()
        XCTAssertEqual(m.step, .plan)
        XCTAssertFalse(m.askWhichToKeep)
        XCTAssertFalse(store.events.filter { $0.type == EventKind.sleep }.isEmpty)
        XCTAssertFalse(store.chat.contains { $0.text == "he was a bit grumpy this morning" }, "only what was chosen")
    }

    func testChoosingTheLineSendsItAndWritesNoSleep() async throws {
        let (m, store) = try conflicted()
        _ = await m.writeBackfill()
        await m.chooseLine()
        XCTAssertEqual(m.step, .plan)
        XCTAssertTrue(store.events.filter { $0.type == EventKind.sleep }.isEmpty)
        XCTAssertTrue(store.chat.contains { $0.text == "he was a bit grumpy this morning" })
    }

    func testALineAloneIsSaidOnScreen() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        XCTAssertFalse(m.lineOnly)
        m.backfill.freeText = "he had a bottle at 10"
        XCTAssertTrue(m.lineOnly, "the screen says the night comes from the line")
        m.setBedtime(m.backfill.bedtime.addingTimeInterval(-3600))
        XCTAssertFalse(m.lineOnly)
    }

    func testNightTimesCountOnlyWhileLastNightIsOn() throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.backfill.includeNight = true
        m.setBedtime(m.backfill.bedtime.addingTimeInterval(-3600))
        XCTAssertTrue(m.timesEntered)
        m.backfill.includeNight = false
        XCTAssertFalse(m.timesEntered, "turning the night off leaves no time entered")
        XCTAssertTrue(m.oneLineVisible)
    }

    func testOnlyTheLineWritesNoDefaultNight() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.freeText = "he was a bit grumpy this morning"
        XCTAssertTrue(m.backfill.includeNight, "the default is on")
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertTrue(store.events.filter { $0.type == EventKind.sleep }.isEmpty, "no invented night next to the parent's own words")
        XCTAssertTrue(store.chat.contains { $0.text == "he was a bit grumpy this morning" })
    }

    func testTimesWithNoLineStillWriteTheNight() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(store.events.filter { $0.type == EventKind.sleep }.count, m.backfill.includeNight ? 1 : 0)
    }

    // MARK: Model questions

    func testQuestionsAreOneSetOfThreeToSixAnsweredOneByOne() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        await m.loadQuestions()
        let set = try XCTUnwrap(m.questionSet)
        XCTAssertTrue((3...6).contains(set.items.count), "\(set.items.count)")
        XCTAssertEqual(m.questionIndex, 0)
        for (i, item) in set.items.enumerated() {
            if i == 1 { m.skipQuestion() } else if let o = item.options.first { m.answerQuestion(option: o) } else { m.answerQuestion(text: "x") }
        }
        XCTAssertTrue(m.questionsAnswered)
        let ok = await m.submitAnswers()
        XCTAssertTrue(ok)
        let sent = try XCTUnwrap(mock.lastAnswers)
        XCTAssertEqual(sent.count, set.items.count)
        XCTAssertEqual(sent.map(\.itemId), set.items.map(\.id))
        XCTAssertTrue(sent[1].skipped); XCTAssertNil(sent[1].option)
        XCTAssertFalse(sent[0].skipped); XCTAssertEqual(sent[0].option, set.items[0].options.first)
        XCTAssertEqual(m.step, .backfill)
    }

    func testFreeTextAnswerIsSentWhenTheQuestionAllowsIt() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        await m.loadQuestions()
        let set = try XCTUnwrap(m.questionSet)
        for item in set.items { if item.allowText { m.answerQuestion(text: "around 7 and a bit") } else { m.answerQuestion(option: item.options.first ?? "x") } }
        _ = await m.submitAnswers()
        XCTAssertTrue(mock.lastAnswers?.contains { $0.text == "around 7 and a bit" } ?? false)
    }

    func testQuestionsThatCannotBeAskedAreSkippedCalmly() async throws {
        for failure in [APIError.server(404, "<html>"), .server(409, #"{"error":{"code":"no_key"}}"#), .server(503, "{}"), .offline] {
            let (store, mock, session) = try makeStore()
            mock.failOnce["onboardingQuestions"] = failure
            let m = makeModel(store: store, mock: mock)
            m.step = .questions
            await m.loadQuestions()
            XCTAssertNil(m.questionSet, "\(failure)")
            XCTAssertTrue(m.questionsSkipped, "\(failure)")
            XCTAssertNil(m.error, "\(failure): no error for the parent, the questions come later in chat")
            XCTAssertNotNil(session.token)
            m.continueAfterSkippedQuestions()
            XCTAssertEqual(m.step, .backfill)
        }
    }

    func testAnswersThatCannotBeSentDoNotBlockTheFlow() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        await m.loadQuestions()
        for item in m.questionSet!.items { m.answerQuestion(option: item.options.first ?? "x") }
        mock.failOnce["answer"] = .offline
        let first = await m.submitAnswers()
        XCTAssertFalse(first)
        XCTAssertNotNil(m.error, "offline: say so, and allow a retry")
        XCTAssertEqual(m.step, .questions)
        let second = await m.submitAnswers()
        XCTAssertTrue(second)
    }

    // MARK: Back-fill of today

    func testBackfillDefaults() {
        let b = BackfillDraft(now: now, calendar: cal)
        XCTAssertEqual(cal.component(.hour, from: b.wakeTime), 7)
        XCTAssertTrue(cal.isDate(b.wakeTime, inSameDayAs: now))
        XCTAssertTrue(b.bedtime < b.wakeTime)
        XCTAssertTrue(cal.isDate(b.bedtime, inSameDayAs: now.addingTimeInterval(-86400)))
        XCTAssertTrue(b.naps.isEmpty)
        let early = BackfillDraft(now: day(8, 5, 30), calendar: cal)
        XCTAssertLessThan(early.wakeTime, day(8, 5, 30), "a wake time in the future is never the default")
    }

    func testBackfillValidation() {
        var b = BackfillDraft(now: now, calendar: cal)
        XCTAssertNil(b.validationError(now: now, calendar: cal))
        b.naps = [.init(start: day(8, 10), end: day(8, 9), stillAsleep: false)]
        XCTAssertNotNil(b.validationError(now: now, calendar: cal), "the nap ends before it starts")
        b.naps = [.init(start: day(8, 15), end: day(8, 16), stillAsleep: false)]
        XCTAssertNotNil(b.validationError(now: now, calendar: cal), "a nap in the future")
        b.naps = [.init(start: day(8, 6), end: day(8, 6, 30), stillAsleep: false)]
        XCTAssertNotNil(b.validationError(now: now, calendar: cal), "a nap before he woke up")
        b.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false), .init(start: day(8, 9, 30), end: day(8, 11), stillAsleep: false)]
        XCTAssertNotNil(b.validationError(now: now, calendar: cal), "naps that overlap")
        b.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false), .init(start: day(8, 13), end: nil, stillAsleep: true)]
        XCTAssertNil(b.validationError(now: now, calendar: cal))
        b.bedtime = b.wakeTime.addingTimeInterval(3600)
        XCTAssertNotNil(b.validationError(now: now, calendar: cal), "bedtime after the wake-up")
    }

    func testBackfillWritesPlainSleepEventsThroughTheQueue() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false), .init(start: day(8, 13), end: nil, stillAsleep: true)]
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        let sleeps = mock.liveEvents.filter { $0.type == EventKind.sleep }.sorted { $0.start < $1.start }
        XCTAssertEqual(sleeps.count, 3, "last night and two naps")
        XCTAssertEqual(sleeps[0].end, m.backfill.wakeTime)
        XCTAssertEqual(sleeps[0].start, m.backfill.bedtime)
        XCTAssertEqual(sleeps[1].start, day(8, 9)); XCTAssertEqual(sleeps[1].end, day(8, 10))
        XCTAssertNil(sleeps[2].end, "still asleep: an open sleep")
        XCTAssertTrue(sleeps.allSatisfy { $0.payload["location"] == "crib" && $0.source == "tap" })
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.home.phase, .asleep)
    }

    func testBackfillIsWrittenOnlyOnce() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false)]
        _ = await m.writeBackfill()
        _ = await m.writeBackfill()
        XCTAssertEqual(mock.liveEvents.filter { $0.type == EventKind.sleep }.count, 2, "going back and forward does not repeat the events")
    }

    func testBackfillCanBeLeftEmpty() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.includeNight = false
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertTrue(mock.liveEvents.isEmpty)
    }

    func testBackfillOneLineGoesToChatWhenThereIsAChat() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.includeNight = false
        m.backfill.freeText = "he fell asleep at 2:10"
        _ = await m.writeBackfill()
        XCTAssertTrue(store.chat.contains { $0.kind == "parent" && $0.text == "he fell asleep at 2:10" })
    }

    func testBackfillOneLineWithNoChatRouteDoesNotBlock() async throws {
        let (store, mock, _) = try makeStore()
        mock.missingRoutes = ["chat"]
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.includeNight = false
        m.backfill.freeText = "he fell asleep at 2:10"
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertNil(m.error)
    }

    // MARK: First plan

    func testFirstPlanComesFromThePlanRoute() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .plan
        await m.makePlan()
        XCTAssertEqual(m.planState, .ready)
        XCTAssertFalse(store.plan?.rows.isEmpty ?? true)
        XCTAssertEqual(mock.planReasons, ["onboarding"])
        XCTAssertNotNil(m.planSummary, "a line for the screen: next nap and bedtime")
    }

    func testPlanNotReadyYetIsNotAnError() async throws {
        for failure in [APIError.server(404, "<html>"), .server(503, "{}"), .offline, .server(409, #"{"error":{"code":"no_key"}}"#)] {
            let (store, mock, session) = try makeStore()
            mock.failOnce["plan"] = failure
            let m = makeModel(store: store, mock: mock)
            m.step = .plan
            await m.makePlan()
            XCTAssertEqual(m.planState, .notReady, "\(failure)")
            XCTAssertNil(m.error)
            XCTAssertNotNil(session.token)
            XCTAssertNil(store.plan)
        }
    }

    func testPlanCanBeRetried() async throws {
        let (store, mock, _) = try makeStore()
        mock.failOnce["plan"] = .server(503, "{}")
        let m = makeModel(store: store, mock: mock)
        m.step = .plan
        await m.makePlan()
        XCTAssertEqual(m.planState, .notReady)
        await m.makePlan()
        XCTAssertEqual(m.planState, .ready)
    }

    func testPlanRequestHasALongTimeout() async throws {
        HTTPStub.respond = { _, _ in (200, "{}") }
        _ = try? await http().requestPlan(reason: "onboarding")
        let req = HTTPStub.requests[0].request
        XCTAssertEqual(req.httpMethod, "POST"); XCTAssertEqual(req.url?.path, "/api/plan")
        XCTAssertGreaterThanOrEqual(req.timeoutInterval, 90, "a model call can take a minute")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: HTTPStub.requests[0].body) as? [String: String])
        XCTAssertEqual(body, ["reason": "onboarding"])
    }

    func testOnboardingRoutesOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"question":{"id":"oq","items":[{"id":"a","text":"Usual wake-up?","options":["6:30","7:00"],"allowText":true}],"askedAt":"2026-12-08T14:10:00Z","expiresAt":"2026-12-08T14:25:00Z"}}"#) }
        let q = try await http().onboardingQuestions()
        XCTAssertEqual(q.items.first?.options, ["6:30", "7:00"])
        XCTAssertEqual(HTTPStub.requests[0].request.url?.path, "/api/onboarding/questions")
        XCTAssertEqual(HTTPStub.requests[0].request.httpMethod, "POST")
        XCTAssertGreaterThanOrEqual(HTTPStub.requests[0].request.timeoutInterval, 90)
    }

    // MARK: Notifications and the end

    func testAllowAsksForPermissionAndFinishes() async throws {
        let (store, mock, _) = try makeStore()
        store.afterSignIn(baby: BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: []))
        var asked = 0
        let m = makeModel(store: store, mock: mock) { asked += 1; return true }
        m.step = .notifications
        await m.finish(allowNotifications: true)
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(store.onboardingPending)
    }

    func testNotNowDoesNotAskAndStillFinishes() async throws {
        let (store, mock, _) = try makeStore()
        store.afterSignIn(baby: BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: []))
        var asked = 0
        let m = makeModel(store: store, mock: mock) { asked += 1; return true }
        m.step = .notifications
        await m.finish(allowNotifications: false)
        XCTAssertEqual(asked, 0)
        XCTAssertFalse(store.onboardingPending)
    }

    func testWholeFlowFromSignInToAPlan() async throws {
        let (store, mock, session) = try makeStore(signedIn: false)
        let s = try await mock.signIn(identityToken: "x", nonce: nil, authorizationCode: nil, timeZone: "Europe/Amsterdam")
        store.afterSignIn(baby: s.baby)
        session.token = s.token
        XCTAssertTrue(store.onboardingPending)
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Mika"; m.baby.birthDate = day(1, 8, month: 10); m.baby.feeding = ["breast"]; m.baby.pronoun = .he
        let babyOK = await m.saveBaby()
        XCTAssertTrue(babyOK)
        m.keyText = "sk-or-v1-abcdef123456"
        let keyOK = await m.saveKey()
        XCTAssertTrue(keyOK)
        let modelOK = await m.saveModel()
        XCTAssertTrue(modelOK)
        await m.loadQuestions()
        for item in m.questionSet!.items { m.answerQuestion(option: item.options.first ?? "x") }
        let answersOK = await m.submitAnswers()
        XCTAssertTrue(answersOK)
        m.backfill.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false)]
        let backfillOK = await m.writeBackfill()
        XCTAssertTrue(backfillOK)
        await m.makePlan()
        XCTAssertEqual(m.planState, .ready)
        await m.finish(allowNotifications: false)
        XCTAssertFalse(store.onboardingPending)
        XCTAssertNotNil(store.plan)
        XCTAssertEqual(mock.baby.name, "Mika")
        XCTAssertNotNil(mock.keyReceived)
        XCTAssertNotNil(mock.lastAnswers)
        XCTAssertEqual(mock.liveEvents.filter { $0.type == EventKind.sleep }.count, 2)
        XCTAssertNil(m.error)
    }

    func testBackButtonGoesToThePreviousStepAndKeepsWhatWasTyped() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Mika"; m.baby.birthDate = day(1, 8, month: 10); m.baby.feeding = ["breast"]; m.baby.pronoun = .he
        _ = await m.saveBaby()
        XCTAssertEqual(m.step, .key)
        m.back()
        XCTAssertEqual(m.step, .baby)
        XCTAssertEqual(m.baby.name, "Mika")
    }

    func testMidFlowRelaunchStartsAgainAtTheBabyWithTheServerFacts() async throws {
        let (store, mock, _) = try makeStore()
        store.afterSignIn(baby: BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: []))
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["breast"])
        let m = makeModel(store: store, mock: mock)
        await m.loadExistingBaby()
        XCTAssertEqual(m.baby.name, "Mika")
        XCTAssertEqual(m.baby.feeding, ["breast"])
        XCTAssertEqual(cal.component(.month, from: m.baby.birthDate), 10)
    }

    // MARK: Real answers of the server

    func testRealBabyAnswersDecode() throws {
        let path = #filePath.replacingOccurrences(of: "OnboardingTests.swift", with: "Fixtures/server-responses.json")
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        let ok = try JSONSerialization.data(withJSONObject: try XCTUnwrap(doc["babyPatch"]))
        let b = try LullJSON.decoder.decode(BabyResponse.self, from: ok).baby
        XCTAssertEqual(b.name, "Mika"); XCTAssertEqual(b.birthDate, "2026-10-01"); XCTAssertEqual(Set(b.feedingTypes), ["breast", "solids"])
        let refused = try XCTUnwrap(doc["babyFuture"] as? [String: Any])
        XCTAssertEqual(refused["status"] as? Int, 400)
    }

    // MARK: The notification prompt is not at launch any more

    func testHomeDoesNotAskForNotificationsAtLaunch() throws {
        let path = #filePath.replacingOccurrences(of: "LullTests/OnboardingTests.swift", with: "Lull/App/RootView.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertFalse(src.contains("requestPermission"), "onboarding asks, with a reason, at its end")
        XCTAssertTrue(src.contains("shouldAskForNotifications"), "Home asks at most once, only for an account that skipped onboarding")
    }

    // MARK: What the planner needs (agreed with the planner agent)

    func testToolManifestIsTheAgreedList() {
        XCTAssertEqual(DeviceInfo.supportedTools, [
            "update_plan@1", "set_sleep_gradient@1", "show_decision@1", "ask_question@1", "set_profile_fact@1", "reply@1",
            "log_event@1", "edit_event@1", "delete_event@1", "get_events@1", "get_daily_summaries@1", "get_profile@1", "get_age_reference@1",
            "feed_prep_push@1"])
    }

    func testManifestGoesWithoutAPushToken() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"device":{"id":"d"}}"#) }
        try await http().registerDevice(DeviceInfo(appBuild: "1.0 (7)"))
        let b = try XCTUnwrap(try JSONSerialization.jsonObject(with: HTTPStub.requests[0].body) as? [String: Any])
        XCTAssertEqual(Set(b.keys), ["platform", "appBuild", "toolManifest"], "no token yet: the server takes any of the fields")
        XCTAssertEqual(b["toolManifest"] as? [String], DeviceInfo.supportedTools)
        XCTAssertEqual(HTTPStub.requests[0].request.httpMethod, "PATCH")
    }

    func testRegistrarSendsTheManifestOnceAndAgainAfterAFailureOrSignOut() async throws {
        let mock = MockAPIClient(clock: { self.now }, seed: false)
        let r = DeviceRegistrar(api: mock)
        mock.failOnce["registerDevice"] = .offline
        await r.registerManifest()
        XCTAssertFalse(r.manifestSent)
        await r.registerManifest()
        XCTAssertTrue(r.manifestSent)
        XCTAssertEqual(mock.registerCount, 2)
        await r.registerManifest()
        XCTAssertEqual(mock.registerCount, 2, "once is enough")
        XCTAssertNil(mock.lastDevice?.apnsToken)
        r.reset()
        await r.registerManifest()
        XCTAssertEqual(mock.registerCount, 3, "the next account registers again")
    }

    func testPushTokenRegistrationAlsoCarriesTheManifest() async throws {
        let mock = MockAPIClient(clock: { self.now }, seed: false)
        let r = DeviceRegistrar(api: mock)
        await r.register(token: String(repeating: "ab", count: 32), build: "1.0 (9)")
        XCTAssertEqual(mock.lastDevice?.toolManifest, DeviceInfo.supportedTools)
        XCTAssertTrue(r.manifestSent)
    }

    func testTheManifestIsSentBeforeTheQuestionsAndThePlan() async throws {
        let (store, mock, _) = try makeStore()
        XCTAssertNil(mock.lastDevice)
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Mika"; m.baby.birthDate = day(1, 8, month: 10); m.baby.feeding = ["breast"]; m.baby.pronoun = .he
        _ = await m.saveBaby()
        XCTAssertEqual(mock.lastDevice?.toolManifest, DeviceInfo.supportedTools, "sent as soon as the baby is saved")
        m.step = .questions
        await m.loadQuestions()
        XCTAssertNotNil(m.questionSet, "the server hands out questions only to a device that lists ask_question@1")
        await m.makePlan()
        XCTAssertEqual(m.planState, .ready)
    }

    func testWithoutTheManifestTheServerAnswers409AndTheFlowGoesOn() async throws {
        let (store, mock, _) = try makeStore()
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true })
        m.step = .questions
        await m.loadQuestions()
        XCTAssertTrue(m.questionsSkipped, "409 tools_missing: skipped, not an error")
        m.step = .plan
        await m.makePlan()
        XCTAssertEqual(m.planState, .notReady)
        XCTAssertNil(m.error)
    }

    func testSetupProblemOnTheServerIsNotBlamedOnTheParent() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key; m.keyText = "sk-or-v1-abcdef123456"
        mock.failOnce["key"] = .server(503, #"{"error":{"code":"encryption_unavailable","message":"no key"}}"#)
        let ok = await m.saveKey()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.error, "Lull's server cannot keep keys yet. That is a setup problem on our side, not yours. Try again later.")
        XCTAssertEqual(m.keyText, "sk-or-v1-abcdef123456")
    }

    func testClosedQuestionSetIsNotAnError() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        await m.loadQuestions()
        for item in m.questionSet!.items { m.answerQuestion(option: item.options.first ?? "x") }
        mock.failOnce["answer"] = .server(409, #"{"error":{"code":"question_closed","message":"expired"},"update":{}}"#)
        let ok = await m.submitAnswers()
        XCTAssertTrue(ok, "expired, replaced or done already: nothing to send")
        XCTAssertEqual(m.step, .backfill)
        XCTAssertNil(m.error)
    }

    func testAnswersWaitForAModelTurn() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"messages":[]}"#) }
        _ = try await http().answerQuestion(id: "oq", answers: [QuestionAnswer(itemId: "a", option: "x", text: nil, skipped: false)])
        XCTAssertGreaterThanOrEqual(HTTPStub.requests[0].request.timeoutInterval, 90, "the server runs a model turn after the last answer")
    }

    func testReasoningOffFromTheServerIsAccepted() throws {
        let s = try LullJSON.decoder.decode(SettingsDTO.self, from: Data(#"{"model":"a/b","reasoning":"off","shortlist":[{"id":"a/b","name":"B"}]}"#.utf8))
        XCTAssertEqual(s.reasoning, "off")
        XCTAssertNil(s.todayCostUsd)
    }

    func testPlanUpdateWithTheNewFieldsDecodes() throws {
        let json = #"{"plan":{"rows":[{"id":"r","kind":"nap","earliest":"2026-12-08T13:00:00Z","likely":"2026-12-08T13:30:00Z","latest":"2026-12-08T14:00:00Z","sleepEventId":"e1","confidence":"high"}],"status":"flagged","note":"check this","createdAt":"2026-12-08T12:00:00Z"},"activeStatuses":[],"replanAt":"2026-12-08T12:00:25Z"}"#
        let u = try LullJSON.decoder.decode(PlanUpdate.self, from: Data(json.utf8))
        XCTAssertEqual(u.plan?.rows.count, 1)
        XCTAssertEqual(u.plan?.status, "flagged")
        XCTAssertNotNil(u.replanAt)
    }
}
