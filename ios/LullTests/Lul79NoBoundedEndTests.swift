import XCTest
import SwiftUI
@testable import Lull

/// LUL-79 (P&D, 2026-12-20): no bounded end means no progress bar, everywhere. A breast feed, a must-wake and an overdue phase have no
/// `windowStart`/`windowEnd` (`Track.solid`): the Lock Screen, the expanded Island, the widgets and Watch Now draw no bar, the Island's ring
/// keeps its still halo, and on the cards the line under the bar ("Started 4:40") moves up into its place with no gap.
/// Also: "… in" beside a countdown number on every surface ("… soon" only where no number shows), non-breaking spaces inside durations,
/// and the event form's "Fed 20 min" / "Feeding for 20 min".
@MainActor final class Lul79NoBoundedEndTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul79NoBoundedEndTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }
    /// The text of `s` from `from` up to `to` (or the end).
    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    func base(_ phase: LullActivityPhase) -> State { State(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: phase) }

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    // MARK: No bounded end, no bar

    func testTheTrackSaysWhetherThereIsABar() {
        XCTAssertNil(LullActivityPresentation.Track.solid.bar)
        XCTAssertFalse(LullActivityPresentation.Track.solid.showsBar)
        XCTAssertEqual(LullActivityPresentation.Track.progress(t(14)...t(15)).bar, t(14)...t(15))
        XCTAssertTrue(LullActivityPresentation.Track.progress(t(14)...t(15)).showsBar)
        // a zero-length range (bad data) is still bounded: an empty bar, never the halo (LUL-54)
        XCTAssertTrue(LullActivityPresentation.Track.progress(t(15)...t(15)).showsBar)
    }

    func testANursingCardHasNoBarAndItsStartedLineTakesTheBarsPlace() {
        var s = base(.feedBreast); s.openEventId = "f1"; s.feedSide = "left"; s.startedAt = sec(t(16, 40))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(16, 41), calendar: cal)
        XCTAssertEqual(p.phaseLabel, "Feeding · Left")
        XCTAssertFalse(p.track.showsBar, "37 seconds into a feed a full bar read as done")
        XCTAssertEqual(p.islandTrack, .halo)
        XCTAssertEqual(p.targetLabel, "Started 4:40 PM")
        // paused: still no bar
        s.localFeedPausedSec = 120
        XCTAssertFalse(LullActivityPresentation(babyId: "b", style: .full, state: s, calendar: cal).track.showsBar)
    }

    func testEveryPhaseWithoutAWindowHasNoBarAndEveryPhaseWithOneKeepsIt() {
        for phase in [LullActivityPhase.feedBreast, .napMustWake, .putDownOverdue, .feedOverdue, .feedDue, .nap] {
            let p = LullActivityPresentation(babyId: "b", style: .full, state: base(phase), calendar: cal)
            XCTAssertFalse(p.track.showsBar, "\(phase)")
            XCTAssertEqual(p.islandTrack, .halo, "\(phase)")
        }
        var nap = base(.napWakeSoon); nap.windowStartAt = sec(t(14)); nap.windowEndAt = sec(t(14, 30))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: nap, calendar: cal)
        XCTAssertEqual(p.track.bar, t(14)...t(14, 30))
        XCTAssertEqual(p.islandTrack, .progress(t(14)...t(14, 30), countsDown: false))
    }

    func testTheZoneBarDrawsNothingForASolidTrack() throws {
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let bar = try section(views, from: "struct LullZoneBar: View", to: "/// The baby's colour dot.")
        XCTAssertFalse(bar.contains("Capsule().fill(tint).frame(height: height)"), "no full accent bar for a phase with no end")
        XCTAssertTrue(bar.contains("case .solid:\n            EmptyView()"), bar)
    }

    func testTheCardsDrawTheBarOnlyWhenItHasAnEnd() throws {
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let lock = try section(views, from: "struct LullLockScreenCard: View", to: "@ViewBuilder private var header")
        XCTAssertTrue(lock.contains("if p.track.showsBar { LullZoneBar(track: p.track, tint: p.tint.color) }"), lock)
        let island = try source("LullWidgets/LullWidgets.swift")
        XCTAssertTrue(island.contains("if p.track.showsBar { LullZoneBar(track: p.track, tint: p.tint.color, height: 4) }"))
        let widgets = try source("LullWidgetShared/LullWidgetViews.swift")
        XCTAssertTrue(widgets.contains("if display.track.showsBar { LullZoneBar(track: display.track, tint: ink.accent(display), height: 3.5).widgetAccentable() }"))
        XCTAssertTrue(widgets.contains("} else if display.track.showsBar {\n                    LullZoneBar(track: display.track, tint: .primary, height: 3).padding(.top, 2)"))
        // the Home hero's target line keeps no "bar" spacing of its own when there is no bar
        XCTAssertTrue(widgets.contains(".padding(.top, display.track.showsBar ? 5 : 0)"))
    }

    func testTheWidgetGaugeReadsEmptyNotFullWithNoEnd() {
        let d = WidgetDisplay(kind: .feeding, phaseLabel: "Feeding", symbol: "drop.fill", tint: .mint, clock: .countUp(from: t(14)), track: .solid)
        XCTAssertEqual(d.progress(at: t(14, 10)), 0, "a full gauge for a feed with no end read as done")
        let asleep = WidgetDisplay(kind: .asleep, phaseLabel: "Asleep", symbol: "moon.zzz.fill", tint: .lavender, clock: .countUp(from: t(14)), track: .solid)
        XCTAssertEqual(asleep.progress(at: t(14, 10)), 0)
        // overdue stays a full amber gauge, as the Watch face's overdue arc
        let overdue = WidgetDisplay(kind: .putDown, phaseLabel: "Nap overdue", symbol: "moon.stars.fill", tint: .overdue, clock: .countUp(from: t(14)), track: .solid)
        XCTAssertEqual(overdue.progress(at: t(14, 10)), 1)
    }

    // MARK: Wording: "… in" beside a number

    func testCountdownLabelsSayInOnEverySurface() {
        var s = base(.putDownSoon)
        for cue in [false, true] {
            s.inCueZone = cue; s.isBedtime = nil
            XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Nap in")
            s.isBedtime = true
            XCTAssertEqual(LullActivityPresentation.phaseLabel(.putDownSoon, s), "Bedtime in")
        }
        var feed = base(.feedUpcoming)
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.feedUpcoming, feed), "Feed in")
        feed.isDreamFeed = true
        XCTAssertEqual(LullActivityPresentation.phaseLabel(.feedUpcoming, feed), "Dream feed in")
    }

    func testVoiceOverSaysNapInWithItsMinutes() {
        var s = base(.putDownSoon); s.inCueZone = true
        s.windowStartAt = sec(t(13)); s.windowEndAt = sec(t(14)); s.targetKind = "ideal_down"; s.targetTimeAt = sec(t(14))
        let p = LullActivityPresentation(babyId: "b", style: .full, state: s, now: t(13, 8), calendar: cal)
        XCTAssertTrue(p.accessibilityLabel.contains("Nap in 52 minutes"), p.accessibilityLabel)
        var f = base(.feedUpcoming); f.targetKind = "feed_at"; f.targetTimeAt = sec(t(14))
        let fp = LullActivityPresentation(babyId: "b", style: .full, state: f, now: t(13, 40), calendar: cal)
        XCTAssertEqual(fp.phaseLabel, "Feed in")
        XCTAssertTrue(fp.accessibilityLabel.contains("Feed in 20 minutes"), fp.accessibilityLabel)
        XCTAssertFalse(fp.accessibilityLabel.contains("in in"), fp.accessibilityLabel)
    }

    func testALabelWithNoNumberBesideItSaysSoon() {
        XCTAssertEqual(LullActivityPresentation.withoutNumber("Nap in"), "Nap soon")
        XCTAssertEqual(LullActivityPresentation.withoutNumber("Bedtime in"), "Bedtime soon")
        XCTAssertEqual(LullActivityPresentation.withoutNumber("Feed in"), "Feed soon")
        XCTAssertEqual(LullActivityPresentation.withoutNumber("Dream feed in"), "Dream feed soon")
        XCTAssertEqual(LullActivityPresentation.withoutNumber("Nap now"), "Nap now")
        XCTAssertEqual(LullActivityPresentation.withoutNumber("Asleep"), "Asleep")
        // a card whose countdown has no time to count to says "soon", never a bare "Feed in"
        let p = LullActivityPresentation(babyId: "b", style: .full, state: base(.feedUpcoming), calendar: cal)
        XCTAssertEqual(p.clock, .none)
        XCTAssertEqual(p.phaseLabel, "Feed soon")
    }

    // MARK: Non-breaking spaces inside durations

    func testDurationsAndAmountsKeepTheirSpacesTogether() {
        let nb = "\u{00A0}"
        XCTAssertEqual(Fmt.keepingAmountsTogether("~1 h 45 min"), "~1\(nb)h\(nb)45\(nb)min")
        XCTAssertEqual(Fmt.keepingAmountsTogether("Nap in 55 min · 3:35 PM · ~1 h 45 min"), "Nap in 55\(nb)min · 3:35 PM · ~1\(nb)h\(nb)45\(nb)min",
                       "only the spaces inside an amount: the line still breaks between words")
        XCTAssertEqual(Fmt.keepingAmountsTogether("~2:40 PM for ~120 ml"), "~2:40 PM for ~120\(nb)ml")
        XCTAssertEqual(Fmt.keepingAmountsTogether("~4 oz"), "~4\(nb)oz")
        XCTAssertEqual(Fmt.keepingAmountsTogether("13 h 58"), "13\(nb)h\(nb)58")
        XCTAssertEqual(Fmt.keepingAmountsTogether("~7:00 PM for ~11 h"), "~7:00 PM for ~11\(nb)h")
        XCTAssertEqual(Fmt.keepingAmountsTogether("2 hr, 5 min"), "2\(nb)hr, 5\(nb)min")
        XCTAssertEqual(Fmt.keepingAmountsTogether("Push 10 minutes"), "Push 10 minutes", "not a unit Lull abbreviates")
        XCTAssertEqual(Fmt.keepingAmountsTogether("3 hungry babies"), "3 hungry babies")
    }

    func testTheWrappingTextsUseTheNonBreakingForm() throws {
        let status = try source("Lull/Home/StatusFullText.swift")
        XCTAssertTrue(status.contains("CappedText(text: Fmt.keepingAmountsTogether(headline)"), "the Home status line")
        XCTAssertTrue(status.contains("CappedText(text: Fmt.keepingAmountsTogether(detail)"))
        XCTAssertTrue(status.contains(".accessibilityLabel(detail)"), "VoiceOver reads the plain text")
        let cards = try source("Lull/Home/RingCards.swift")
        XCTAssertEqual(cards.components(separatedBy: "Text(Fmt.keepingAmountsTogether(c.summary))").count - 1, 2, "the planned and predicted cards")
        XCTAssertEqual(cards.components(separatedBy: ".accessibilityLabel(c.summary)").count - 1, 2)
    }

    // MARK: The event form's line under the times card

    func testTheEventFormSaysFedWhenTheFeedEndedAndFeedingForWhileItRuns() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        var d = EventDraft(now: now)
        d.type = EventKind.breast; d.start = now.addingTimeInterval(-30 * 60); d.end = now.addingTimeInterval(-10 * 60)
        d.side = "left"; d.sideMinutes = ["left": 20]
        XCTAssertEqual(d.timesSummary(now: now), "Fed 20 min")
        d.end = nil
        XCTAssertEqual(d.timesSummary(now: now), "Feeding for 20 min · paused 10 min", "still going, with its pauses so far, as \"Fed\" (P&D L3)")
    }

    // MARK: Shots for P&D (attached to the run, LUL-80)

    /// Nursing on the Lock Screen, the Island and the Smart Stack card (no bar; the halo), and the nap prompt before and inside the cue
    /// window plus one feed countdown ("Nap in", "Feed in"). Test data only: the baby is the fixture's "Theo".
    func testLul79ShotsAreAttached() async throws {
        let now = Date()
        // the Lock Screen draws the .full presentation, the Watch Smart Stack its own .compact one ("Started 2:00p")
        func both(_ phase: LullActivityPhase, _ edit: (inout State) -> Void) -> (full: LullActivityPresentation, compact: LullActivityPresentation) {
            var st = base(phase); edit(&st)
            return (LullActivityPresentation(babyId: "b", style: .full, state: st, now: now, calendar: .current),
                    LullActivityPresentation(babyId: "b", style: .compact, state: st, now: now, calendar: .current))
        }
        let feedingBoth = both(.feedBreast) { $0.openEventId = "f1"; $0.feedSide = "left"; $0.startedAt = sec(now.addingTimeInterval(-37)) }
        let feeding = feedingBoth.full
        let paused = both(.feedBreast) { $0.openEventId = "f1"; $0.feedSide = "right"; $0.startedAt = sec(now.addingTimeInterval(-900)); $0.localFeedPausedSec = 754 }
        let ideal = now.addingTimeInterval(52 * 60)
        func nap(cue: Bool) -> (full: LullActivityPresentation, compact: LullActivityPresentation) {
            both(.putDownSoon) { $0.inCueZone = cue; $0.windowStartAt = sec(now.addingTimeInterval(-20 * 60)); $0.windowEndAt = sec(ideal)
                $0.targetKind = "ideal_down"; $0.targetTimeAt = sec(ideal); $0.planRowId = "n1" }
        }
        let feedIn = both(.feedUpcoming) { $0.feedMethod = "bottle"; $0.feedAmountMl = 120; $0.planRowId = "f2"
            $0.windowStartAt = sec(now.addingTimeInterval(-40 * 60)); $0.windowEndAt = sec(now.addingTimeInterval(20 * 60))
            $0.targetKind = "feed_at"; $0.targetTimeAt = sec(now.addingTimeInterval(20 * 60)) }
        let cards: [(String, (full: LullActivityPresentation, compact: LullActivityPresentation))] = [("nursing", feedingBoth), ("nursing-paused", paused), ("nap-before-cue", nap(cue: false)),
                                                           ("nap-in-cue", nap(cue: true)), ("feed-in", feedIn)]
        for (name, pair) in cards {
            let p = pair.full
            let lock = LullLockScreenCard(p: p).frame(width: 370).background(LullPalette.bg).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            attach(try await render(lock, width: 370), "LUL-79 lock \(name)")
            attach(try await render(LullWatchCard(p: pair.compact).frame(width: 170).background(Color.black), width: 170), "LUL-79 smart-stack \(name)")
        }
        let island = HStack(spacing: 16) {
            HStack(spacing: 0) {
                LullIslandCompactLeading(p: feeding).frame(width: 52, alignment: .leading)
                Color.clear.frame(width: 126)
                LullIslandCompactTrailing(p: feeding).frame(width: 52, alignment: .trailing)
            }
            .padding(.horizontal, 14).frame(height: 37).background(Capsule().fill(Color.black))
            LullIslandMinimal(p: feeding).frame(width: 37, height: 37).background(Circle().fill(Color.black))
        }
        .padding(16).frame(width: 402).background(Color(white: 0.3))
        attach(try await render(island, width: 402), "LUL-79 island nursing (halo)")
    }

    private func attach(_ image: UIImage, _ name: String) {
        let a = XCTAttachment(image: image); a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    /// A view drawn in a window (live timers render there), dark, at 3x.
    private func render(_ view: some View, width: CGFloat) async throws -> UIImage {
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map { UIWindow(windowScene: $0) })
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: AnyView(view))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        host.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
    }
}
