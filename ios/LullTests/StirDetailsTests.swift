import XCTest
import SwiftData
@testable import Lull

/// The Stirring card: the details the parent picks, the payload they go out in, and how the Log says them.
@MainActor final class StirDetailsTests: XCTestCase {
    var cal = Calendar.current
    var clockNow = Date()
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal), mock)
    }

    // MARK: The choices

    func testTheChoicesAreTheAgreedSlugsAndMatchTheServerPattern() {
        XCTAssertEqual(StirDetail.allCases.map(\.rawValue), ["crying", "fussing", "rolling", "eyes_open", "babbling", "hungry_cues"])
        XCTAssertEqual(StirDetail.allCases.map(\.label), ["Crying", "Fussing", "Rolling", "Eyes open", "Babbling", "Hungry cues"])
        let pattern = #"^[a-z][a-z0-9_]{0,31}$"#
        for d in StirDetail.allCases { XCTAssertNotNil(d.rawValue.range(of: pattern, options: .regularExpression), d.rawValue) }
        XCTAssertLessThanOrEqual(StirDetail.allCases.count, StirDetail.maxCount)
    }

    func testTheSlugsGoOutInTheCardsOrderOnceEach() {
        XCTAssertEqual(StirDetail.slugs([.eyesOpen, .crying, .eyesOpen]), ["crying", "eyes_open"])
        XCTAssertEqual(StirDetail.slugs([]), [])
    }

    // MARK: Logging

    func testLoggingWithDetailsSendsTheLevelAndTheSlugs() async throws {
        let (store, mock) = try makeStore()
        let sleep = store.logSleep(start: clockNow.addingTimeInterval(-30 * 60), end: nil, location: "crib")
        let e = store.logStir(sleepID: sleep.id, details: [.crying, .eyesOpen])
        XCTAssertEqual(e.payload["level"]?.stringValue, "crying", "Crying sets the level")
        XCTAssertEqual(e.payload["details"]?.arrayValue?.compactMap(\.stringValue), ["crying", "eyes_open"])
        XCTAssertEqual(e.payload["sleepId"]?.stringValue, sleep.id)
        XCTAssertEqual(store.lastSaved?.text, "Stirring saved")
        XCTAssertTrue(store.isPlanning, "the plan runs once the stir is logged")
        await store.flush()
        let sent = try XCTUnwrap(mock.pushedEvents.first { $0.id == e.id })
        XCTAssertEqual(sent.payload["details"]?.arrayValue?.compactMap(\.stringValue), ["crying", "eyes_open"])
        XCTAssertEqual(mock.lastPushStatuses.last, .created, "the server's rules accept it")
    }

    func testTheLevelFollowsThePicks() {
        XCTAssertEqual(StirDetail.level(for: [.crying, .fussing, .rolling]), "crying", "crying wins")
        XCTAssertEqual(StirDetail.level(for: [.eyesOpen, .fussing]), "fussing")
        XCTAssertEqual(StirDetail.level(for: [.eyesOpen, .babbling]), "stirring")
        XCTAssertEqual(StirDetail.level(for: []), "stirring")
        let (store, _) = try! makeStore()
        XCTAssertEqual(store.logStir(sleepID: nil, details: [.fussing]).payload["level"]?.stringValue, "fussing")
        XCTAssertNil(MockAPIClient.validate(EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "fussing", "details": ["fussing"]])),
                     "a level the server takes")
    }

    func testTheStirIsLoggedAtTheTimeTheCardShowed() {
        let (store, _) = try! makeStore()
        let opened = clockNow.addingTimeInterval(-70)   // the parent soothed first, then tapped Log
        let e = store.logStir(sleepID: nil, details: [.crying], at: opened)
        XCTAssertEqual(e.start, opened)
        XCTAssertEqual(store.logStir(sleepID: nil).start, clockNow, "without a time: now, as before")
    }

    func testTheLogRowDoesNotSayTheLevelTwice() {
        let e = EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "crying", "details": ["crying", "eyes_open"]])
        XCTAssertEqual(EventText.detail(e), "Crying · eyes open")
        XCTAssertEqual(EventText.plainLines(e).map(\.value), ["Crying", "Eyes open"])
        let only = EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "crying", "details": ["crying"]])
        XCTAssertEqual(EventText.detail(only), "Crying")
        XCTAssertEqual(EventText.plainLines(only).map(\.label), ["Stir"])
    }

    func testLoggingWithNoDetailsLeavesThemOut() {
        let (store, _) = try! makeStore()
        let e = store.logStir(sleepID: nil, details: [])
        XCTAssertNil(e.payload["details"], "no empty list on the wire")
        XCTAssertEqual(e.payload["level"]?.stringValue, "stirring")
    }

    func testTheMockServerRefusesDetailsTheRealServerRefuses() {
        func stir(_ details: [String]) -> EventDTO {
            EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "stirring", "details": .array(details.map { .string($0) })])
        }
        XCTAssertNil(MockAPIClient.validate(stir(["crying", "eyes_open"])))
        XCTAssertNotNil(MockAPIClient.validate(stir(["Eyes open"])))
        XCTAssertNotNil(MockAPIClient.validate(stir([String(repeating: "a", count: 33)])))
        XCTAssertNil(MockAPIClient.validate(stir([String(repeating: "a", count: 32)])))
        XCTAssertNotNil(MockAPIClient.validate(stir(Array(repeating: "crying", count: 9))))
        XCTAssertNotNil(MockAPIClient.validate(EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "stirring", "details": "crying"])))
    }

    // MARK: The Log says them in plain words

    func testTheLogRowSaysTheDetailsInPlainWords() {
        let e = EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "stirring", "details": ["crying", "eyes_open"]])
        XCTAssertEqual(EventText.detail(e), "Stirring · crying, eyes open")
        let lines = EventText.plainLines(e)
        XCTAssertEqual(lines.map(\.label), ["Stir", "Details"])
        XCTAssertEqual(lines.map(\.value), ["Stirring", "Crying, eyes open"])
        for l in lines { XCTAssertFalse(l.value.contains("_"), "no slug shows: \(l.value)") }
    }

    func testAnUnknownDetailFromANewerAppStillReadsAsWords() {
        let e = EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "stirring", "details": ["hungry_cues", "arching_back"]])
        XCTAssertEqual(EventText.detail(e), "Stirring · hungry cues, arching back")
    }

    func testAStirWithoutDetailsReadsAsBefore() {
        let e = EventDTO(type: EventKind.stir, start: clockNow, payload: ["level": "stirring"])
        XCTAssertEqual(EventText.detail(e), "Stirring")
        XCTAssertEqual(EventText.plainLines(e).map(\.label), ["Stir"])
    }

    // MARK: The card's words

    func testTheCardAsksAboutTheBabyByPronoun() {
        XCTAssertEqual(StirDetail.question(BabyRef(name: "Arden", pronoun: .he)), "What is he doing?")
        XCTAssertEqual(StirDetail.question(BabyRef(name: nil, pronoun: .she)), "What is she doing?")
        XCTAssertEqual(StirDetail.question(.they), "What are they doing?")
    }

    /// After a stir, Home renders the planner's own status line (never a hardcoded ladder string).
    func testAStirShowsTheModelsOwnLineNotALadder() async throws {
        let (store, _) = try makeStore()
        let sleep = store.logSleep(start: clockNow.addingTimeInterval(-20 * 60), end: nil, location: "crib")
        _ = store.logStir(sleepID: sleep.id)
        await store.flush()
        let line = try XCTUnwrap(store.visibleStatusLine)
        XCTAssertEqual(line, "A short stir mid-nap is normal. Give him a few minutes to settle.")
        XCTAssertFalse(line.contains("min in."), "no hardcoded ladder text: \(line)")
    }
}
