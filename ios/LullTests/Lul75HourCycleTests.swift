import XCTest
@testable import Lull

/// LUL-75: times follow the device's 12/24-hour setting. The app sends it on every request (`X-Lull-Hour-Cycle: h12 | h23`) so the
/// server writes the times of a card and the status line the same way, and draws structured times (a card's `pointAt`, the secondary
/// times) through one helper, `Fmt.time`: "4:55 PM" or "16:55" / "07:25", with no AM/PM anywhere on a 24-hour device. The compact
/// Watch and widget "7:25a" stays. One device-setting test per surface: iPhone, Watch, widgets, Live Activity, complications.
@MainActor final class Lul75HourCycleTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }

    override func tearDown() { Fmt.use24hOverride = nil }

    private func each(_ body: (Bool) throws -> Void) rethrows {
        for use24h in [false, true] { Fmt.use24hOverride = use24h; try body(use24h) }
    }
    private func noAmPm(_ s: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(s.range(of: #"(?i)\b[ap]\.?m\.?\b"#, options: .regularExpression), "no AM/PM in 24-hour: \(s)", file: file, line: line)
    }

    // MARK: The shared helper (iPhone)

    func testTheSharedHelperFollowsTheDeviceSetting() {
        Fmt.use24hOverride = false
        XCTAssertEqual(Fmt.time(t(16, 55), calendar: cal), "4:55 PM")
        XCTAssertEqual(Fmt.time(t(7, 25), calendar: cal), "7:25 AM")
        XCTAssertEqual(Fmt.time(t(0, 10), calendar: cal), "12:10 AM")
        XCTAssertEqual(Fmt.hourCycle, "h12")
        Fmt.use24hOverride = true
        XCTAssertEqual(Fmt.time(t(16, 55), calendar: cal), "16:55")
        XCTAssertEqual(Fmt.time(t(7, 25), calendar: cal), "07:25")
        XCTAssertEqual(Fmt.time(t(0, 10), calendar: cal), "00:10")
        XCTAssertEqual(Fmt.hourCycle, "h23")
    }

    func testTheDeviceSettingIsReadFromTheLocale() {
        XCTAssertFalse(Fmt.uses24Hour(locale: Locale(identifier: "en_US")))
        XCTAssertTrue(Fmt.uses24Hour(locale: Locale(identifier: "en_GB")))
        XCTAssertTrue(Fmt.uses24Hour(locale: Locale(identifier: "en_US@hours=h23")))
        XCTAssertFalse(Fmt.uses24Hour(locale: Locale(identifier: "en_GB@hours=h12")))
    }

    /// Review n2: a locale that marks the day period with "B" ("Bh:mm", zh_Hant_TW), not "a", is still 12-hour.
    func testADayPeriodOtherThanAmPmIsStill12Hour() {
        XCTAssertFalse(Fmt.uses24Hour(locale: Locale(identifier: "zh_Hant_TW")))
        XCTAssertFalse(Fmt.uses24Hour(locale: Locale(identifier: "en_US")))
        XCTAssertTrue(Fmt.uses24Hour(locale: Locale(identifier: "en_GB")))
        XCTAssertTrue(Fmt.uses24Hour(locale: Locale(identifier: "de_DE")))
    }

    // MARK: The header (iPhone)

    private func stubbedClient() -> HTTPAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStub.self]
        HTTPStub.requests = []; HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (200, Fixtures.syncPage(events: [], cursor: "1", hasMore: false)) }
        return HTTPAPIClient(base: URL(string: "https://lull.test/api")!, session: URLSession(configuration: config), tokenProvider: { "tok" })
    }

    func testEveryRequestSendsTheHourCycle() async throws {
        let api = stubbedClient()
        Fmt.use24hOverride = false
        _ = try await api.sync(since: nil, limit: 10)
        Fmt.use24hOverride = true
        _ = try await api.sync(since: nil, limit: 10)
        XCTAssertEqual(HTTPStub.requests.map { $0.request.value(forHTTPHeaderField: "X-Lull-Hour-Cycle") }, ["h12", "h23"])
    }

    func testTheStreamedChatSendsTheHourCycle() async throws {
        let api = stubbedClient()
        HTTPStub.headers = ["Content-Type": "text/event-stream; charset=utf-8"]
        HTTPStub.respond = { _, _ in (200, "event: done\ndata: {\"turn\":{\"messages\":[]}}\n\n") }
        Fmt.use24hOverride = true
        for try await _ in api.streamChat("hi") {}
        XCTAssertEqual(HTTPStub.requests.first?.request.value(forHTTPHeaderField: "X-Lull-Hour-Cycle"), "h23")
    }

    // MARK: Structured times (iPhone)

    func testADecisionsPointAtIsDecodedAndDrawnByTheSharedHelper() throws {
        let json = #"{"id":"nap-1:should_wake_by","text":"Wake Milo by 16:55","actions":[],"pointAt":"2026-12-08T16:55:00.000Z"}"#
        let d = try LullJSON.decoder.decode(DecisionDTO.self, from: Data(json.utf8))
        XCTAssertEqual(d.pointAt, t(16, 55))
        Fmt.use24hOverride = false
        XCTAssertEqual(d.pointAtText(calendar: cal), "4:55 PM")
        Fmt.use24hOverride = true
        XCTAssertEqual(d.pointAtText(calendar: cal), "16:55")

        let old = try LullJSON.decoder.decode(DecisionDTO.self, from: Data(#"{"id":"x","text":"Wake him","actions":[]}"#.utf8))
        XCTAssertNil(old.pointAt)
        XCTAssertNil(old.pointAtText(calendar: cal))
    }

    func testTheInviteExpiryFollowsTheDeviceSetting() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
        let f = FamilyModel(api: MockAPIClient(clock: { t0 }), defaults: UserDefaults(suiteName: "lull.l75.\(UUID().uuidString)")!,
                            clock: { t0 }, calendar: cal)
        Fmt.use24hOverride = false
        XCTAssertEqual(f.expiryText(t0.addingTimeInterval(9 * 3600)), "Expires today at 5:00 PM")
        XCTAssertEqual(f.expiryText(t0.addingTimeInterval(24 * 3600)), "Expires tomorrow at 8:00 AM")
        Fmt.use24hOverride = true
        XCTAssertEqual(f.expiryText(t0.addingTimeInterval(9 * 3600)), "Expires today at 17:00")
        XCTAssertEqual(f.expiryText(t0.addingTimeInterval(24 * 3600)), "Expires tomorrow at 08:00")
        noAmPm(f.expiryText(t0.addingTimeInterval(72 * 3600)))
    }

    func testTheStatsTimesFollowTheDeviceSetting() {
        Fmt.use24hOverride = false
        XCTAssertEqual(StatsBaby.clock(t(16, 55), calendar: cal), "4:55 PM")
        XCTAssertEqual(StatsBaby.clock(t(7, 5), calendar: cal), "7:05 AM")
        XCTAssertEqual(StatsBaby.clock(t(16, 55), calendar: cal, short: true), "4:55")
        Fmt.use24hOverride = true
        XCTAssertEqual(StatsBaby.clock(t(16, 55), calendar: cal), "16:55")
        XCTAssertEqual(StatsBaby.clock(t(7, 5), calendar: cal), "07:05")
        XCTAssertEqual(StatsBaby.clock(t(16, 55), calendar: cal, short: true), "16:55")
    }

    func testTheIPhoneClocksFollowTheDeviceSetting() {
        each { use24h in
            let times = [Fmt.clock(t(16, 55), calendar: cal), Fmt.clockAmPm(t(16, 55), calendar: cal),
                         Fmt.headlineClock(t(16, 55), calendar: cal), Fmt.zoneClock(t(16, 55), calendar: cal).text]
            if use24h { XCTAssertEqual(Set(times), ["16:55"]); times.forEach { noAmPm($0) } }
            else { XCTAssertEqual(times, ["4:55", "4:55 PM", "4:55\u{00A0}PM", "4:55 PM"]) }
        }
    }

    // MARK: Widgets

    func testTheWidgetClockFollowsTheDeviceSetting() {
        Fmt.use24hOverride = false
        XCTAssertEqual(WidgetClock.short(t(15, 35), calendar: cal), "3:35p")
        XCTAssertEqual(WidgetClock.short(t(7, 25), calendar: cal), "7:25a")
        Fmt.use24hOverride = true
        XCTAssertEqual(WidgetClock.short(t(15, 35), calendar: cal), "15:35")
        XCTAssertEqual(WidgetClock.short(t(7, 25), calendar: cal), "07:25")
    }

    // MARK: Live Activity

    func testTheLiveActivityFollowsTheDeviceSetting() {
        var s = LullActivityAttributes.ContentState(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: .feedBreast)
        s.openEventId = "f1"; s.startedAt = floor(t(16, 55).timeIntervalSince1970)
        Fmt.use24hOverride = false
        XCTAssertEqual(LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal).targetLabel, "Started 4:55 PM")
        Fmt.use24hOverride = true
        let label = LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal).targetLabel
        XCTAssertEqual(label, "Started 16:55")
        noAmPm(label ?? "")
    }

    // MARK: Watch and complications

    private func nursing(since start: Date) -> WatchNowState {
        let feed = EventDTO(id: "f1", type: EventKind.breast, start: start, end: nil, payload: ["sides": .array([.string("left")])], updatedAt: start)
        return WatchNowState.compute(events: [feed], plan: nil, now: start.addingTimeInterval(600))
    }

    func testTheWatchFollowsTheDeviceSetting() {
        Fmt.use24hOverride = false
        XCTAssertEqual(WatchFmt.short(t(7, 25), calendar: cal), "7:25a")
        XCTAssertEqual(WatchFmt.short(t(16, 55), calendar: cal), "4:55p")
        Fmt.use24hOverride = true
        XCTAssertEqual(WatchFmt.short(t(7, 25), calendar: cal), "07:25")
        XCTAssertEqual(WatchFmt.short(t(16, 55), calendar: cal), "16:55")
        let subline = nursing(since: t(16, 55)).subline ?? ""
        XCTAssertTrue(subline.hasSuffix(WatchFmt.short(t(16, 55))), subline)
        noAmPm(subline)
    }

    func testTheComplicationsWriteNoClockTimeAndCarryTheDateItself() {
        each { _ in
            let snap = nursing(since: t(16, 55)).complication(now: t(17, 5))
            // The face draws the date with the system's own timer text; its words never hold a clock time.
            XCTAssertNil(snap.phaseLabel.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression), snap.phaseLabel)
            XCTAssertNil(snap.mouthLabel.range(of: #"\d"#, options: .regularExpression), snap.mouthLabel)
            noAmPm(snap.phaseLabel)
            XCTAssertEqual(snap.targetDate, t(16, 55))
        }
    }
}
