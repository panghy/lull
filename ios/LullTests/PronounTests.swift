import XCTest
import SwiftData
@testable import Lull

/// He / She / They: one helper for every string about the baby, a choice in onboarding and Settings, a one-time card on Home.
@MainActor final class PronounTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var containers: [ModelContainer] = []
    let now = Date(timeIntervalSince1970: 1_796_731_200)

    // MARK: The helper

    func testEveryFormOfEveryPronoun() {
        let he = BabyRef(name: nil, pronoun: .he), she = BabyRef(name: nil, pronoun: .she), they = BabyRef(name: nil, pronoun: .they)
        XCTAssertEqual([he.subject, she.subject, they.subject], ["he", "she", "they"])
        XCTAssertEqual([he.Subject, she.Subject, they.Subject], ["He", "She", "They"])
        XCTAssertEqual([he.object, she.object, they.object], ["him", "her", "them"])
        XCTAssertEqual([he.possessive, she.possessive, they.possessive], ["his", "her", "their"])
        XCTAssertEqual([he.Possessive, she.Possessive, they.Possessive], ["His", "Her", "Their"])
        XCTAssertEqual([he.isForm, she.isForm, they.isForm], ["he is", "she is", "they are"])
        XCTAssertEqual([he.Is, she.Is, they.Is], ["He is", "She is", "They are"])
        XCTAssertEqual([he.contraction, she.contraction, they.contraction], ["he's", "she's", "they're"])
        XCTAssertEqual([he.Contraction, she.Contraction, they.Contraction], ["He's", "She's", "They're"])
    }

    func testNoPronounReadsAsThey() {
        XCTAssertEqual(BabyRef(baby: nil).pronoun, .they)
        XCTAssertEqual(BabyRef(baby: BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: nil)).object, "them")
        XCTAssertEqual(Pronoun(raw: "she"), .she)
        XCTAssertEqual(Pronoun(raw: "robot"), nil, "an unknown value is not a choice")
    }

    func testTheNameReadsBetterWhereItIsUsed() {
        let r = BabyRef(name: "Mika", pronoun: .she)
        XCTAssertEqual(r.nameOr("him"), "Mika")
        XCTAssertEqual(BabyRef(name: nil, pronoun: .she).nameOr("her"), "her")
        XCTAssertEqual(BabyRef(name: "  ", pronoun: .she).nameOr("her"), "her", "a blank name is no name")
        XCTAssertEqual(r.possessiveName, "Mika's")
        XCTAssertEqual(BabyRef(name: nil, pronoun: .he).possessiveName, "his")
    }

    // MARK: Decoding and the patch

    func testTheBabyCarriesThePronoun() throws {
        let b = try LullJSON.decoder.decode(BabyDTO.self, from: Data(#"{"id":"b","name":"Mika","birthDate":null,"dueDate":null,"feedingTypes":[],"pronoun":"she"}"#.utf8))
        XCTAssertEqual(b.pronoun, "she")
        let old = try LullJSON.decoder.decode(BabyDTO.self, from: Data(#"{"id":"b","name":null,"birthDate":null,"dueDate":null,"feedingTypes":[]}"#.utf8))
        XCTAssertNil(old.pronoun, "an older server says nothing")
        let odd = try LullJSON.decoder.decode(BabyDTO.self, from: Data(#"{"id":"b","name":null,"birthDate":null,"dueDate":null,"feedingTypes":[],"pronoun":7}"#.utf8))
        XCTAssertNil(odd.pronoun, "one odd field does not break the baby")
    }

    func testThePatchBodies() throws {
        var d = BabyDraft(now: now, calendar: cal)
        d.name = "Mika"; d.birthDateChosen = true; d.feeding = ["breast"]; d.pronoun = .she
        let f = try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(d.fields(calendar: cal))) as? [String: Any]
        XCTAssertEqual(f?["pronoun"] as? String, "she")
        let only = try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(BabyPatch(pronoun: .they))) as? [String: Any]
        XCTAssertEqual(only as? [String: String], ["pronoun": "they"])
    }

    // MARK: Onboarding

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.now }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.now }, calendar: cal), mock)
    }

    func testTheBabyStepNeedsAPronoun() {
        var d = BabyDraft(now: now, calendar: cal)
        d.name = "Mika"; d.birthDateChosen = true; d.feeding = ["breast"]
        XCTAssertEqual(d.validationError(now: now, calendar: cal), "Choose he, she or they.")
        d.pronoun = .they
        XCTAssertNil(d.validationError(now: now, calendar: cal))
    }

    func testOnboardingSavesThePronounWithTheBaby() async throws {
        let (store, mock) = try makeStore()
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.now }, requestNotifications: { true }, registerDevice: { await registrar.registerManifest() })
        m.baby.name = "Mika"; m.baby.birthDate = cal.date(byAdding: .weekOfYear, value: -12, to: now)!; m.baby.feeding = ["breast"]
        m.baby.pronoun = .she
        let ok = await m.saveBaby()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.baby.pronoun, "she")
        XCTAssertEqual(store.baby?.pronoun, "she", "the store has it at once")
        XCTAssertEqual(BabyRef(baby: store.baby).pronoun, .she)
    }

    func testAnExistingBabyPrefillsThePronoun() async throws {
        let (store, mock) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: "2026-09-16", dueDate: nil, feedingTypes: ["breast"], pronoun: "she")
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.now }, requestNotifications: { true }, registerDevice: { await registrar.registerManifest() })
        await m.loadExistingBaby()
        XCTAssertEqual(m.baby.pronoun, .she)
    }

    // MARK: Settings

    func testSettingsChangesThePronounWithAPartialPatch() async throws {
        let (store, mock) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: "2026-09-16", dueDate: nil, feedingTypes: ["breast"], pronoun: nil)
        store.setBaby(mock.baby)
        let s = SettingsModel(api: mock, store: store)
        await s.setPronoun(.she)
        XCTAssertEqual(mock.baby.pronoun, "she")
        XCTAssertEqual(mock.baby.name, "Mika", "nothing else changed")
        XCTAssertEqual(store.baby?.pronoun, "she")
        XCTAssertNil(s.error)
    }

    func testAFailedChangeKeepsTheOldChoiceAndSaysSo() async throws {
        let (store, mock) = try makeStore()
        store.setBaby(BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "he"))
        mock.failOnce["baby"] = .offline
        let s = SettingsModel(api: mock, store: store)
        await s.setPronoun(.she)
        XCTAssertEqual(store.baby?.pronoun, "he")
        XCTAssertNotNil(s.pronounError)
    }

    func testTheBabyIsRememberedAcrossARelaunch() throws {
        let (store, mock) = try makeStore()
        store.setBaby(BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "she"))
        let again = AppStore(api: mock, context: store.context, session: store.session, clock: { self.now }, calendar: cal)
        XCTAssertEqual(again.baby?.pronoun, "she")
    }

    func testTheSyncBringsThePronounOfAnotherPhone() async throws {
        let (store, mock) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "she")
        await store.refresh()
        XCTAssertEqual(store.baby?.pronoun, "she")
    }

    func testAPageReadBeforeAChangeDoesNotPutTheOldPronounBack() async throws {
        let (store, mock) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "he")
        store.setBaby(mock.baby)
        mock.onSnapshot = { [unowned mock] in mock.onSnapshot = nil; await store.choosePronoun(.she) }   // the change lands while the pull is out
        await store.refresh()
        XCTAssertEqual(store.baby?.pronoun, "she", "the page said he, but it was read before the change")
        await store.refresh()
        XCTAssertEqual(store.baby?.pronoun, "she", "the next pull agrees")
    }

    func testSigningOutRegistersTheButtonsAgain() throws {
        let (store, _) = try makeStore()
        var calls = 0
        store.onPronounChanged = { calls += 1 }
        store.setBaby(BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "she"))
        XCTAssertEqual(calls, 1)
        store.wipeLocal()
        XCTAssertEqual(calls, 2, "after sign-out the buttons go back to they")
        XCTAssertEqual(store.ref.pronoun, .they)
        store.wipeLocal()
        XCTAssertEqual(calls, 2, "nothing to change the second time")
    }

    func testASecondTapWhileSavingSendsNothing() async throws {
        let (store, mock) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: nil)
        store.setBaby(mock.baby)
        mock.onPatchBaby = { [unowned mock] in mock.onPatchBaby = nil; await store.choosePronoun(.he) }   // the second tap, during the first save
        await store.choosePronoun(.she)
        XCTAssertEqual(mock.patchBabyCalls, 1)
        XCTAssertEqual(store.baby?.pronoun, "she")
    }

    func testAFailedPronounShowsInItsOwnPlaceNotUnderTheKey() async throws {
        let (store, mock) = try makeStore()
        store.setBaby(BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "he"))
        mock.failOnce["baby"] = .offline
        let s = SettingsModel(api: mock, store: store)
        s.error = "That key was refused."
        await s.setPronoun(.she)
        XCTAssertEqual(s.pronounError, "Could not save that. Try again.")
        XCTAssertEqual(s.error, "That key was refused.", "the key's message is its own")
        await s.setPronoun(.she)
        XCTAssertNil(s.pronounError)
        XCTAssertEqual(s.error, "That key was refused.", "a good change does not clear the key's message")
    }

    // MARK: The card on Home

    func testTheCardShowsOnceForAnAccountWithoutAPronoun() throws {
        let (store, _) = try makeStore()
        XCTAssertFalse(store.shouldAskPronoun, "no baby yet: onboarding asks")
        store.setBaby(BabyDTO(id: "b", name: "Mika", birthDate: "2026-09-16", dueDate: nil, feedingTypes: [], pronoun: nil))
        XCTAssertTrue(store.shouldAskPronoun)
        store.dismissPronounCard()
        XCTAssertFalse(store.shouldAskPronoun, "asked once")
        let again = AppStore(api: store.api, context: store.context, session: store.session, clock: { self.now }, calendar: cal)
        XCTAssertFalse(again.shouldAskPronoun, "and not again after a relaunch")
    }

    func testTheCardGoesWhenAPronounIsSet() async throws {
        let (store, mock) = try makeStore()
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: "2026-09-16", dueDate: nil, feedingTypes: [], pronoun: nil)
        store.setBaby(mock.baby)
        XCTAssertTrue(store.shouldAskPronoun)
        await store.choosePronoun(.she)
        XCTAssertFalse(store.shouldAskPronoun)
        XCTAssertEqual(mock.baby.pronoun, "she")
    }

    func testAnAccountThatAlreadyHasOneIsNeverAsked() throws {
        let (store, _) = try makeStore()
        store.setBaby(BabyDTO(id: "b", name: "Mika", birthDate: nil, dueDate: nil, feedingTypes: [], pronoun: "he"))
        XCTAssertFalse(store.shouldAskPronoun)
    }

    // MARK: Strings

    func testTheStatusLinesFollowThePronoun() {
        func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
        let g = Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10))
        let row = PlanRow(id: "n", kind: "nap", earliest: t(14, 55), likely: t(14, 55), latest: t(15, 10), gradient: g)
        let bed = PlanRow(id: "b", kind: "bedtime", earliest: t(19), likely: t(19), latest: t(19, 20))
        let p = PlanDTO(rows: [row, bed], dayStart: t(7), createdAt: t(7))
        let sleep = EventDTO(id: "s", type: EventKind.sleep, start: t(11), end: t(12, 38), updatedAt: t(12, 38))
        let h = HomeModel.make(events: [sleep], plan: p, now: t(14, 50), calendar: cal)
        XCTAssertEqual(h.headline(now: t(14, 50), calendar: cal, baby: BabyRef(name: nil, pronoun: .she)), "Put her down by 3:10pm.")
        XCTAssertEqual(h.headline(now: t(14, 50), calendar: cal, baby: BabyRef(name: nil, pronoun: .they)), "Put them down by 3:10pm.")
        XCTAssertEqual(h.headline(now: t(14, 50), calendar: cal, baby: BabyRef(name: "Mika", pronoun: .she)), "Put Mika down by 3:10pm.")
        XCTAssertEqual(HomeModel.firstLogLine(BabyRef(name: nil, pronoun: .she)), "Log her first sleep or feed")
        XCTAssertEqual(HomeModel.firstLogLine(BabyRef(name: "Mika", pronoun: .she)), "Log Mika's first sleep or feed")
    }

    func testTheNudgesAndTheirButtonsFollowThePronoun() {
        func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
        let g = Gradient(mustDownBy: t(15, 10), shouldWakeBy: t(16), mustWakeBy: t(16, 30))
        let p = PlanDTO(rows: [PlanRow(id: "n", kind: "nap", earliest: t(14), likely: t(14, 30), latest: t(15), gradient: g)], dayStart: t(7), createdAt: t(7))
        let n = LocalNudges()
        n.calendar = cal
        n.baby = { BabyRef(name: nil, pronoun: .she) }
        let titles = n.points(plan: p, events: [], now: t(12)).map(\.title)
        XCTAssertTrue(titles.contains("Put her down now"), "\(titles)")
        XCTAssertTrue(titles.contains("Wake her now"))
        XCTAssertTrue(titles.contains { $0.hasPrefix("Wake her by") })
        n.baby = { BabyRef(name: nil, pronoun: .they) }
        XCTAssertTrue(n.points(plan: p, events: [], now: t(12)).map(\.title).contains("Put them down now"))
        let actions = NotificationSetup.categories(baby: BabyRef(name: nil, pronoun: .she)).flatMap(\.actions).map(\.title)
        XCTAssertTrue(actions.contains("Let her sleep"))
        XCTAssertTrue(NotificationSetup.categories(baby: BabyRef(name: nil, pronoun: .they)).flatMap(\.actions).map(\.title).contains("Let them sleep"))
        // the buttons read like the banner's, with no name or pronoun but "Let <object> sleep"
        XCTAssertEqual(Set(actions), ["Wake now", "10 more minutes", "Let her sleep", "Putting down", "Not tired", "Feeding", "Skip"])
    }

    func testTheLogSheetAndTheSavedLineFollowThePronoun() throws {
        let she = BabyRef(name: nil, pronoun: .she)
        XCTAssertEqual(LogText.didntFinish(she), "She didn't finish")
        XCTAssertEqual(LogText.didntFinish(BabyRef(name: nil, pronoun: .they)), "They didn't finish")
        XCTAssertEqual(LogText.drank(she), "She drank")
        XCTAssertEqual(LogText.asleepButton(she), "She's asleep")
        XCTAssertEqual(LogText.awakeButton(BabyRef(name: nil, pronoun: .they)), "They're awake")
        XCTAssertEqual(LogText.alreadyAsleep(she), "She is already asleep (another phone logged it).")
        XCTAssertEqual(LogText.feedEnded("2:10", she), "Feed ended at 2:10 when she fell asleep")
        XCTAssertEqual(LogText.feedEnded("2:10", BabyRef(name: "Mika", pronoun: .she)), "Feed ended at 2:10 when Mika fell asleep")
    }

    func testTheOnboardingCopyFollowsThePronoun() {
        let they = BabyRef(name: nil, pronoun: .they)
        XCTAssertEqual(OnboardingText.nameField(they), "Their name")
        XCTAssertEqual(OnboardingText.tellMeAbout(they), "Tell me about them")
        XCTAssertEqual(OnboardingText.birthDateInFuture(they), "Their birth date cannot be in the future.")
        XCTAssertEqual(OnboardingText.bornEarly(they), "They were born early")
        XCTAssertEqual(OnboardingText.howFed(they), "How are they fed?")
        XCTAssertEqual(OnboardingText.howFed(BabyRef(name: nil, pronoun: .she)), "How is she fed?")
        XCTAssertEqual(OnboardingText.putDownAndWake(BabyRef(name: nil, pronoun: .she)),
                       "Lull can tell you when to put her down and when to wake her, also when the app is closed. Allow notifications to get those nudges.")
        XCTAssertEqual(OnboardingText.napBeforeWake(they), "A nap starts before they woke up.")
    }

    // MARK: The keyboard

    func testReturnAndDoneAreOnTheBabyNameField() {
        XCTAssertEqual(KeyboardPolicy.key(for: .babyName), .done)
        XCTAssertEqual(KeyboardPolicy.key(for: .key), .done)
        XCTAssertEqual(KeyboardPolicy.key(for: .chat), .send)
    }

    func testAlertsLeadWithTheNameAndLeaveOutALongOne() {
        func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
        let g = Gradient(mustDownBy: t(15, 10), shouldWakeBy: t(16), mustWakeBy: t(16, 30))
        let p = PlanDTO(rows: [PlanRow(id: "n", kind: "nap", earliest: t(14), likely: t(14, 30), latest: t(15), gradient: g)], dayStart: t(7), createdAt: t(7))
        let n = LocalNudges(); n.calendar = cal
        n.baby = { BabyRef(name: "Milo", pronoun: .they) }
        let pts = n.points(plan: p, events: [], now: t(12))
        let down = pts.first { $0.title.hasPrefix("Put") }
        XCTAssertEqual(down?.title, "Put Milo down now")
        XCTAssertEqual(down?.body, "Milo is past the ideal window.", "after a name the verb is for one person, also for they")
        XCTAssertTrue(pts.contains { $0.title == "Wake Milo now" })
        n.baby = { BabyRef(name: "A name that is much longer than twenty", pronoun: .she) }
        let long = n.points(plan: p, events: [], now: t(12))
        XCTAssertEqual(long.first { $0.title.hasPrefix("Put") }?.title, "Put her down now", "a long name is left out, the pronoun stands in")
        XCTAssertEqual(long.first { $0.title.hasPrefix("Put") }?.body, "She is past the ideal window.")
    }
}
