import XCTest
import SwiftUI
@testable import Lull

/// LUL-100 r2: the no-break space in the Home headline's clock, the full style on the four surfaces where the time stands alone (the Lock
/// Screen target line, the Home plan list, the chat work row, the feed-ended line), and the Lock Screen's longer line on the SE.
@MainActor final class Lul100R2Tests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
    override func tearDown() { Fmt.use24hOverride = nil }

    func each(_ expected12: String, _ expected24: String, file: StaticString = #filePath, line: UInt = #line, _ body: () -> String) {
        Fmt.use24hOverride = false
        XCTAssertEqual(body(), expected12, "12-hour", file: file, line: line)
        Fmt.use24hOverride = true
        XCTAssertEqual(body(), expected24, "24-hour", file: file, line: line)
    }

    // MARK: The headline's no-break space

    func testTheHeadlineClockKeepsTheTimeAndItsSuffixOnOneLine() {
        each("3:35\u{00A0}PM", "15:35") { Fmt.headlineClock(self.t(15, 35), calendar: self.cal) }
        each("12:05\u{00A0}AM", "00:05") { Fmt.headlineClock(self.t(0, 5), calendar: self.cal) }
        Fmt.use24hOverride = false
        XCTAssertEqual(Fmt.time(t(15, 35), calendar: cal), "3:35 PM", "Fmt.time stays on a plain space: receipts and server text compare against it")
    }

    func testTheHeadlineSentenceCarriesTheNoBreakSpace() {
        Fmt.use24hOverride = false
        let g = Gradient(cueFrom: t(14, 15), idealDown: t(15, 35), mustDownBy: t(15, 35))
        let row = PlanRow(id: "n", kind: "nap", earliest: t(15, 35), likely: t(15, 35), latest: t(15, 35), gradient: g)
        let p = PlanDTO(rows: [row], dayStart: t(7), createdAt: t(7))
        let sleep = EventDTO(id: "s", type: EventKind.sleep, start: t(11), end: t(12, 38), updatedAt: t(12, 38))
        let h = HomeModel.make(events: [sleep], plan: p, now: t(13, 30), calendar: cal)
        let line = h.headline(now: t(13, 30), calendar: cal, baby: .they, plan: p)
        XCTAssertTrue(line?.contains("3:35\u{00A0}PM") == true, "the headline: \(line ?? "none")")
        XCTAssertNil(line?.range(of: #"\d PM"#, options: .regularExpression), "no breakable space before PM: \(line ?? "none")")
    }

    nonisolated static func lines(of text: String, font: UIFont, width: CGFloat) -> [String] {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let lm = NSLayoutManager(), tc = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc); storage.addLayoutManager(lm)
        _ = lm.glyphRange(for: tc)
        var out: [String] = []
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, glyphs, _ in
            let r = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            out.append((text as NSString).substring(with: r).trimmingCharacters(in: .whitespaces))
        }
        return out
    }

    // MARK: The Home plan list, the chat work row, the feed-ended line

    func testThePlanListTimeIsTheFullStyleWithItsTilde() {
        let g = Gradient(cueFrom: t(14, 15), idealDown: t(14, 35), mustDownBy: t(14, 50))
        let row = PlanRow(id: "n", kind: "nap", earliest: t(14, 35), likely: t(14, 40), latest: t(14, 50), gradient: g)
        each("~2:35 PM", "~14:35") { UpcomingSheet.timeText(row, calendar: self.cal) }
        let plain = PlanRow(id: "b", kind: "bedtime", earliest: t(19), likely: t(19, 5), latest: t(19, 30))
        each("~7:05 PM", "~19:05") { UpcomingSheet.timeText(plain, calendar: self.cal) }
    }

    func testTheChatWorkRowTimeIsTheFullStyle() {
        each("Logged a feed · 2:35 PM", "Logged a feed · 14:35") { ChatWorkRow.text("Logged a feed", at: self.t(14, 35), calendar: self.cal) }
    }

    func testTheFeedEndedLineIsTheFullStyle() {
        each("Feed ended at 2:35 PM when they fell asleep", "Feed ended at 14:35 when they fell asleep") { LogText.feedEnded(at: self.t(14, 35), calendar: self.cal, .they) }
    }
}

