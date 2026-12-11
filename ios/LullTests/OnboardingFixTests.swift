import XCTest
import SwiftData
@preconcurrency import UserNotifications
@testable import Lull

/// Regression tests for the review of the onboarding PR (panghy/lull#4). Each test names its item.
@MainActor final class OnboardingFixTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        clockNow = now
    }

    func day(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))!
    }

    func makeStore(api: MockAPIClient? = nil, container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock, session)
    }

    func makeModel(store: AppStore, mock: MockAPIClient, now override: Date? = nil, signOut: @escaping () async -> Void = {}) -> OnboardingModel {
        let registrar = DeviceRegistrar(api: mock)
        return OnboardingModel(store: store, api: mock, calendar: cal, now: { override ?? self.clockNow }, requestNotifications: { true },
                               registerDevice: { await registrar.registerManifest() }, signOut: signOut)
    }

    // MARK: 1. Dates are Gregorian, whatever calendar the phone uses

    func testBirthAndDueDatesAreGregorianOnEveryPhoneCalendar() {
        let birth = day(16, 12, month: 9), due = day(25, 12, month: 9)
        for id in [Calendar.Identifier.buddhist, .japanese, .persian, .islamicUmmAlQura, .hebrew, .gregorian] {
            var phone = Calendar(identifier: id); phone.timeZone = cal.timeZone
            var d = BabyDraft(now: now, calendar: phone)
            d.name = "Mika"; d.feeding = ["breast"]; d.pronoun = .he; d.birthDate = birth; d.hasDueDate = true; d.dueDate = due
            let f = d.fields(calendar: phone)
            XCTAssertEqual(f.birthDate, "2026-09-16", "\(id)")
            XCTAssertEqual(f.dueDate, "2026-09-25", "\(id)")
            XCTAssertNil(d.validationError(now: now, calendar: phone), "\(id)")
        }
    }

    func testDatesAreReadBackWithAGregorianCalendar() {
        var phone = Calendar(identifier: .buddhist); phone.timeZone = cal.timeZone
        let d = OnboardingModel.date("2026-09-16", calendar: phone)
        XCTAssertNotNil(d)
        let g = cal.dateComponents([.year, .month, .day], from: d!)
        XCTAssertEqual([g.year, g.month, g.day], [2026, 9, 16])
    }

    func testTheModelUsesAGregorianCalendarInThePhonesTimeZone() throws {
        var phone = Calendar(identifier: .buddhist); phone.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        let (store, mock, _) = try makeStore()
        let m = OnboardingModel(store: store, api: mock, calendar: phone, now: { self.now }, requestNotifications: { true })
        XCTAssertEqual(m.calendar.identifier, .gregorian)
        XCTAssertEqual(m.calendar.timeZone.identifier, "Asia/Bangkok")
    }

    // MARK: 2. The back-fill is written once, also after a restart

    func testBackfillIsNotWrittenAgainAfterARestart() async throws {
        let (store, mock, _) = try makeStore()
        let first = makeModel(store: store, mock: mock)
        first.backfill.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false)]
        _ = await first.writeBackfill()
        XCTAssertEqual(mock.liveEvents.filter { $0.type == EventKind.sleep }.count, 2)
        // the app was killed at the plan step: a new model on the same store (and a new store on the same cache)
        let (again, _, _) = try makeStore(api: mock, container: containers.last!)
        XCTAssertTrue(again.onboardingBackfillDone)
        let second = makeModel(store: again, mock: mock)
        second.backfill.naps = [.init(start: day(8, 9), end: day(8, 10), stillAsleep: false)]
        let ok = await second.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.liveEvents.filter { $0.type == EventKind.sleep }.count, 2, "no second night, no second naps")
        XCTAssertEqual(second.step, .plan)
    }

    func testBackfillIsSkippedWhenTodayAlreadyHasASleep() async throws {
        let (store, mock, _) = try makeStore()
        store.log(EventKind.sleep, start: day(8, 9), end: day(8, 10), payload: ["location": "crib"])
        await store.flush()
        let m = makeModel(store: store, mock: mock)
        m.backfill.naps = [.init(start: day(8, 12), end: day(8, 13), stillAsleep: false)]
        _ = await m.writeBackfill()
        XCTAssertEqual(mock.liveEvents.filter { $0.type == EventKind.sleep }.count, 1, "an account that already logged today is not filled again")
    }

    func testNewSignInStartsWithNoBackfillDone() throws {
        let (store, _, _) = try makeStore()
        store.markBackfillDone()
        store.afterSignIn(baby: BabyDTO(id: "b", name: nil, birthDate: nil, dueDate: nil, feedingTypes: []))
        XCTAssertFalse(store.onboardingBackfillDone)
        store.markBackfillDone()
        store.wipeLocal()
        XCTAssertFalse(store.onboardingBackfillDone)
    }

    // MARK: 3. Answers that cannot be sent do not trap the parent

    func answeredModel() async throws -> (OnboardingModel, MockAPIClient, AppStore) {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        await m.loadQuestions()
        for item in m.questionSet!.items { m.answerQuestion(option: item.options.first ?? "x") }
        return (m, mock, store)
    }

    func testFailedAnswersOfferSkipAndBack() async throws {
        let (m, mock, _) = try await answeredModel()
        mock.failOnce["answer"] = .offline
        let ok = await m.submitAnswers()
        XCTAssertFalse(ok)
        XCTAssertNotNil(m.error)
        XCTAssertTrue(m.canGoBack, "Back is there on this step")
        m.skipAnswers()
        XCTAssertEqual(m.step, .backfill)
        XCTAssertNil(m.error)
    }

    func testBackFromTheQuestionsGoesToTheModelAndComesBackToTheSameQuestions() async throws {
        let (m, _, _) = try await answeredModel()
        let set = m.questionSet?.id
        // all answered: Back steps through the questions one by one, then to the model
        for _ in 0..<(m.questionSet?.items.count ?? 0) { XCTAssertEqual(m.step, .questions); m.back() }
        XCTAssertEqual(m.step, .questions, "the first question again")
        m.back()
        XCTAssertEqual(m.step, .model)
        XCTAssertEqual(m.questionSet?.id, set)
    }

    func testAnswersTheServerCannotTakeAreSkippedLikeTheQuestions() async throws {
        for failure in [APIError.server(404, "<html>"), .server(409, #"{"error":{"code":"no_key"}}"#)] {
            let (m, mock, _) = try await answeredModel()
            mock.failOnce["answer"] = failure
            let ok = await m.submitAnswers()
            XCTAssertTrue(ok, "\(failure)")
            XCTAssertEqual(m.step, .backfill, "\(failure)")
            XCTAssertNil(m.error, "\(failure)")
        }
    }

    // MARK: 4. The night

    func testBedtimeAfterMidnightIsTheSameMorningNotYesterday() {
        var b = BackfillDraft(now: now, calendar: cal)
        // the picker keeps the date it had (yesterday) and changes the time
        b.bedtime = cal.date(bySettingHour: 0, minute: 30, second: 0, of: b.bedtime)!
        let s = b.settled(calendar: cal)
        XCTAssertEqual(s.bedtime, day(8, 0, 30))
        XCTAssertEqual(s.wakeTime.timeIntervalSince(s.bedtime), 6.5 * 3600, accuracy: 1)
        XCTAssertNil(b.validationError(now: now, calendar: cal))
    }

    func testEveningBedtimeStaysYesterday() {
        let b = BackfillDraft(now: now, calendar: cal)
        XCTAssertEqual(b.settled(calendar: cal).bedtime, day(7, 19, 30))
    }

    func testNightLongerThanSixteenHoursIsRefused() {
        var b = BackfillDraft(now: now, calendar: cal)
        b.bedtime = cal.date(bySettingHour: 14, minute: 0, second: 0, of: b.bedtime)!
        XCTAssertNotNil(b.validationError(now: now, calendar: cal), "17 hours")
        b.bedtime = cal.date(bySettingHour: 15, minute: 0, second: 0, of: b.bedtime)!
        XCTAssertNil(b.validationError(now: now, calendar: cal), "16 hours is the limit")
    }

    func testPickingAWakeTimeKeepsTheNightWithinADay() {
        var b = BackfillDraft(now: now, calendar: cal)
        b.wakeTime = cal.date(bySettingHour: 5, minute: 45, second: 0, of: b.wakeTime)!
        let s = b.settled(calendar: cal)
        XCTAssertEqual(s.wakeTime, day(8, 5, 45))
        XCTAssertEqual(s.bedtime, day(7, 19, 30))
    }

    func testOnboardingJustAfterMidnightHasNoInventedNight() {
        let late = day(8, 0, 20)
        let b = BackfillDraft(now: late, calendar: cal)
        XCTAssertFalse(b.includeNight, "today has barely begun: no default night")
        XCTAssertNil(b.validationError(now: late, calendar: cal))
    }

    func testTheSettledNightIsWhatIsWritten() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .backfill
        m.backfill.bedtime = cal.date(bySettingHour: 0, minute: 30, second: 0, of: m.backfill.bedtime)!
        _ = await m.writeBackfill()
        let night = try XCTUnwrap(mock.liveEvents.first { $0.type == EventKind.sleep })
        XCTAssertEqual(night.start, day(8, 0, 30))
    }

    // MARK: 5. Notifications on Home, once, for an account that skipped onboarding

    func testHomeAsksOnceWhenOnboardingDidNotAsk() throws {
        let (store, _, _) = try makeStore()
        XCTAssertTrue(store.shouldAskForNotifications(status: .notDetermined))
        XCTAssertFalse(store.shouldAskForNotifications(status: .authorized))
        XCTAssertFalse(store.shouldAskForNotifications(status: .denied))
        store.markNotificationPromptDone()
        XCTAssertFalse(store.shouldAskForNotifications(status: .notDetermined), "once")
        let (again, _, _) = try makeStore(container: containers.last!)
        XCTAssertFalse(again.shouldAskForNotifications(status: .notDetermined), "also after a restart")
        again.wipeLocal()
        XCTAssertTrue(again.shouldAskForNotifications(status: .notDetermined), "a new account asks again")
    }

    func testOnboardingEndsWithTheQuestionAnsweredEitherWay() async throws {
        for allow in [true, false] {
            let (store, mock, _) = try makeStore()
            let m = makeModel(store: store, mock: mock)
            await m.finish(allowNotifications: allow)
            XCTAssertFalse(store.shouldAskForNotifications(status: .notDetermined), "allow: \(allow): Home does not ask again")
        }
    }

    // MARK: Smaller items

    func testKeyAlreadyOnTheServerNeedsNoPaste() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .key
        await m.checkSavedKey()
        XCTAssertNotNil(m.savedKeyMasked)
        m.useSavedKey()
        XCTAssertEqual(m.step, .model)
        XCTAssertNotNil(m.chosenModel)
    }

    func testNoSavedKeyMeansTheFieldIsNeeded() async throws {
        let (store, mock, _) = try makeStore(api: MockAPIClient(clock: { self.now }, seed: false, hasKey: false))
        let m = makeModel(store: store, mock: mock)
        m.step = .key
        await m.checkSavedKey()
        XCTAssertNil(m.savedKeyMasked)
        mock.missingRoutes = ["settings"]
        await m.checkSavedKey()
        XCTAssertNil(m.savedKeyMasked)
        XCTAssertNil(m.error, "a missing settings route is not an error here")
    }

    func testParentCanSignOutFromOnboarding() async throws {
        let (store, mock, _) = try makeStore()
        var called = 0
        let m = makeModel(store: store, mock: mock) { called += 1 }
        await m.signOutFromOnboarding()
        XCTAssertEqual(called, 1)
    }

    func testQuestionsCanBeSkippedWhileWaiting() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .questions
        mock.onQuestions = { m.skipQuestionsWhileWaiting() }
        await m.loadQuestions()
        XCTAssertNil(m.questionSet, "the late answer is ignored")
        XCTAssertTrue(m.questionsSkipped)
    }

    func testPlanCanBeSkippedWhileWaitingAndALateAnswerStillReachesHome() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .plan
        mock.onPlan = { m.skipPlanWhileWaiting() }
        await m.makePlan()
        XCTAssertEqual(m.planState, .notReady)
        XCTAssertNotNil(store.plan, "the plan, when it arrives, is still used")
    }

    func testLatePlanAfterSignOutIsDropped() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.step = .plan
        mock.onPlan = { store.wipeLocal() }
        await m.makePlan()
        XCTAssertNil(store.plan)
        XCTAssertNotEqual(m.planState, .ready)
    }

    func testBirthDateMustBeChosen() throws {
        var d = BabyDraft(now: now, calendar: cal)
        d.name = "Mika"; d.feeding = ["breast"]; d.pronoun = .he
        XCTAssertFalse(d.birthDateChosen)
        XCTAssertEqual(d.validationError(now: now, calendar: cal), "Choose his birth date.")
        d.birthDateChosen = true
        XCTAssertNil(d.validationError(now: now, calendar: cal))
        var e = BabyDraft(now: now, calendar: cal)
        e.name = "Mika"; e.feeding = ["breast"]; e.pronoun = .he; e.birthDate = day(1, 8, month: 10)
        XCTAssertTrue(e.birthDateChosen, "picking a date counts")
        XCTAssertNil(e.validationError(now: now, calendar: cal))
    }

    func testTheServersBirthDateCountsAsChosen() async throws {
        let (store, mock, _) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["breast"])
        let m = makeModel(store: store, mock: mock)
        await m.loadExistingBaby()
        XCTAssertTrue(m.baby.birthDateChosen)
    }

    func testDueDateIsClearedWhenTurnedOff() async throws {
        let (store, mock, _) = try makeStore()
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Mika"; m.baby.birthDate = day(1, 8, month: 10); m.baby.feeding = ["breast"]; m.baby.pronoun = .he
        m.baby.hasDueDate = true; m.baby.dueDate = day(20, 8, month: 10)
        _ = await m.saveBaby()
        XCTAssertEqual(mock.baby.dueDate, "2026-10-20")
        m.step = .baby
        m.baby.hasDueDate = false
        _ = await m.saveBaby()
        XCTAssertNil(mock.baby.dueDate)
    }

    func testNameLengthIsCountedLikeTheServerCounts() {
        var d = BabyDraft(now: now, calendar: cal)
        d.name = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", count: 20)
        d.birthDate = day(1, 8, month: 10); d.feeding = ["breast"]; d.pronoun = .he
        XCTAssertEqual(d.name.count, 20)
        XCTAssertNotNil(d.validationError(now: now, calendar: cal), "over 100 UTF-16 units")
    }

    func testLateFactsDoNotOverwriteWhatWasTyped() async throws {
        let (store, mock, _) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Server Name", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["formula"])
        let m = makeModel(store: store, mock: mock)
        m.baby.name = "Typed"; m.baby.feeding = ["breast"]; m.baby.pronoun = .he
        await m.loadExistingBaby()
        XCTAssertEqual(m.baby.name, "Typed")
        XCTAssertEqual(m.baby.feeding, ["breast"])
    }
}
