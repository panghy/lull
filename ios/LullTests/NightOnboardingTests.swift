import XCTest
import SwiftData
@testable import Lull

/// LUL-121 (app half): at night the back-fill step asks "Right now, Milo is…" and starts the first plan from there. No new API: it
/// writes ordinary sleep and feed events, each exactly once.
@MainActor final class NightOnboardingTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; c.locale = Locale(identifier: "en_US_POSIX"); return c
    }()
    var clockNow = Date()
    var containers: [ModelContainer] = []

    /// 2026-12-09 at h:m (the morning after the 8th).
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    func make(now: Date, adding: Bool = false) async throws -> (OnboardingModel, AppStore, MockAPIClient) {
        clockNow = now
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.night121.\(UUID().uuidString)")!)
        return (model(store, mock, adding: adding), store, mock)
    }

    func model(_ store: AppStore, _ mock: MockAPIClient, adding: Bool = false) -> OnboardingModel {
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() }, adding: adding)
        m.baby.name = "Milo"; m.baby.pronoun = .he; m.baby.feeding = ["breast"]
        m.baby.birthDate = at(1, 12).addingTimeInterval(-90 * 86_400)
        m.step = .backfill
        return m
    }

    func sleeps(_ store: AppStore) -> [EventDTO] { store.events.filter { $0.type == EventKind.sleep }.sorted { $0.start < $1.start } }
    func onboardingSleeps(_ store: AppStore) -> [EventDTO] { sleeps(store).filter { $0.source != "chat" } }
    func feeds(_ store: AppStore) -> [EventDTO] { store.events.filter { $0.type == EventKind.breast } }

    // MARK: Which options show, by hour

    func testOptionsByHourAtTheBoundaries() {
        func opts(_ h: Int, _ m: Int, day: Int = 9) -> [OnboardingModel.NightChoice]? {
            let t = at(day, h, m)
            return BackfillDraft.isNight(now: t, calendar: cal) ? OnboardingModel.NightChoice.visible(now: t, calendar: cal) : nil
        }
        XCTAssertNil(opts(17, 59, day: 8), "17:59 is still the day")
        XCTAssertEqual(opts(18, 0, day: 8), [.asleep, .awake, .notInBed])
        XCTAssertEqual(opts(23, 59, day: 8), [.asleep, .awake, .notInBed])
        XCTAssertEqual(opts(0, 0), [.asleep, .awake])
        XCTAssertEqual(opts(3, 59), [.asleep, .awake])
        XCTAssertEqual(opts(4, 0), [.asleep, .awake, .upForDay])
        XCTAssertEqual(opts(4, 59), [.asleep, .awake, .upForDay], "04:59: Awake still shown")
        XCTAssertEqual(opts(5, 0), [.asleep, .upForDay], "05:00: a wake at 5:00 closes the night, so no Awake in the night")
        XCTAssertEqual(opts(5, 59), [.asleep, .upForDay])
        XCTAssertNil(opts(6, 0), "06:00: today's flow")
    }

    func testNothingIsPreselectedAndContinueWaitsForAChoice() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        XCTAssertTrue(m.nightMode)
        XCTAssertNil(m.nightChoice)
        XCTAssertFalse(m.canContinueBackfill)
        m.chooseNight(.asleep)
        XCTAssertTrue(m.canContinueBackfill)
    }

    func testAtSevenInTheMorningTheDayFlowIsUnchanged() async throws {
        let (m, store, _) = try await make(now: at(9, 7, 0))
        XCTAssertFalse(m.nightMode)
        XCTAssertTrue(m.canContinueBackfill, "today's flow has no required choice")
        XCTAssertTrue(m.backfill.includeNight, "the Add last night toggle is on as before")
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(sleeps(store).count, 1)
        XCTAssertNotNil(sleeps(store).first?.end, "last night is a finished sleep")
    }

    // MARK: Picker defaults and ranges

    func testDownAtDefaults() {
        XCTAssertEqual(OnboardingModel.defaultDownAt(now: at(9, 3, 15), calendar: cal), at(8, 19, 30), "after midnight: yesterday's 7:30 PM")
        XCTAssertEqual(OnboardingModel.defaultDownAt(now: at(8, 21, 0), calendar: cal), at(8, 19, 30), "after 7:30 PM: today's")
        XCTAssertEqual(OnboardingModel.defaultDownAt(now: at(8, 19, 30), calendar: cal), at(8, 19, 30))
        XCTAssertEqual(OnboardingModel.defaultDownAt(now: at(8, 18, 40), calendar: cal), at(8, 18, 25), "earlier than 7:30 PM: 15 minutes ago")
        XCTAssertEqual(OnboardingModel.defaultDownAt(now: at(9, 5, 59), calendar: cal), at(8, 19, 30))
    }

    func testWokeAtDefaultAndRanges() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.awake)
        XCTAssertEqual(m.downAt, at(8, 19, 30))
        XCTAssertEqual(m.wokeAt, at(9, 3, 10), "5 minutes ago")
        XCTAssertEqual(m.downAtEarliest, at(8, 11, 15), "16 hours before now")
        XCTAssertEqual(m.wokeAtEarliest, m.downAt, "Woke at is after Down for the night at")
    }

    // MARK: 1–2. Asleep for the night: one open sleep

    func testAsleepWritesOneOpenNightSleepAndHomeShowsAsleepSinceWithTheNightRing() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep)
        m.setDownAt(at(8, 20, 0))
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(m.step, .plan)
        let s = sleeps(store)
        XCTAssertEqual(s.count, 1, "exactly one sleep")
        XCTAssertEqual(s.first?.start, at(8, 20, 0))
        XCTAssertNil(s.first?.end, "open: the same as tapping Asleep")
        XCTAssertEqual(store.home.phase, .asleep)
        XCTAssertEqual(store.home.since, at(8, 20, 0))
        XCTAssertTrue(store.home.isNight, "the night ring")
        XCTAssertEqual(OnboardingText.asleepSince(at(8, 20, 0), calendar: cal), "Asleep since 8:00 PM")
    }

    func testAfterAnOpenNightIsWrittenThereIsStillExactlyOneOpenSleepAtFourTwentySeven() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0))
        _ = await m.writeBackfill()
        clockNow = at(9, 4, 27)
        XCTAssertEqual(store.home.phase, .asleep, "04:27: still the open night: Asleep is not offered as a new sleep")
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.count, 1)
        XCTAssertEqual(sleeps(store).filter { $0.end == nil }.first?.start, at(8, 20, 0))
    }

    // MARK: 3. Awake in the night: an ended sleep

    func testAwakeWritesAnEndedSleepAndLeavesNothingOpen() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.awake)
        m.setDownAt(at(8, 20, 0)); m.setWokeAt(at(9, 3, 5))
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        let s = sleeps(store)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s.first?.start, at(8, 20, 0))
        XCTAssertEqual(s.first?.end, at(9, 3, 5))
        XCTAssertNil(store.home.openSleep)
    }

    func testASleepAt0427AfterTheEndedNightCountsUnderTheNightNotAsANap() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.awake); m.setDownAt(at(8, 20, 0)); m.setWokeAt(at(9, 3, 5))
        _ = await m.writeBackfill()
        clockNow = at(9, 4, 27)
        let later = store.log(EventKind.sleep, start: at(9, 4, 27), payload: ["location": "crib"])
        XCTAssertTrue(HomeModel.isNightSleep(later, plan: nil, calendar: cal), "04:27 is before 5:00: the night")
        let counts = HistoryDay.counts(store.events.filter { cal.isDate($0.start, inSameDayAs: at(9, 12)) }, day: at(9, 12),
                                        allEvents: store.events, plan: nil, calendar: cal)
        XCTAssertFalse(counts.contains("nap"), "History does not count it as a nap: \(counts)")
    }

    // MARK: 4. Not in bed yet

    func testNotInBedWritesNothingForTheNightAndNapsAreStillAsked() async throws {
        let (m, store, _) = try await make(now: at(8, 21, 0))
        m.chooseNight(.notInBed)
        XCTAssertTrue(m.backfill.naps.isEmpty)
        m.addNap()
        XCTAssertEqual(m.backfill.naps.count, 1, "naps are asked as today")
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(sleeps(store).count, 1, "the nap only")
        XCTAssertNotNil(sleeps(store).first?.end)
        XCTAssertNil(store.home.openSleep)
        XCTAssertTrue(feeds(store).isEmpty, "no feed row for this choice")
    }

    // MARK: 5. Up for the day

    func testUpForTheDayWritesLastNightAsFinished() async throws {
        let (m, store, _) = try await make(now: at(9, 5, 30))
        m.chooseNight(.upForDay)
        m.setBedtime(at(8, 19, 30)); m.setWakeTime(at(9, 5, 20))
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        let s = sleeps(store)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s.first?.start, at(8, 19, 30))
        XCTAssertEqual(s.first?.end, at(9, 5, 20))
    }

    func testUpForTheDayAt0430AlsoWritesADayStartAtTheWakeTime() async throws {
        let (m, store, _) = try await make(now: at(9, 4, 30))
        m.chooseNight(.upForDay)
        m.setBedtime(at(8, 19, 30)); m.setWakeTime(at(9, 4, 20))
        _ = await m.writeBackfill()
        XCTAssertEqual(sleeps(store).count, 1)
        XCTAssertEqual(sleeps(store).first?.end, at(9, 4, 20))
        let d = store.events.filter { $0.type == EventKind.dayStart }
        XCTAssertEqual(d.count, 1, "the server needs it to close the night")
        XCTAssertEqual(d.first?.start, at(9, 4, 20))
        XCTAssertTrue(d.first?.payload.isEmpty == true)
    }

    func testTheDayFlowWritesNoDayStart() async throws {
        let (m, store, _) = try await make(now: at(9, 7, 0))
        _ = await m.writeBackfill()
        XCTAssertTrue(store.events.filter { $0.type == EventKind.dayStart }.isEmpty, "unchanged from today")
    }

    // MARK: The plan-ready summary

    func nightPlan() -> PlanDTO {
        let night = PlanRow(id: "b0", kind: PlanKind.bedtime, earliest: at(8, 19, 30), likely: at(8, 19, 30), latest: at(8, 19, 30),
                            gradient: Gradient(canWakeFrom: at(9, 6, 0), shouldWakeBy: at(9, 6, 45), mustWakeBy: at(9, 7, 15)), sleepEventId: "s1")
        let nap = PlanRow(id: "n1", kind: PlanKind.nap, earliest: at(9, 9), likely: at(9, 9, 30), latest: at(9, 10))
        let tonight = PlanRow(id: "b1", kind: PlanKind.bedtime, earliest: at(9, 19), likely: at(9, 19, 30), latest: at(9, 20))
        var plan = PlanDTO(rows: [tonight, nap, night], createdAt: at(9, 3))
        plan.night = NightDTO(sleepEventId: "s1", startedAt: at(8, 19, 30)); plan.nightKnown = true
        return plan
    }

    func testNightSummaryWhileAsleepNamesTheMorningWindow() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep); m.setDownAt(at(8, 19, 30))
        _ = await m.writeBackfill()
        XCTAssertNotNil(m.existingOpenSleep)
        XCTAssertEqual(m.planSummaryText(nightPlan()), "Asleep since 7:30 PM\nMorning 6:00\u{2060}–\u{2060}7:15\u{00A0}AM\nNext nap about 9:30 AM")
        Fmt.use24hOverride = true
        XCTAssertEqual(m.planSummaryText(nightPlan()), "Asleep since 19:30\nMorning 06:00\u{2060}–\u{2060}07:15\nNext nap about 09:30")
    }

    func testNightSummaryAwakeInTheNightUsesTheNightBeganLine() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.awake); m.setDownAt(at(8, 19, 30)); m.setWokeAt(at(9, 2, 0))
        _ = await m.writeBackfill()
        XCTAssertNil(m.existingOpenSleep)
        XCTAssertEqual(m.planSummaryText(nightPlan()), "Night began 7:30 PM\nMorning 6:00\u{2060}–\u{2060}7:15\u{00A0}AM\nNext nap about 9:30 AM")
        Fmt.use24hOverride = true
        XCTAssertEqual(m.planSummaryText(nightPlan()), "Night began 19:30\nMorning 06:00\u{2060}–\u{2060}07:15\nNext nap about 09:30")
    }

    func testTheNightExampleIsAboutNaps() {
        XCTAssertEqual(OnboardingText.nightExample, "For example: a 40-minute nap around 3.")
    }

    func testTheMorningRangeCannotBreakInsideItself() {
        let from = at(9, 6, 0), to = at(9, 7, 15)
        let line = OnboardingModel.morningWindow(from, to, calendar: cal)
        XCTAssertEqual(line, "Morning 6:00\u{2060}–\u{2060}7:15\u{00A0}AM")
        let range = String(line.dropFirst("Morning ".count))
        XCTAssertFalse(range.contains(" "), "no breakable space in the range")
        XCTAssertEqual(range.replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{00A0}", with: " "),
                       RingText.range(from, to, calendar: cal), "the same text as the ring's, only glued")
        Fmt.use24hOverride = true
        XCTAssertEqual(OnboardingModel.morningWindow(from, to, calendar: cal), "Morning 06:00\u{2060}–\u{2060}07:15")
        // a range across AM and PM keeps both halves together too
        Fmt.use24hOverride = false
        XCTAssertFalse(OnboardingModel.morningWindow(at(9, 11, 50), at(9, 12, 10), calendar: cal).dropFirst(8).contains(" "))
    }

    func testTheNightLineLeavesOutWhatIsMissingAndNeverUsesADot() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.awake); m.setDownAt(at(8, 19, 30)); m.setWokeAt(at(9, 2, 0))
        _ = await m.writeBackfill()
        var p = nightPlan()
        p.rows[2].gradient = Gradient(canWakeFrom: nil, shouldWakeBy: at(9, 6, 45), mustWakeBy: at(9, 7, 15))
        XCTAssertEqual(m.planSummaryText(p), "Night began 7:30 PM\nNext nap about 9:30 AM", "no canWakeFrom: no Morning line")
        p = nightPlan(); p.rows.removeAll { $0.kind == PlanKind.nap }
        XCTAssertEqual(m.planSummaryText(p), "Night began 7:30 PM\nMorning 6:00\u{2060}–\u{2060}7:15\u{00A0}AM", "no next nap: no nap line")
    }

    func testAnEndedNightGetsTheDayLine() async throws {
        let (m, _, _) = try await make(now: at(9, 7, 0))
        var p = nightPlan(); p.night = NightDTO(sleepEventId: "s1", startedAt: at(8, 19, 30), endedAt: at(9, 6, 30))
        XCTAssertEqual(m.planSummaryText(p), "Next nap about 9:30 AM · Bedtime about 7:30 PM")
    }

    func testAnUpForTheDayNapAfterTheMorningWakeIsRefusedInTheirOwnWords() async throws {
        let (m, store, _) = try await make(now: at(9, 5, 30))
        m.chooseNight(.upForDay)
        m.setBedtime(at(8, 19, 30)); m.setWakeTime(at(9, 4, 20))
        m.backfill.naps = [NapDraft(start: at(9, 5, 0), end: at(9, 5, 20), stillAsleep: false)]
        let ok = await m.writeBackfill()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.error, OnboardingText.napAfterWake(m.babyRef))
        XCTAssertTrue(m.error?.hasPrefix("A nap can't be after ") == true && m.error?.hasSuffix(" woke up.") == true)
        XCTAssertTrue(sleeps(store).isEmpty)
        XCTAssertEqual(OnboardingText.napAfterWake(BabyRef(name: nil, pronoun: .they)), "A nap can't be after they woke up.")
        XCTAssertEqual(OnboardingText.napAfterWake(BabyRef(name: nil, pronoun: .she)), "A nap can't be after she woke up.")
        m.backfill.naps = [NapDraft(start: at(8, 20, 0), end: at(8, 20, 30), stillAsleep: false)]
        _ = await m.writeBackfill()
        XCTAssertEqual(m.error, "A nap can't be after bedtime.", "inside the night is still after bedtime")
    }

    func testTheDaySummaryIsUnchanged() async throws {
        let (m, _, _) = try await make(now: at(9, 7, 0))
        let nap = PlanRow(id: "n1", kind: PlanKind.nap, earliest: at(9, 9), likely: at(9, 9, 30), latest: at(9, 10))
        let bed = PlanRow(id: "b1", kind: PlanKind.bedtime, earliest: at(9, 19), likely: at(9, 19, 30), latest: at(9, 20))
        XCTAssertEqual(m.planSummaryText(PlanDTO(rows: [nap, bed], createdAt: at(9, 7))), "Next nap about 9:30 AM · Bedtime about 7:30 PM")
    }

    // MARK: Naps open for "Not in bed yet"; the one-line example

    func testNotInBedOpensTheNapsAndOtherChoicesLeaveThemShut() async throws {
        let (m, _, _) = try await make(now: at(8, 21, 0))
        XCTAssertFalse(m.napsOpen)
        m.chooseNight(.asleep)
        XCTAssertFalse(m.napsOpen)
        m.chooseNight(.notInBed)
        XCTAssertTrue(m.napsOpen, "its only question is the naps")
    }

    func testTheOneLineExampleAtNightIsAboutTheNightExceptForNotInBed() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        XCTAssertEqual(m.oneLineExample, OnboardingText.nightExample)
        m.chooseNight(.asleep)
        XCTAssertEqual(m.oneLineExample, OnboardingText.nightExample)
        let (d, _, _) = try await make(now: at(9, 7, 0))
        XCTAssertEqual(d.oneLineExample, OnboardingText.example(d.babyRef), "the day flow is unchanged")
        let (n, _, _) = try await make(now: at(8, 21, 0))
        n.chooseNight(.notInBed)
        XCTAssertEqual(n.oneLineExample, OnboardingText.example(n.babyRef), "naps: the nap example")
    }

    // MARK: 6–7. The last feed

    func testANewbornsFeedRowIsOpenAndAGivenFeedIsWrittenPlain() async throws {
        let (m, store, _) = try await make(now: at(9, 2, 0))
        m.baby.birthDate = at(9, 2, 0).addingTimeInterval(-14 * 86_400)
        XCTAssertTrue(m.feedRowOpenByDefault)
        m.chooseNight(.asleep); m.setDownAt(at(9, 1, 30))
        XCTAssertTrue(m.feedRowOpen)
        m.setLastFeed(at(9, 1, 10))
        _ = await m.writeBackfill()
        let f = feeds(store)
        XCTAssertEqual(f.count, 1)
        XCTAssertEqual(f.first?.start, at(9, 1, 10))
        XCTAssertTrue(f.first?.payload.isEmpty == true, "a plain feed, no details")
        XCTAssertEqual(f.first?.type, "feed_breast", "the type the quick feed log writes")
        XCTAssertNotNil(f.first?.end, "finished: it must not start a running feed timer")
        XCTAssertNil(store.runningFeedEvent)
    }

    func testNotSureWritesNoFeed() async throws {
        let (m, store, _) = try await make(now: at(9, 2, 0))
        m.baby.birthDate = at(9, 2, 0).addingTimeInterval(-14 * 86_400)
        m.chooseNight(.asleep); m.setDownAt(at(9, 1, 30))
        m.setLastFeed(at(9, 1, 10))
        m.feedNotSure()
        XCTAssertNil(m.lastFeed)
        _ = await m.writeBackfill()
        XCTAssertTrue(feeds(store).isEmpty)
        XCTAssertEqual(sleeps(store).count, 1)
    }

    func testOlderBabiesFeedRowIsBehindAChipAndFeedingNowSetsNow() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        XCTAssertFalse(m.feedRowOpenByDefault, "90 days old")
        m.chooseNight(.asleep)
        XCTAssertFalse(m.feedRowOpen)
        m.addLastFeed()
        XCTAssertTrue(m.feedRowOpen)
        m.feedingNow()
        XCTAssertEqual(m.lastFeed, at(9, 3, 15))
        _ = await m.writeBackfill()
        XCTAssertEqual(feeds(store).first?.start, at(9, 3, 15))
    }

    func testTheFeedRowAgeIsCorrectedByTheDueDate() async throws {
        let (m, _, _) = try await make(now: at(9, 2, 0))
        m.baby.birthDate = at(9, 2, 0).addingTimeInterval(-60 * 86_400)
        XCTAssertFalse(m.feedRowOpenByDefault, "60 days old")
        m.baby.hasDueDate = true; m.baby.dueDate = at(9, 2, 0).addingTimeInterval(-30 * 86_400)
        XCTAssertTrue(m.feedRowOpenByDefault, "30 days corrected")
    }

    func testNoFeedRowForNotInBedYet() async throws {
        let (m, _, _) = try await make(now: at(8, 21, 0))
        m.chooseNight(.notInBed)
        XCTAssertFalse(m.showsFeedRow)
        m.chooseNight(.asleep)
        XCTAssertTrue(m.showsFeedRow)
    }

    // MARK: 10. A nap after bedtime

    func testANapAfterBedtimeIsRefused() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0))
        m.backfill.naps = [NapDraft(start: at(8, 21, 0), end: at(8, 21, 45), stillAsleep: false)]
        let ok = await m.writeBackfill()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.error, "A nap can't be after bedtime.")
        XCTAssertTrue(sleeps(store).isEmpty, "nothing written")
        // overlapping the bedtime counts too
        m.backfill.naps = [NapDraft(start: at(8, 19, 30), end: at(8, 20, 30), stillAsleep: false)]
        let ok2 = await m.writeBackfill()
        XCTAssertFalse(ok2)
        XCTAssertEqual(m.error, "A nap can't be after bedtime.")
        m.backfill.naps = [NapDraft(start: at(8, 15, 0), end: at(8, 15, 45), stillAsleep: false)]
        let ok3 = await m.writeBackfill()
        XCTAssertTrue(ok3)
        XCTAssertEqual(sleeps(store).count, 2, "yesterday's nap and the night")
    }

    // MARK: 11–12. Words

    func testTheQuestionNamesTheBabyOrSaysYourBaby() {
        XCTAssertEqual(OnboardingText.rightNow(BabyRef(name: "Milo", pronoun: .he)), "Right now, Milo is…")
        XCTAssertEqual(OnboardingText.rightNow(BabyRef(name: nil, pronoun: .they)), "Right now, your baby is…")
        XCTAssertEqual(OnboardingText.rightNow(BabyRef(name: "  ", pronoun: .she)), "Right now, your baby is…")
    }

    func testTimesFollowThePhonesClock() {
        Fmt.use24hOverride = true
        XCTAssertEqual(OnboardingText.asleepSince(at(8, 20, 0), calendar: cal), "Asleep since 20:00")
        Fmt.use24hOverride = false
        XCTAssertEqual(OnboardingText.asleepSince(at(9, 3, 5), calendar: cal), "Asleep since 3:05 AM")
    }

    // MARK: Open sleeps: at most one

    func testAnExistingOpenSleepIsShownAndNothingNewIsOpened() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        store.log(EventKind.sleep, start: at(8, 20, 30), payload: ["location": "crib"])
        XCTAssertEqual(m.existingOpenSleep?.start, at(8, 20, 30))
        XCTAssertTrue(m.canContinueBackfill, "nothing to choose: the sleep is already there")
        _ = await m.writeBackfill()
        XCTAssertEqual(sleeps(store).count, 1, "the card wrote nothing new")
    }

    // MARK: 13. Add baby at 23:00

    func testAddingABabyAt2300WritesForTheNewBabyOnly() async throws {
        let (_, store, mock) = try await make(now: at(8, 23, 0))
        await store.refresh()
        let m = model(store, mock, adding: true)
        m.baby.name = "Ava"; m.baby.pronoun = .she; m.baby.feeding = ["breast"]
        m.baby.birthDate = at(1, 12).addingTimeInterval(-20 * 86_400)
        _ = await m.saveBaby()
        let ava = try XCTUnwrap(m.addedBaby?.id)
        m.step = .backfill
        XCTAssertTrue(m.nightMode)
        m.chooseNight(.asleep); m.setDownAt(at(8, 22, 30))
        let before = store.events.count
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(store.events.count, before, "nothing on the baby on screen")
        let hers = store.events(ofBaby: ava).filter { $0.type == EventKind.sleep }
        XCTAssertEqual(hers.count, 1)
        XCTAssertNil(hers.first?.end)
        XCTAssertEqual(hers.first?.start, at(8, 22, 30))
    }

    // MARK: 14. A restart mid-step

    func testARestartWritesNothingTwice() async throws {
        let (m, store, mock) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0)); m.addLastFeed(); m.setLastFeed(at(9, 2, 50))
        _ = await m.writeBackfill()
        let again = model(store, mock)   // the app starts again: a new model on the same store
        again.chooseNight(.asleep); again.setDownAt(at(8, 20, 0)); again.addLastFeed(); again.setLastFeed(at(9, 2, 50))
        _ = await again.writeBackfill()
        XCTAssertEqual(sleeps(store).count, 1)
        XCTAssertEqual(feeds(store).count, 1)
    }

    func testARestartWhileAddingABabyWritesNothingTwice() async throws {
        let (_, store, mock) = try await make(now: at(8, 23, 0))
        await store.refresh()
        func run() async throws -> String {
            let m = model(store, mock, adding: true)
            m.baby.name = "Ava"; m.baby.pronoun = .she; m.baby.feeding = ["breast"]
            m.baby.birthDate = at(1, 12).addingTimeInterval(-20 * 86_400)
            _ = await m.saveBaby()
            m.step = .backfill
            m.chooseNight(.awake); m.setDownAt(at(8, 19, 30)); m.setWokeAt(at(8, 22, 45)); m.setLastFeed(at(8, 22, 50))
            _ = await m.writeBackfill()
            return try XCTUnwrap(m.addedBaby?.id)
        }
        let id = try await run()
        _ = try await run()
        XCTAssertEqual(store.events(ofBaby: id).filter { $0.type == EventKind.sleep }.count, 1)
        XCTAssertEqual(store.events(ofBaby: id).filter { $0.type == EventKind.breast }.count, 1)
    }

    // MARK: r2 review

    // M1: Up for the day with naps
    func testUpForTheDayWithANapWorksOnUntouchedDefaultsAndAcceptsYesterdaysNap() async throws {
        let (m, store, _) = try await make(now: at(9, 4, 30))
        m.chooseNight(.upForDay)
        m.setBedtime(at(8, 19, 30)); m.setWakeTime(at(9, 4, 20))
        m.addNap()
        let nap = try XCTUnwrap(m.backfill.naps.first)
        XCTAssertLessThanOrEqual(nap.end ?? .distantFuture, at(8, 19, 30), "a new nap starts from before bedtime, not in the future")
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok, "\(m.error ?? "")")
        XCTAssertEqual(sleeps(store).count, 2, "the night and the nap")
        // a real nap of yesterday afternoon
        let (m2, store2, _) = try await make(now: at(9, 4, 30))
        m2.chooseNight(.upForDay)
        m2.setBedtime(at(8, 19, 30)); m2.setWakeTime(at(9, 4, 20))
        m2.backfill.naps = [NapDraft(start: at(8, 13, 0), end: at(8, 14, 0), stillAsleep: false)]
        let ok2 = await m2.writeBackfill()
        XCTAssertTrue(ok2, "\(m2.error ?? "")")
        XCTAssertEqual(sleeps(store2).count, 2)
        // after bedtime is refused
        let (m3, _, _) = try await make(now: at(9, 4, 30))
        m3.chooseNight(.upForDay)
        m3.setBedtime(at(8, 19, 30)); m3.setWakeTime(at(9, 4, 20))
        m3.backfill.naps = [NapDraft(start: at(8, 20, 0), end: at(8, 20, 30), stillAsleep: false)]
        let ok3 = await m3.writeBackfill()
        XCTAssertFalse(ok3)
        XCTAssertEqual(m3.error, "A nap can't be after bedtime.")
    }

    // S1: the same step run again on the same baby
    func testTheSameBabysStepRunAgainWritesNothingTwiceEvenWhenTheFlagIsGone() async throws {
        let (m, store, mock) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0)); m.setLastFeed(at(9, 2, 50))
        _ = await m.writeBackfill()
        store.clearBackfillDoneForTests()   // the flag is gone (a restart before it was saved)
        let again = model(store, mock)
        again.chooseNight(.asleep); again.setDownAt(at(8, 20, 0)); again.setLastFeed(at(9, 2, 50))
        let ok = await again.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(sleeps(store).count, 1)
        XCTAssertEqual(feeds(store).count, 1, "already() saw the feed")
    }

    func testAnAddBabyStepRunAgainOnTheSameBabyWritesNothingTwice() async throws {
        let (_, store, mock) = try await make(now: at(8, 23, 0))
        await store.refresh()
        func run(pending: String?) async throws -> String {
            if let pending { store.saveBlob(OnboardingModel.pendingAddKey, pending) }
            let m = model(store, mock, adding: true)
            m.baby.name = "Ava"; m.baby.pronoun = .she; m.baby.feeding = ["breast"]
            m.baby.birthDate = at(1, 12).addingTimeInterval(-20 * 86_400)
            _ = await m.saveBaby()
            m.step = .backfill
            m.chooseNight(.awake); m.setDownAt(at(8, 19, 30)); m.setWokeAt(at(8, 22, 45)); m.setLastFeed(at(8, 22, 50))
            _ = await m.writeBackfill()
            return try XCTUnwrap(m.addedBaby?.id)
        }
        let id = try await run(pending: nil)
        let again = try await run(pending: id)   // the answer was lost: the same baby comes back
        XCTAssertEqual(again, id)
        XCTAssertEqual(store.events(ofBaby: id).filter { $0.type == EventKind.sleep }.count, 1)
        XCTAssertEqual(store.events(ofBaby: id).filter { $0.type == EventKind.breast }.count, 1)
    }

    // S2: untouched defaults follow the clock
    func testUntouchedPickerDefaultsFollowTheClockAndTouchedOnesStay() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        clockNow = at(9, 3, 40)
        m.chooseNight(.awake)
        XCTAssertEqual(m.wokeAt, at(9, 3, 35), "5 minutes before the step is shown, not before the model was made")
        m.setWokeAt(at(9, 3, 0))
        clockNow = at(9, 3, 50)
        m.chooseNight(.awake)
        XCTAssertEqual(m.wokeAt, at(9, 3, 0), "the parent's own time stays")
        let (n, _, _) = try await make(now: at(8, 18, 40))
        XCTAssertEqual(n.downAt, at(8, 18, 25))
        clockNow = at(8, 18, 55)
        n.chooseNight(.asleep)
        XCTAssertEqual(n.downAt, at(8, 18, 40), "15 minutes ago, again")
    }

    // S3: Use my line keeps the choice and the times
    func testUseMyLineAtNightKeepsTheChoiceAndTheTimesTheParentEntered() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 30))
        m.addNap()
        m.backfill.freeText = "a bit fussy tonight"
        XCTAssertTrue(m.lineConflict)
        await m.chooseLine()
        XCTAssertEqual(m.step, .plan, "no loop back to the question")
        XCTAssertEqual(sleeps(store).count, 1, "the night only: the line covers the naps")
        XCTAssertEqual(sleeps(store).first?.start, at(8, 20, 30), "the bedtime the parent set, not 7:30")
        XCTAssertNil(sleeps(store).first?.end)

        let (u, store2, _) = try await make(now: at(9, 4, 30))
        u.chooseNight(.upForDay); u.setBedtime(at(8, 20, 15)); u.setWakeTime(at(9, 4, 10))
        u.backfill.freeText = "a bit fussy tonight"
        await u.chooseLine()
        XCTAssertEqual(sleeps(store2).first?.start, at(8, 20, 15))
        XCTAssertEqual(sleeps(store2).first?.end, at(9, 4, 10))
        XCTAssertEqual(store2.events.filter { $0.type == EventKind.dayStart }.count, 1, "the day start is written too")
    }

    // S6: night mode is latched once a choice is made
    func testAChoiceMadeAt0558IsStillWrittenAtSixAndNoChoiceMeansNothingIsWritten() async throws {
        let (m, store, _) = try await make(now: at(9, 5, 58))
        let none = await m.writeBackfill()
        XCTAssertFalse(none, "night with no choice: refused")
        XCTAssertTrue(store.events.isEmpty)
        m.chooseNight(.asleep); m.setDownAt(at(8, 20, 0))
        clockNow = at(9, 6, 0)
        XCTAssertTrue(m.nightMode, "latched")
        let ok = await m.writeBackfill()
        XCTAssertTrue(ok)
        XCTAssertEqual(sleeps(store).count, 1)
        XCTAssertNil(sleeps(store).first?.end)
        // and with no choice the step simply follows the clock into the day flow
        let (d, _, _) = try await make(now: at(9, 5, 58))
        clockNow = at(9, 6, 0)
        XCTAssertFalse(d.nightMode)
        XCTAssertTrue(d.canContinueBackfill)
    }

    // MARK: LUL-145 — One-line box stays available after touching night pickers

    func testTouchingNightPickersKeepsOneLineBoxAvailableWithoutConflict() async throws {
        // Asleep: touching Down at + Last feed keeps the one-line box open and writes night + feed + line.
        let (asleep, asleepStore, _) = try await make(now: at(9, 3, 15))
        asleep.chooseNight(.asleep)
        asleep.setDownAt(at(8, 20, 0))
        XCTAssertFalse(asleep.timesEntered)
        XCTAssertTrue(asleep.oneLineVisible)
        asleep.setLastFeed(at(9, 2, 50))
        XCTAssertFalse(asleep.timesEntered)
        XCTAssertTrue(asleep.oneLineVisible)
        asleep.backfill.freeText = "a 40-minute nap around 3"
        XCTAssertFalse(asleep.lineConflict)
        let okAsleep = await asleep.writeBackfill()
        XCTAssertTrue(okAsleep)
        XCTAssertFalse(asleep.askWhichToKeep)
        XCTAssertEqual(asleep.step, .plan)
        let loggedAsleep = onboardingSleeps(asleepStore)
        XCTAssertEqual(loggedAsleep.count, 1)
        XCTAssertEqual(loggedAsleep.first?.start, at(8, 20, 0))
        XCTAssertNil(loggedAsleep.first?.end)
        XCTAssertEqual(feeds(asleepStore).first?.start, at(9, 2, 50))
        XCTAssertTrue(asleepStore.chat.contains { $0.kind == "parent" && $0.text == "a 40-minute nap around 3" })

        // Awake in the night: touching Down at + Woke at + Last feed keeps the one-line box open.
        let (awake, awakeStore, _) = try await make(now: at(9, 3, 15))
        awake.chooseNight(.awake)
        awake.setDownAt(at(8, 20, 0))
        awake.setWokeAt(at(9, 3, 5))
        awake.setLastFeed(at(9, 3, 10))
        awake.backfill.freeText = "woke crying after a short afternoon nap"
        XCTAssertFalse(awake.timesEntered)
        XCTAssertTrue(awake.oneLineVisible)
        XCTAssertFalse(awake.lineConflict)
        let okAwake = await awake.writeBackfill()
        XCTAssertTrue(okAwake)
        XCTAssertFalse(awake.askWhichToKeep)
        let loggedAwake = onboardingSleeps(awakeStore)
        XCTAssertEqual(loggedAwake.count, 1)
        XCTAssertEqual(loggedAwake.first?.start, at(8, 20, 0))
        XCTAssertEqual(loggedAwake.first?.end, at(9, 3, 5))
        XCTAssertEqual(feeds(awakeStore).first?.start, at(9, 3, 10))
        XCTAssertTrue(awakeStore.chat.contains { $0.kind == "parent" && $0.text == "woke crying after a short afternoon nap" })

        // Up for the day: touching bedtime + wakeTime + Last feed keeps the one-line box open.
        let (up, upStore, _) = try await make(now: at(9, 4, 30))
        up.chooseNight(.upForDay)
        up.setBedtime(at(8, 19, 45))
        up.setWakeTime(at(9, 4, 15))
        up.setLastFeed(at(9, 4, 20))
        up.backfill.freeText = "rough evening, short naps yesterday"
        XCTAssertFalse(up.timesEntered)
        XCTAssertTrue(up.oneLineVisible)
        XCTAssertFalse(up.lineConflict)
        let okUp = await up.writeBackfill()
        XCTAssertTrue(okUp)
        XCTAssertFalse(up.askWhichToKeep)
        let loggedUp = onboardingSleeps(upStore)
        XCTAssertEqual(loggedUp.count, 1)
        XCTAssertEqual(loggedUp.first?.start, at(8, 19, 45))
        XCTAssertEqual(loggedUp.first?.end, at(9, 4, 15))
        XCTAssertEqual(upStore.events.filter { $0.type == EventKind.dayStart }.count, 1)
        XCTAssertEqual(feeds(upStore).first?.start, at(9, 4, 20))
        XCTAssertTrue(upStore.chat.contains { $0.kind == "parent" && $0.text == "rough evening, short naps yesterday" })
    }

    func testAddingAndRemovingANapAtNightTogglesOneLineVisibility() async throws {
        let (m, _, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.asleep)
        m.setDownAt(at(8, 20, 0))
        m.setLastFeed(at(9, 2, 50))
        XCTAssertFalse(m.timesEntered)
        XCTAssertTrue(m.oneLineVisible)

        m.addNap()
        XCTAssertTrue(m.timesEntered)
        XCTAssertFalse(m.oneLineVisible)

        let napID = try XCTUnwrap(m.backfill.naps.first?.id)
        m.removeNap(napID)
        XCTAssertFalse(m.timesEntered)
        XCTAssertTrue(m.oneLineVisible)
    }

    func testTypingALineAndAddingANapAtNightConflictsAndChooseLineWritesNightAndLine() async throws {
        let (m, store, _) = try await make(now: at(9, 3, 15))
        m.chooseNight(.awake)
        m.setDownAt(at(8, 20, 15))
        m.setWokeAt(at(9, 3, 5))
        m.setLastFeed(at(9, 3, 10))
        m.backfill.freeText = "one 45-minute nap at 2"
        XCTAssertFalse(m.lineConflict)

        m.addNap()
        XCTAssertTrue(m.timesEntered)
        XCTAssertFalse(m.oneLineVisible)
        XCTAssertTrue(m.lineConflict)

        let blocked = await m.writeBackfill()
        XCTAssertFalse(blocked)
        XCTAssertTrue(m.askWhichToKeep)

        await m.chooseLine()
        XCTAssertEqual(m.step, .plan)
        XCTAssertFalse(m.askWhichToKeep)
        XCTAssertTrue(m.backfill.naps.isEmpty)
        let logged = onboardingSleeps(store)
        XCTAssertEqual(logged.count, 1)
        XCTAssertEqual(logged.first?.start, at(8, 20, 15))
        XCTAssertEqual(logged.first?.end, at(9, 3, 5))
        XCTAssertEqual(feeds(store).first?.start, at(9, 3, 10))
        XCTAssertTrue(store.chat.contains { $0.kind == "parent" && $0.text == "one 45-minute nap at 2" })

        // Re-adding a nap after keepLine() re-arms lineConflict.
        let (rearm, _, _) = try await make(now: at(9, 3, 15))
        rearm.chooseNight(.asleep)
        rearm.setDownAt(at(8, 20, 0))
        rearm.backfill.freeText = "short afternoon nap"
        rearm.addNap()
        XCTAssertTrue(rearm.lineConflict)
        rearm.keepLine()
        XCTAssertTrue(rearm.backfill.naps.isEmpty)
        XCTAssertFalse(rearm.timesEntered)
        XCTAssertTrue(rearm.oneLineVisible)
        XCTAssertFalse(rearm.lineConflict)
        rearm.addNap()
        XCTAssertTrue(rearm.timesEntered)
        XCTAssertFalse(rearm.oneLineVisible)
        XCTAssertTrue(rearm.lineConflict, "adding a nap again re-arms the conflict")
    }

    func testOneLineDisabledHintUsesNightCopyAtNightAndDayCopyDuringTheDay() async throws {
        let (night, _, _) = try await make(now: at(9, 3, 15))
        night.chooseNight(.asleep)
        night.addNap()
        XCTAssertTrue(night.nightMode)
        XCTAssertFalse(night.oneLineVisible)
        XCTAssertEqual(
            night.oneLineDisabledHint,
            "You added naps, so the one-line box is off. Remove the naps to write a line instead."
        )

        let (day, _, _) = try await make(now: at(9, 7, 0))
        day.addNap()
        XCTAssertFalse(day.nightMode)
        XCTAssertFalse(day.oneLineVisible)
        XCTAssertEqual(
            day.oneLineDisabledHint,
            "You entered times, so the one-line box is off. Remove the naps or turn off last night to write a line instead."
        )
    }

    // MARK: LUL-146 naps heading day

    func testNapsHeadingDayMatchesNapsHeadingBeforeAndAfterSix() async throws {
        let (at0315, _, _) = try await make(now: at(9, 3, 15))
        XCTAssertEqual(at0315.napsHeading, "Add yesterday's naps")
        let headingDay0315 = at0315.napsHeadingDay
        XCTAssertTrue(cal.isDate(headingDay0315, inSameDayAs: at(8, 12)))

        // Paired with TimeSelection at 03:15: a nap from yesterday drops "Yesterday", one after midnight shows "Today".
        let en = Locale(identifier: "en_US")
        let yesterdayNap = TimeSelection(value: at(8, 17, 10), now: at(9, 3, 15), calendar: cal, locale: en, impliedDay: headingDay0315)
        XCTAssertNil(yesterdayNap.dayLabel)
        XCTAssertFalse(yesterdayNap.hintWarns)

        let afterMidnightNap = TimeSelection(value: at(9, 0, 15), now: at(9, 3, 15), calendar: cal, locale: en, impliedDay: headingDay0315)
        XCTAssertEqual(afterMidnightNap.dayLabel, "Today")
        XCTAssertTrue(afterMidnightNap.hintWarns)

        let (at0559, _, _) = try await make(now: at(9, 5, 59))
        XCTAssertEqual(at0559.napsHeading, "Add yesterday's naps")
        XCTAssertTrue(cal.isDate(at0559.napsHeadingDay, inSameDayAs: at(8, 12)))

        let (at0600, _, _) = try await make(now: at(9, 6, 0))
        XCTAssertEqual(at0600.napsHeading, "Add today's naps")
        XCTAssertTrue(cal.isDate(at0600.napsHeadingDay, inSameDayAs: at(9, 12)))

        let (at2100, _, _) = try await make(now: at(8, 21, 0))
        XCTAssertEqual(at2100.napsHeading, "Add today's naps")
        XCTAssertTrue(cal.isDate(at2100.napsHeadingDay, inSameDayAs: at(8, 12)))
    }
}
