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
        lul100Each("Bottle · was due 3:00 PM · ~120 ml", "Bottle · was due 15:00 · ~120 ml") { label(bottle) ?? "none" }
    }

    func testTheLockScreenLineMatchesItsVoiceOver() {
        Fmt.use24hOverride = false
        var wake = base(.napShouldWake); wake.targetKind = "wake_by"; wake.targetTimeAt = sec(t(15))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: wake, calendar: cal)
        XCTAssertTrue(p.accessibilityLabel.contains("wake by 3:00 PM"), p.accessibilityLabel)
        XCTAssertEqual(p.targetLabel?.lowercased(), "wake by 3:00 pm")
    }

    /// The longer line fits the SE's Lock Screen (375 pt less 16 pt each side = a 343 pt card, less its own 16 pt padding = 311 pt of text) at
    /// the default text size. Per LUL-137 ("If there's no room, keep the time and drop the volume"), `LullLockScreenCard.targetRow` uses
    /// `ViewThatFits(in: .horizontal)` with `targetLabel` then `targetLabelFallback` (volume dropped, time kept), at `minimumScaleFactor(0.8)`.
    /// This verifies both the full label and that the volume-dropped fallback fits inside 311 pt on SE without dropping `12:58 PM`.
    /// Awake 10 h+ with an overdue dream feed is out of scope: only measured and printed, never asserted.
    func testTheLongerLockScreenLineFitsOneLineOnTheSE() throws {
        Fmt.use24hOverride = false
        let room: CGFloat = 375 - 2 * 16 - 2 * 16
        func measure(_ label: String, elapsed: LullActivityPresentation.Elapsed?) -> CGFloat {
            let text = elapsed.map { LullElapsedText.text($0) + Text(" · " + label) } ?? Text(label)
            let host = UIHostingController(rootView: text.font(LullActivityFont.ui(13, .medium)).monospacedDigit().fixedSize().environment(\.dynamicTypeSize, .large))
            return host.sizeThatFits(in: CGSize(width: 2000, height: 200)).width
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
            let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: Date(), calendar: cal)
            let label = p.targetLabel ?? ""
            let fallback = p.targetLabelFallback ?? ""
            let wFull = measure(label, elapsed: p.elapsed)
            let wFallback = measure(fallback, elapsed: p.elapsed)
            print("LUL-100 r5 lock screen SE: full=\"\(label)\" (\(wFull) pt) fallback=\"\(fallback)\" (\(wFallback) pt) room=\(room)")
            XCTAssertEqual(label, s.isDreamFeed == true ? "Dream feed · was due 12:58 PM · ~120 ml" : "Bottle · was due 12:58 PM · ~120 ml")
            XCTAssertEqual(fallback, s.isDreamFeed == true ? "Dream feed · was due 12:58 PM" : "Bottle · was due 12:58 PM",
                           "LUL-137: fallback drops volume and keeps the 12:58 PM time")
            XCTAssertTrue(p.elapsed != nil, "the measured line must carry the elapsed time")
            // the card's ViewThatFits fallback runs at minimumScaleFactor(0.8), so wFallback * 0.8 <= room guarantees time never truncates on SE
            XCTAssertLessThanOrEqual(wFallback * 0.8, room, "\"\(fallback)\" needs \(wFallback) pt at full size, \(room) pt of room: even at the 0.8 floor it overflows")
            // LUL-116 / LUL-136 / LUL-137: awake feed prompt provides ordered candidates whose >=90%/100% candidate fits SE and whose last resort drops Awake … while keeping 12:58 PM
            XCTAssertEqual(p.lockScreenTargetCandidates.count, s.isDreamFeed == true ? 3 : 4)
            let fullScaleFitsSE = p.lockScreenTargetCandidates.dropLast().contains {
                measure($0.label, elapsed: $0.includeElapsed ? p.elapsed : nil) <= room
            }
            XCTAssertTrue(fullScaleFitsSE, "at least one 100%-scale candidate fits SE \(room) pt")
            let last = try XCTUnwrap(p.lockScreenTargetCandidates.last)
            XCTAssertFalse(last.includeElapsed)
            XCTAssertTrue(last.label.contains("12:58 PM"), "last-resort candidate must never drop the due time: \(last.label)")
            XCTAssertLessThanOrEqual(measure(last.label, elapsed: nil) * 0.8, room)
        }
        // report only, out of scope (see the doc comment)
        let longP = LullActivityPresentation(babyId: "b", style: .full, state: dreamFeed(awakeFor: 10 * 3600 + 48 * 60), now: Date(), calendar: cal)
        let wLong = measure(longP.targetLabelFallback ?? "", elapsed: longP.elapsed)
        print("LUL-100 r5 lock screen SE (10 h 48 min, report only): \"\(longP.targetLabelFallback ?? "")\" width=\(wLong) room=\(room) w*0.8=\(wLong * 0.8)")
    }

    /// LUL-136 / LUL-137 r5 (P&D Option B + 1 rule): verifies the 3 P&D Lock Screen shot cases at `Awake 1 hr, 39 min` due `10:00 AM`
    /// fit on 1 line at 100% scale inside iPhone 17 Pro (~330 pt) and SE (311 pt), and that narrow fallback drops the suffix first,
    /// then drops `Awake …`, and NEVER drops the due time.
    func testLockScreenFeedPromptOptionBFitsAtFullScaleOnProAndSE() throws {
        Fmt.use24hOverride = false
        defer { Fmt.use24hOverride = nil }
        let roomPro: CGFloat = 330
        let roomSE: CGFloat = 375 - 2 * 16 - 2 * 16   // 311 pt
        func measureCandidate(_ c: LullActivityPresentation.LockScreenTargetCandidate, elapsed: LullActivityPresentation.Elapsed?) -> CGFloat {
            let text = (c.includeElapsed ? elapsed : nil).map { LullElapsedText.text($0) + Text(" · " + c.label) } ?? Text(c.label)
            let host = UIHostingController(rootView: text.font(LullActivityFont.ui(13, .medium)).monospacedDigit().fixedSize().environment(\.dynamicTypeSize, .large))
            return host.sizeThatFits(in: CGSize(width: 2000, height: 200)).width
        }
        /// Simulates `ViewThatFits(in: .horizontal)` over `candidates`: first `dropLast()` candidate whose 100%-scale width `<= width`, else `last`.
        func chosenCandidate(for p: LullActivityPresentation, width: CGFloat) -> LullActivityPresentation.LockScreenTargetCandidate {
            for c in p.lockScreenTargetCandidates.dropLast() {
                if measureCandidate(c, elapsed: p.elapsed) <= width { return c }
            }
            return p.lockScreenTargetCandidates.last!
        }

        let awake = Date().addingTimeInterval(-(1 * 3600 + 39 * 60 + 30)).timeIntervalSince1970

        // Shot 1: Nursing WITH start side -> "Awake 1 hr, 39 min · due 10:00 AM · start right"
        var nurseSide = base(.feedDue)
        nurseSide.awakeSinceAt = awake; nurseSide.feedMethod = "breast"; nurseSide.suggestedSide = "right"
        nurseSide.targetKind = "feed_now"; nurseSide.targetTimeAt = sec(t(10, 0))
        let pNurseSide = LullActivityPresentation(babyId: "b", style: .full, state: nurseSide, now: Date(), calendar: cal)
        let wNurseSide = measureCandidate(try XCTUnwrap(pNurseSide.lockScreenTargetCandidates.first), elapsed: pNurseSide.elapsed)
        print("LUL-136/137 Option B nursing+side: c1=\"\(pNurseSide.lockScreenTargetCandidates[0].label)\" width=\(wNurseSide) pt (Pro=\(roomPro), SE=\(roomSE))")
        XCTAssertEqual(chosenCandidate(for: pNurseSide, width: roomPro), pNurseSide.lockScreenTargetCandidates[0], "17 Pro must keep Candidate 1 with start right at 100% scale")
        XCTAssertLessThanOrEqual(wNurseSide, roomPro)
        XCTAssertLessThanOrEqual(wNurseSide, roomSE, "nursing+side Candidate 1 fits SE at 100% scale")

        // Shot 1b (r6): longest sub-hour elapsed ("Awake 59 min, 59 sec · due 10:00 AM · start right") fits SE's full 311 pt width at 100% scale
        var nurseSide59m = nurseSide
        nurseSide59m.awakeSinceAt = Date().addingTimeInterval(-(59 * 60 + 50)).timeIntervalSince1970
        let pNurseSide59m = LullActivityPresentation(babyId: "b", style: .full, state: nurseSide59m, now: Date(), calendar: cal)
        let wNurseSide59m = measureCandidate(try XCTUnwrap(pNurseSide59m.lockScreenTargetCandidates.first), elapsed: pNurseSide59m.elapsed)
        let literal59mHost = UIHostingController(
            rootView: Text("Awake 59 min, 59 sec · due 10:00 AM · start right")
                .font(LullActivityFont.ui(13, .medium)).monospacedDigit().fixedSize().environment(\.dynamicTypeSize, .large)
        )
        let wLiteral59m = literal59mHost.sizeThatFits(in: CGSize(width: 2000, height: 200)).width
        print("LUL-136/137 Option B nursing+side 59m59s: live=\(wNurseSide59m) pt literal=\(wLiteral59m) pt SE=\(roomSE)")
        XCTAssertEqual(chosenCandidate(for: pNurseSide59m, width: roomSE), pNurseSide59m.lockScreenTargetCandidates[0],
                       "Awake 59 min, 59 sec · due 10:00 AM · start right must fit SE 311 pt at 100% scale")
        XCTAssertLessThanOrEqual(wNurseSide59m, roomSE)
        XCTAssertLessThanOrEqual(wLiteral59m, roomSE)

        // Shot 2: Bottle WITH volume -> "Awake 1 hr, 39 min · due 10:00 AM · ~120 ml"
        var bottleVol = base(.feedDue)
        bottleVol.awakeSinceAt = awake; bottleVol.feedMethod = "bottle"; bottleVol.feedAmountMl = 120
        bottleVol.targetKind = "feed_now"; bottleVol.targetTimeAt = sec(t(10, 0))
        let pBottleVol = LullActivityPresentation(babyId: "b", style: .full, state: bottleVol, now: Date(), calendar: cal)
        let wBottleVol = measureCandidate(try XCTUnwrap(pBottleVol.lockScreenTargetCandidates.first), elapsed: pBottleVol.elapsed)
        print("LUL-136/137 Option B bottle+vol: c1=\"\(pBottleVol.lockScreenTargetCandidates[0].label)\" width=\(wBottleVol) pt (Pro=\(roomPro), SE=\(roomSE))")
        XCTAssertEqual(chosenCandidate(for: pBottleVol, width: roomPro), pBottleVol.lockScreenTargetCandidates[0], "17 Pro must keep Candidate 1 with ~120 ml at 100% scale")
        XCTAssertLessThanOrEqual(wBottleVol, roomPro)
        XCTAssertLessThanOrEqual(wBottleVol, roomSE, "bottle+vol Candidate 1 fits SE at 100% scale")

        // Shot 3: Nursing WITH NO side -> "Awake 1 hr, 39 min · Breast feed · due 10:00 AM"
        var nurseNoSide = base(.feedDue)
        nurseNoSide.awakeSinceAt = awake; nurseNoSide.feedMethod = "breast"; nurseNoSide.suggestedSide = nil
        nurseNoSide.targetKind = "feed_now"; nurseNoSide.targetTimeAt = sec(t(10, 0))
        let pNurseNoSide = LullActivityPresentation(babyId: "b", style: .full, state: nurseNoSide, now: Date(), calendar: cal)
        let wNurseNoSideC1 = measureCandidate(try XCTUnwrap(pNurseNoSide.lockScreenTargetCandidates.first), elapsed: pNurseNoSide.elapsed)
        let wNurseNoSideC2 = measureCandidate(pNurseNoSide.lockScreenTargetCandidates[1], elapsed: pNurseNoSide.elapsed)
        print("LUL-136/137 Option B nursing-noside: c1=\"\(pNurseNoSide.lockScreenTargetCandidates[0].label)\" (\(wNurseNoSideC1) pt) c2=\"\(pNurseNoSide.lockScreenTargetCandidates[1].label)\" (\(wNurseNoSideC2) pt)")
        XCTAssertEqual(chosenCandidate(for: pNurseNoSide, width: roomPro), pNurseNoSide.lockScreenTargetCandidates[0], "17 Pro keeps Breast feed · due 10:00 AM at 100% scale")
        XCTAssertLessThanOrEqual(wNurseNoSideC1, roomPro)
        // On SE (311 pt), either Candidate 1 or Candidate 2 fits at 100% scale while keeping Awake … and 10:00 AM
        let chosenNoSideSE = chosenCandidate(for: pNurseNoSide, width: roomSE)
        XCTAssertTrue(chosenNoSideSE.includeElapsed)
        XCTAssertTrue(chosenNoSideSE.label.contains("10:00 AM"))
        XCTAssertLessThanOrEqual(measureCandidate(chosenNoSideSE, elapsed: pNurseNoSide.elapsed), roomSE)

        // Narrow fallback progression: drops suffix first (keeps Awake + due time), then drops Awake …, NEVER drops due time
        let midNarrow = chosenCandidate(for: pNurseSide, width: 250)
        XCTAssertTrue(midNarrow.includeElapsed, "intermediate narrow width keeps Awake … and drops suffix first")
        XCTAssertFalse(midNarrow.label.contains("start right"), "suffix dropped before Awake …: \(midNarrow.label)")
        XCTAssertTrue(midNarrow.label.contains("10:00 AM"), "due time preserved: \(midNarrow.label)")

        for p in [pNurseSide, pBottleVol, pNurseNoSide] {
            let extremeNarrow = chosenCandidate(for: p, width: 190)
            XCTAssertFalse(extremeNarrow.includeElapsed, "extreme narrow width drops Awake … last: \(extremeNarrow)")
            XCTAssertTrue(extremeNarrow.label.contains("10:00 AM"), "due time must NEVER be dropped: \(extremeNarrow.label)")
            XCTAssertLessThanOrEqual(measureCandidate(extremeNarrow, elapsed: nil) * 0.8, 190)
        }
    }

}