func lul100Each(_ e12: String, _ e24: String, file: StaticString = #filePath, line: UInt = #line, _ body: () -> String) {
    Fmt.use24hOverride = false
    XCTAssertEqual(body(), e12, "12-hour", file: file, line: line)
    Fmt.use24hOverride = true
    XCTAssertEqual(body(), e24, "24-hour", file: file, line: line)
}

extension HomeLayoutTests {
    /// At 402 pt the far headline wraps to a second line; that line must not start with "PM" (the suffix stranded from its time).
    /// The headline as HomeView draws it (`keepingAmountsTogether`, 17 pt semibold, Inter) laid out at the headline's measured width.
    func testTheWrappedFarHeadlinesSecondLineDoesNotStartWithPM() async throws {
        Fmt.use24hOverride = false
        defer { Fmt.use24hOverride = nil }
        let store = try await mockStore(now: "2026-12-08T14:30")
        let line = try XCTUnwrap(store.home.headlineLine(now: store.now, calendar: store.calendar, baby: store.ref, plan: store.plan, feeds: store.feedPredictions))
        let h = try await render(store, settled: ["dayRing", "headline"])
        let width = h.frame("headline").width
        await h.close()
        let text = Fmt.keepingAmountsTogether(line.text)
        let d = UIFontDescriptor(fontAttributes: [.family: "Inter", .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
        let font = UIFont(descriptor: d, size: 17)
        let lines = Lul100R2Tests.lines(of: text, font: font, width: width)
        print("LUL-100 r2 wrapped headline @402 width=\(width) font=\(font.familyName) lines=\(lines)")
        XCTAssertGreaterThanOrEqual(lines.count, 2, "the far headline wraps at 402 pt: \(lines)")
        for l in lines.dropFirst() { XCTAssertFalse(l.hasPrefix("PM") || l.hasPrefix("AM"), "a line starts with the suffix: \(lines)") }
        XCTAssertTrue(lines.contains { $0.contains("3:35\u{00A0}PM") }, "the time and its suffix share a line: \(lines)")
    }

}

extension LiveActivitiesTests {
    // MARK: Review of the no-break space

    /// The planner's own line (plain space) under the headline (no-break space) repeats it when they say the same words: not shown twice.
    func testTheHeadlineAndAnEqualStatusLineAreNotShownTwice() {
        Fmt.use24hOverride = false
        let h = HomeModel.make(events: [], plan: nil, now: t(14), calendar: cal)
        let headline = "Put them down by 3:10\u{00A0}PM."
        XCTAssertNil(HomeModel.statusDetail(statusLine: "Put them down by 3:10 PM.", headline: headline, home: h, plan: nil, now: t(14)))
        XCTAssertEqual(HomeModel.statusDetail(statusLine: "Keep the room dim.", headline: headline, home: h, plan: nil, now: t(14)), "Keep the room dim.")
    }

    /// VoiceOver reads a plain space: the spoken sentence has no no-break space.
    func testTheSpokenSentenceHasNoNoBreakSpace() {
        XCTAssertEqual(HomeModel.spoken("Next nap around 3:35\u{00A0}PM."), "Next nap around 3:35 PM.")
    }

    // MARK: The Lock Screen target line

    func testTheLockScreenTargetLineIsTheFullStyle() {
        func label(_ s: LullActivityAttributes.ContentState) -> String? { LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal).targetLabel }
        var wake = base(.napShouldWake); wake.targetKind = "wake_by"; wake.targetTimeAt = sec(t(15))
        lul100Each("Wake by 3:00 PM", "Wake by 15:00") { label(wake) ?? "none" }
        var started = base(.feedBreast); started.startedAt = sec(t(14))
        lul100Each("Started 2:00 PM", "Started 14:00") { label(started) ?? "none" }
        var bottle = base(.feedOverdue); bottle.feedMethod = "bottle"; bottle.feedAmountMl = 120
        bottle.targetKind = "feed_now"; bottle.targetTimeAt = sec(t(15))
        lul100Each("Bottle ~120 ml · was due 3:00 PM", "Bottle ~120 ml · was due 15:00") { label(bottle) ?? "none" }
    }

    func testTheLockScreenLineMatchesItsVoiceOver() {
        Fmt.use24hOverride = false
        var wake = base(.napShouldWake); wake.targetKind = "wake_by"; wake.targetTimeAt = sec(t(15))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: wake, calendar: cal)
        XCTAssertTrue(p.accessibilityLabel.contains("wake by 3:00 PM"), p.accessibilityLabel)
        XCTAssertEqual(p.targetLabel?.lowercased(), "wake by 3:00 pm")
    }

