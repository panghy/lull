import XCTest
import SwiftData
@testable import Lull

/// LUL-86 (Clement, 2026-12-21, Variant B): the "call your doctor" line (`safety: "doctor"`) shows on Home only when the words that
/// triggered it were given on Home (a question card answered there), and in onboarding only when an onboarding answer triggered it. A
/// line a chat message triggered stays in the chat. The chat shows every line, as before. The server says where in `safetyOrigin`
/// (`home`, `chat`, `onboarding`); a line without it (stored before LUL-86) is in the chat only. The app says where it shows a
/// question it answers with `X-Lull-Surface`.
@MainActor final class Lul86DoctorLineOriginTests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul86DoctorLineOriginTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }
    /// Every Swift file under `dir`, joined.
    private func sources(under dir: String) throws -> String {
        let base = URL(fileURLWithPath: Self.root + dir)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil), dir)
        var out = ""
        for case let url as URL in files where url.pathExtension == "swift" { out += try String(contentsOf: url, encoding: .utf8) }
        XCTAssertFalse(out.isEmpty, "\(dir) has Swift sources")
        return out
    }

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 14, minute: 10))!
        HTTPStub.requests = []
    }
    override func tearDown() async throws { HTTPStub.requests = []; HTTPStub.respond = { _, _ in (200, "{}") } }

    func makeStore(mock: MockAPIClient? = nil, context: ModelContext? = nil) throws -> (AppStore, MockAPIClient, ModelContext) {
        let mock = mock ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let ctx: ModelContext
        if let context { ctx = context } else {
            let c = try LullSchema.container(inMemory: true); containers.append(c); ctx = c.mainContext
        }
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: ctx, session: session, clock: { self.clockNow }, calendar: cal)
        store.replanPullDelay = 0.05
        return (store, mock, ctx)
    }
    func questionStore() async throws -> (AppStore, MockAPIClient, QuestionDTO) {
        let (store, mock, _) = try makeStore(mock: MockAPIClient(clock: { self.clockNow }, seed: false, question: true))
        await store.refresh()
        return (store, mock, try XCTUnwrap(store.question))
    }
    let fever = [QuestionAnswer(itemId: "i1", option: "fever", text: nil, skipped: false)]
    func line(_ id: String, origin: String?, ago: TimeInterval = 600) -> ChatMessageDTO {
        ChatMessageDTO(id: id, kind: "model", text: "Please call your doctor.", createdAt: clockNow.addingTimeInterval(-ago), safety: "doctor",
                       safetyOrigin: origin)
    }

    // MARK: The field

    func testTheOriginIsDecodedAndKept() throws {
        let m = try LullJSON.decoder.decode(ChatMessageDTO.self, from: Data(
            #"{"id":"1","kind":"model","text":"Call your doctor.","createdAt":"2026-12-21T12:00:00Z","safety":"doctor","safetyOrigin":"home"}"#.utf8))
        XCTAssertEqual(m.doctorOrigin, .home)
        let again = try LullJSON.decoder.decode(ChatMessageDTO.self, from: LullJSON.encoder.encode(m))
        XCTAssertEqual(again.doctorOrigin, .home, "kept in the cached chat")
    }

    func testAnUntaggedOrUnknownOriginIsNone() throws {
        let old = try LullJSON.decoder.decode(ChatMessageDTO.self, from: Data(
            #"{"id":"1","kind":"model","text":"Call your doctor.","createdAt":"2026-12-21T12:00:00Z","safety":"doctor"}"#.utf8))
        XCTAssertTrue(old.isDoctorLine); XCTAssertNil(old.doctorOrigin)
        XCTAssertNil(line("x", origin: "watch").doctorOrigin)
        var notDoctor = line("y", origin: "home"); notDoctor.safety = nil
        XCTAssertNil(notDoctor.doctorOrigin, "only a doctor line has an origin")
    }

    // MARK: Home

    func testAHomeAnswersLineShowsOnHome() async throws {
        let (store, mock, q) = try await questionStore()
        await store.answer(q, answers: fever, on: .home)
        XCTAssertEqual(mock.lastAnswerSurface, .home)
        let notice = try XCTUnwrap(store.doctorNotice(on: .home))
        XCTAssertEqual(notice.doctorOrigin, .home)
        XCTAssertNil(store.doctorNotice(on: .onboarding))
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine }, "and in the chat")
    }

    func testAChatMessagesLineDoesNotShowOnHome() async throws {
        let (store, _, _) = try makeStore()
        await store.send("he has a fever")
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertNil(store.doctorNotice(on: .onboarding))
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine && $0.doctorOrigin == .chat }, "it is in the chat")
    }

    func testAQuestionAnsweredInTheChatKeepsItsLineInTheChat() async throws {
        let (store, mock, q) = try await questionStore()
        await store.answer(q, answers: fever, on: .chat)
        XCTAssertEqual(mock.lastAnswerSurface, .chat)
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine })
    }

    func testAnUntaggedLineIsInTheChatOnly() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([line("d0", origin: nil)])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertNil(store.doctorNotice(on: .onboarding))
        XCTAssertTrue(store.chat.contains { $0.id == "d0" })
    }

    func testHomeShowsTheLatestHomeLineThoughAChatLineCameAfter() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([line("h1", origin: "home", ago: 900), line("c1", origin: "chat", ago: 300)])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertEqual(store.doctorNotice(on: .home)?.id, "h1")
    }

    func testAHomeLineIsDismissedPerIdAcrossARelaunch() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([line("h1", origin: "home")])
        let (store, _, ctx) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertEqual(store.doctorNotice(on: .home)?.id, "h1")
        store.dismissDoctorNotice(on: .home)
        XCTAssertNil(store.doctorNotice(on: .home))
        let (again, _, _) = try makeStore(mock: mock, context: ctx)
        XCTAssertNil(again.doctorNotice(on: .home), "still dismissed after a relaunch")
    }

    func testAHomeLineOverADayOldIsNoBanner() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([line("h0", origin: "home", ago: 3 * 86_400)])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertTrue(store.chat.contains { $0.id == "h0" }, "it stays in the chat")
    }

    // MARK: Onboarding

    func testOnboardingAnswersShowTheirLineInOnboarding() async throws {
        let (store, mock, _) = try makeStore()
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.step = .questions
        await m.loadQuestions()
        for _ in m.questionSet!.items { m.answerQuestion(text: "he has a fever") }
        _ = await m.submitAnswers()
        XCTAssertEqual(store.doctorNotice(on: .onboarding)?.doctorOrigin, .onboarding)
        XCTAssertNil(store.doctorNotice(on: .home), "an onboarding line is no Home banner")
        XCTAssertEqual(m.step, .backfill)
    }

    func testAChatOrHomeLineIsNoOnboardingBanner() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.seedChat([line("h1", origin: "home"), line("c1", origin: "chat")])
        let (store, _, _) = try makeStore(mock: mock)
        await store.refresh()
        XCTAssertNil(store.doctorNotice(on: .onboarding))
    }

    // MARK: An older or rolled-back server (no safetyOrigin)

    /// With no tag the line would be in the chat only, and during onboarding the parent cannot see the chat: a doctor line in the
    /// answer to a question takes the surface the answer was given on.
    func testAnUntaggedLineInTheAnswerToAHomeQuestionShowsOnHome() async throws {
        let (store, mock, q) = try await questionStore()
        mock.untaggedDoctorLines = true
        await store.answer(q, answers: fever, on: .home)
        let notice = try XCTUnwrap(store.doctorNotice(on: .home))
        XCTAssertEqual(notice.doctorOrigin, .home)
        // the server keeps it untagged in the history
        var stored = notice; stored.safetyOrigin = nil
        mock.seedChat([stored])
        await store.refresh()
        XCTAssertEqual(store.doctorNotice(on: .home)?.id, notice.id, "the server's history, still untagged, keeps the phone's tag")
    }

    func testAnUntaggedLineInTheAnswerToAChatQuestionStaysInTheChat() async throws {
        let (store, mock, q) = try await questionStore()
        mock.untaggedDoctorLines = true
        await store.answer(q, answers: fever, on: .chat)
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine })
    }

    func testAnUntaggedLineInTheAnswerToOnboardingShowsInOnboarding() async throws {
        let (store, mock, _) = try makeStore()
        mock.untaggedDoctorLines = true
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.step = .questions
        await m.loadQuestions()
        for _ in m.questionSet!.items { m.answerQuestion(text: "he has a fever") }
        _ = await m.submitAnswers()
        XCTAssertEqual(store.doctorNotice(on: .onboarding)?.doctorOrigin, .onboarding)
        XCTAssertNil(store.doctorNotice(on: .home))
    }

    func testAnUntaggedLineFromAChatSendStaysInTheChat() async throws {
        let (store, mock, _) = try makeStore()
        mock.untaggedDoctorLines = true
        await store.send("he has a fever")
        XCTAssertNil(store.doctorNotice(on: .home))
        XCTAssertNil(store.doctorNotice(on: .onboarding))
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine && $0.safetyOrigin == nil })
    }

    func testATaggedLineInAnAnswerKeepsTheServersTag() {
        let turn = ChatTurn(messages: [line("a", origin: "chat"), line("b", origin: nil),
                                       ChatMessageDTO(id: "c", kind: "model", text: "Hi", createdAt: clockNow)],
                            update: nil, events: nil)
        let tagged = AppStore.tagUntaggedDoctorLines(in: turn, as: .home)
        XCTAssertEqual(tagged.messages.map(\.safetyOrigin), ["chat", "home", nil], "only an untagged doctor line takes the surface")
    }

    // MARK: The views

    func testHomeAndOnboardingAskForTheirOwnOrigin() throws {
        let home = try source("Lull/Home/HomeView.swift")
        XCTAssertTrue(home.contains("store.doctorNotice(on: .home)"))
        XCTAssertTrue(home.contains("store.dismissDoctorNotice(on: .home)"))
        XCTAssertTrue(home.contains("store.answer(q, answers: answers, on: .home)"), "the Home card says it is Home")
        let onboarding = try source("Lull/Onboarding/OnboardingView.swift")
        XCTAssertTrue(onboarding.contains("model.store.doctorNotice(on: .onboarding)"))
        XCTAssertTrue(onboarding.contains("model.store.dismissDoctorNotice(on: .onboarding)"))
        XCTAssertFalse(try source("Lull/Home/HomeV2.swift").contains("doctorNotice"), "Home v2 shows no banner of its own")
    }

    func testTheChatIsUnchanged() throws {
        let chat = try source("Lull/Chat/ChatView.swift")
        XCTAssertTrue(chat.contains("case _ where m.isDoctorLine:\n            DoctorLine(text: m.text)\n"), "every doctor line, no dismiss")
        XCTAssertTrue(chat.contains("on: .chat)"), "a question answered in the chat says it is the chat")
        XCTAssertFalse(chat.contains("doctorNotice"))
    }

    func testNoWidgetLiveActivityOrWatchSurfaceShowsTheDoctorLine() throws {
        for dir in ["LullWidgets", "LullWidgetShared", "LullLiveActivityShared", "LullWatch", "LullWatchShared", "LullWatchWidgets"] {
            let s = try sources(under: dir)
            XCTAssertFalse(s.contains("DoctorLine"), "\(dir) draws no doctor line")
            XCTAssertFalse(s.contains("isDoctorLine"), "\(dir) picks no doctor line")
        }
    }

    // MARK: The wire

    func testTheAnswerSaysWhereTheQuestionWasShown() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"messages":[]}"#) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        let api = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
        _ = try await api.answerQuestion(id: "q", answers: fever, surface: .home)
        _ = try await api.answerQuestion(id: "q", answers: fever, surface: .chat)
        _ = try await api.answerQuestion(id: "q", answers: fever)
        XCTAssertEqual(HTTPStub.requests.map { $0.request.value(forHTTPHeaderField: "X-Lull-Surface") }, ["home", "chat", nil])
    }

    func testACallersHeadersComeBeforeTheClientsOwn() async throws {
        let s = try source("Lull/API/APIClient.swift")
        let callers = try XCTUnwrap(s.range(of: "for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }"))
        for own in ["forHTTPHeaderField: \"Authorization\")", "forHTTPHeaderField: \"X-Lull-Device\")", "forHTTPHeaderField: BabyScope.header)",
                    "forHTTPHeaderField: WidgetActionScope.header)"] {
            let at = try XCTUnwrap(s.range(of: own), own)
            XCTAssertLessThan(callers.lowerBound, at.lowerBound, "\(own) is set after a caller's headers, so it cannot be overridden")
        }
        // and the scoped headers still go with an answer
        HTTPStub.respond = { _, _ in (200, #"{"messages":[]}"#) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        let api = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
        _ = try await BabyScope.$current.withValue("b1") { try await api.answerQuestion(id: "q", answers: fever, surface: .home) }
        XCTAssertEqual(HTTPStub.requests.last?.request.value(forHTTPHeaderField: "X-Lull-Baby"), "b1")
        XCTAssertEqual(HTTPStub.requests.last?.request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }
}
