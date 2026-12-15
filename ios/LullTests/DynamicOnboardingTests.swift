import XCTest
import SwiftData
@testable import Lull

@MainActor final class DynamicOnboardingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 0))!
    }

    func makeEnv(tier: BillingTier = .free, complimentary: Bool = false) throws -> (AppStore, MockAPIClient, BillingManager) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false, hasKey: false)
        mock.calendar = cal
        mock.billingStatusValue = tier == .free ? .free : .sample(tier: tier, isComplimentary: complimentary)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.afterSignIn(baby: mock.baby)
        let billing = BillingManager(api: mock, backend: MockStoreKitBackend())
        return (store, mock, billing)
    }

    func fillBaby(_ m: OnboardingModel) {
        m.baby.name = "Mika"
        m.baby.pronoun = .she
        m.baby.birthDate = cal.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
        m.baby.feeding = ["breast"]
    }

    func testManagedPathSkipsOpenRouterAndModelSteps() async throws {
        let (store, mock, billing) = try makeEnv(tier: .free)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        fillBaby(m)

        let saved = await m.saveBaby()
        XCTAssertTrue(saved)
        XCTAssertEqual(m.step, .planPicker)
        XCTAssertEqual(m.activeSteps, [.baby, .planPicker, .questions, .backfill, .plan, .notifications])

        // Back from planPicker before subscribing returns to baby.
        m.back()
        XCTAssertEqual(m.step, .baby)
        _ = await m.saveBaby()
        XCTAssertEqual(m.step, .planPicker)

        let bought = await m.chooseManagedPlan(tier: .standard, cadence: .monthly)
        XCTAssertTrue(bought)
        XCTAssertEqual(m.path, .managed)
        XCTAssertEqual(m.step, .questions)
        XCTAssertFalse(m.activeSteps.contains(.key))
        XCTAssertFalse(m.activeSteps.contains(.model))

        // Back from first question after subscribing skips planPicker and returns to baby (never traps on planPicker or .model).
        m.back()
        XCTAssertEqual(m.step, .baby)
        _ = await m.saveBaby()
        XCTAssertEqual(m.step, .questions)
    }

    func testManagedBackAfterAnswersSentDoesNotReopenClosedQuestions() async throws {
        let (store, mock, billing) = try makeEnv(tier: .free)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        fillBaby(m)
        _ = await m.saveBaby()
        let bought = await m.chooseManagedPlan(tier: .standard, cadence: .monthly)
        XCTAssertTrue(bought)
        m.questionSet = QuestionDTO(id: MockAPIClient.onboardingSetID,
                                    items: [QuestionItem(id: "i1", text: "Wake time?", options: ["7am"])],
                                    askedAt: clockNow, expiresAt: clockNow.addingTimeInterval(3600))
        m.answerQuestion(option: "7am")
        let submitted = await m.submitAnswers()
        XCTAssertTrue(submitted)
        XCTAssertEqual(m.step, .backfill)
        XCTAssertTrue(m.answersSent)

        // Back from backfill after answers were sent goes to baby (skipping planPicker), and Continue goes straight back to backfill.
        m.back()
        XCTAssertEqual(m.step, .baby)
        let resaved = await m.saveBaby()
        XCTAssertTrue(resaved)
        XCTAssertEqual(m.step, .backfill, "already-answered questions are never reopened")
    }

    func testBYOKPathIncludesKeyAndModelStepsAndWalksBackCleanly() async throws {
        let (store, mock, billing) = try makeEnv(tier: .free)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        fillBaby(m)
        _ = await m.saveBaby()
        XCTAssertEqual(m.step, .planPicker)

        let bought = await m.chooseBYOKPlan(cadence: .annual)
        XCTAssertTrue(bought)
        XCTAssertEqual(m.path, .byok)
        XCTAssertEqual(m.step, .key)
        XCTAssertEqual(m.activeSteps, [.baby, .planPicker, .key, .model, .questions, .backfill, .plan, .notifications])

        m.keyText = "sk-or-v1-testkey123456"
        let keySaved = await m.saveKey()
        XCTAssertTrue(keySaved)
        XCTAssertEqual(m.step, .model)
        let modelSaved = await m.saveModel()
        XCTAssertTrue(modelSaved)
        XCTAssertEqual(m.step, .questions)

        m.back()
        XCTAssertEqual(m.step, .model)
        m.back()
        XCTAssertEqual(m.step, .key)
        m.back()
        XCTAssertEqual(m.step, .baby, "already subscribed BYOK user skips planPicker on Back")
    }

    func testFreePathSkipsAIAndFinishesToHome() async throws {
        let (store, mock, billing) = try makeEnv(tier: .free)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        fillBaby(m)
        _ = await m.saveBaby()
        XCTAssertEqual(m.step, .planPicker)

        m.continueFree()
        XCTAssertEqual(m.path, .free)
        XCTAssertFalse(store.onboardingPending, "free user lands directly on Home")
        XCTAssertNil(mock.keyReceived)
        XCTAssertTrue(mock.planReasons.isEmpty)
    }

    func testCompedManagedFamilySkipsPlanPickerKeyAndModel() async throws {
        let (store, mock, billing) = try makeEnv(tier: .pro, complimentary: true)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        fillBaby(m)

        let saved = await m.saveBaby()
        XCTAssertTrue(saved)
        XCTAssertEqual(m.path, .managed)
        XCTAssertEqual(m.step, .questions)
        XCTAssertEqual(m.activeSteps, [.baby, .questions, .backfill, .plan, .notifications])

        m.back()
        XCTAssertEqual(m.step, .baby)
    }

    func testCompedBYOKFamilySkipsPlanPickerToKey() async throws {
        let (store, mock, billing) = try makeEnv(tier: .byok, complimentary: true)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        fillBaby(m)

        let saved = await m.saveBaby()
        XCTAssertTrue(saved)
        XCTAssertEqual(m.path, .byok)
        XCTAssertEqual(m.step, .key)
        XCTAssertEqual(m.activeSteps, [.baby, .key, .model, .questions, .backfill, .plan, .notifications])
    }

    func testAddBabyInFreeModeSkipsQuestionsBackfillAndPlan() async throws {
        let (store, mock, billing) = try makeEnv(tier: .free)
        await billing.refreshStatus()
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing, adding: true)
        XCTAssertEqual(m.activeSteps, [.baby])
        fillBaby(m)
        let saved = await m.saveBaby()
        XCTAssertTrue(saved)
        XCTAssertTrue(m.askShowNewBaby, "free mode skips AI questions, backfill, and first plan")
        XCTAssertEqual(m.step, .baby)
        XCTAssertTrue(mock.planReasons.isEmpty)
    }

    func testSubmitAnswers402DoesNotMasqueradeAs409Closed() async throws {
        let (store, mock, billing) = try makeEnv(tier: .standard)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow },
                                requestNotifications: { true }, billing: billing)
        m.step = .questions
        m.questionSet = QuestionDTO(id: "q1", items: [QuestionItem(id: "i1", text: "Nap length?", options: ["Short", "Long"])],
                                    askedAt: clockNow, expiresAt: clockNow.addingTimeInterval(3600))
        m.answerQuestion(option: "Short")
        mock.failOnce["answer"] = .server(402, #"{"error":{"code":"subscription_required","message":"Subscription required."}}"#)

        let ok = await m.submitAnswers()
        XCTAssertFalse(ok)
        XCTAssertFalse(m.answersSent, "402 must not be treated like 409 question_closed")
        XCTAssertEqual(m.step, .questions)
        XCTAssertNotNil(m.error)
    }
}