    /// The longer line fits the SE's Lock Screen (375 pt less 16 pt each side = a 343 pt card, less its own 16 pt padding = 311 pt of text) at
    /// the default text size. The card's line is `lineLimit(1)` + `minimumScaleFactor(0.8)`, so a height check can never see an overflow:
    /// this measures the whole line (elapsed time included) at full size and asserts w * 0.8 <= room, the 0.8 floor. The widest common case is
    /// a dream feed after a two-digit-minute wake ("Awake 2 hr, 48 min") due at 12:58 PM.
    /// Awake 10 h+ with an overdue dream feed is out of scope: an awake window that long is not a real day for a baby this app tracks, so it is
    /// only measured and printed (10 h 48 min), never asserted.
    func testTheLongerLockScreenLineFitsOneLineOnTheSE() {
        Fmt.use24hOverride = false
        let room: CGFloat = 375 - 2 * 16 - 2 * 16
        func width(_ s: LullActivityAttributes.ContentState) -> (CGFloat, String, Bool) {
            let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: Date(), calendar: cal)
            let label = p.targetLabel ?? ""
            let text = p.elapsed.map { LullElapsedText.text($0) + Text(" · " + label) } ?? Text(label)
            let host = UIHostingController(rootView: text.font(LullActivityFont.ui(13, .medium)).monospacedDigit().fixedSize().environment(\.dynamicTypeSize, .large))
            print("LUL-100 r5 measured text: \(p.elapsed.map { $0.word } ?? "-") + \"\(label)\"")
            return (host.sizeThatFits(in: CGSize(width: 2000, height: 200)).width, label, p.elapsed != nil)
        }
        // the system draws the elapsed time against the real clock, so the wake is 2 h 48 min before now
        func dreamFeed(awakeFor seconds: TimeInterval) -> LullActivityAttributes.ContentState {
            var d = base(.feedOverdue); d.awakeSinceAt = Date().addingTimeInterval(-seconds).timeIntervalSince1970
            d.feedMethod = "bottle"; d.feedAmountMl = 120; d.isDreamFeed = true
            d.targetKind = "feed_now"; d.targetTimeAt = sec(t(12, 58))
            return d
        }
        let dream = dreamFeed(awakeFor: 2 * 3600 + 48 * 60)
        var bottle = dream; bottle.isDreamFeed = nil
        for s in [dream, bottle] {
            let (w, label, hasElapsed) = width(s)
            print("LUL-100 r5 lock screen SE: \"\(label)\" elapsed=\(hasElapsed) width=\(w) room=\(room) scale needed=\(room / w)")
            XCTAssertEqual(label, s.isDreamFeed == true ? "Dream feed ~120 ml · was due 12:58 PM" : "Bottle ~120 ml · was due 12:58 PM")
            XCTAssertTrue(hasElapsed, "the measured line must carry the elapsed time")
            // the card's line is minimumScaleFactor(0.8): it may shrink to 80%, so the floor is the bound
            XCTAssertLessThanOrEqual(w * 0.8, room, "\"\(label)\" needs \(w) pt at full size, \(room) pt of room: even at the 0.8 floor it overflows")
        }
        // report only, out of scope (see the doc comment)
        let (wLong, labelLong, _) = width(dreamFeed(awakeFor: 10 * 3600 + 48 * 60))
        print("LUL-100 r5 lock screen SE (10 h 48 min, report only): \"\(labelLong)\" width=\(wLong) room=\(room) w*0.8=\(wLong * 0.8)")
    }

}
