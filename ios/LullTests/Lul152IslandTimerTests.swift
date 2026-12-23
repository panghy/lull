import XCTest
import SwiftUI
@testable import Lull

/// LUL-152: the Dynamic Island compact trailing timer centers its digits (`ZStack(alignment: .center)` +
/// `.multilineTextAlignment(.center)`) and sizes its hidden placeholder by digit class ("00:00" under 1 h,
/// "0:00:00" at 1 h+), so short timers like 4:51 are centered in the vertical pill and compact slot rather
/// than right-aligned inside a 7-character box.
@MainActor final class Lul152IslandTimerTests: XCTestCase {
    typealias State = LullActivityAttributes.ContentState
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul152IslandTimerTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }
    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }
    private func base(_ phase: LullActivityPhase) -> State {
        State(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: phase)
    }

    private func fittedWidth(_ view: some View) -> CGFloat {
        UIHostingController(rootView: AnyView(view)).sizeThatFits(in: CGSize(width: 2000, height: 200)).width
    }

    // MARK: Compact trailing sizing by digit class

    func testUnderHourCompactTrailingMatchesShortPlaceholderAndIsNarrowerThanOneHourPlus() throws {
        let now = Date()
        let shortPin = fittedWidth(Text("00:00").font(LullIslandTimerText.font).monospacedDigit().lineLimit(1))
        let widePin = fittedWidth(Text("0:00:00").font(LullIslandTimerText.font).monospacedDigit().lineLimit(1))
        XCTAssertLessThan(shortPin, widePin, "\"00:00\" must be strictly narrower than \"0:00:00\"")
        XCTAssertLessThanOrEqual(widePin, 52, "\"0:00:00\" still fits the compact trailing slot")

        // Countdowns under 1 hour (4:51 and 45:12) vs a 2:14:05 timer
        var s451 = base(.napWakeSoon)
        s451.targetKind = LullActivityTargetKind.wakeIn.rawValue
        s451.targetTimeAt = sec(now.addingTimeInterval(4 * 60 + 51))
        let p451 = LullActivityPresentation(babyId: "b", style: .full, state: s451, now: now, calendar: cal)

        var s4512 = base(.napWakeSoon)
        s4512.targetKind = LullActivityTargetKind.wakeIn.rawValue
        s4512.targetTimeAt = sec(now.addingTimeInterval(45 * 60 + 12))
        let p4512 = LullActivityPresentation(babyId: "b", style: .full, state: s4512, now: now, calendar: cal)

        var s2h = base(.nap)
        s2h.startedAt = sec(now.addingTimeInterval(-(2 * 3600 + 14 * 60 + 5)))
        let p2h = LullActivityPresentation(babyId: "b", style: .full, state: s2h, now: now, calendar: cal)

        let w451 = fittedWidth(LullIslandCompactTrailing(p: p451))
        let w4512 = fittedWidth(LullIslandCompactTrailing(p: p4512))
        let w2h = fittedWidth(LullIslandCompactTrailing(p: p2h))

        XCTAssertEqual(w451, shortPin, accuracy: 0.5, "4:51 countdown uses the \"00:00\" placeholder width (\(w451) vs \(shortPin))")
        XCTAssertEqual(w4512, shortPin, accuracy: 0.5, "45:12 countdown uses the \"00:00\" placeholder width (\(w4512) vs \(shortPin))")
        XCTAssertEqual(w451, w4512, accuracy: 0.5, "4:51 and 45:12 share the same width under an hour (no jitter)")
        XCTAssertEqual(w2h, widePin, accuracy: 0.5, "2:14:05 keeps the \"0:00:00\" placeholder width (\(w2h) vs \(widePin))")
        XCTAssertLessThan(w451, w2h, "4:51 must be strictly narrower than 2:14:05")
        XCTAssertLessThan(w4512, w2h, "45:12 must be strictly narrower than 2:14:05")

        // Paused timers follow the same digit-class rule (4:51 and 45:12 -> "00:00"; 2:14:05 -> "0:00:00")
        var paused451 = p2h; paused451.clock = .paused(seconds: 4 * 60 + 51)
        var paused4512 = p2h; paused4512.clock = .paused(seconds: 45 * 60 + 12)
        var paused2h = p2h; paused2h.clock = .paused(seconds: 2 * 3600 + 14 * 60 + 5)

        let wp451 = fittedWidth(LullIslandCompactTrailing(p: paused451))
        let wp4512 = fittedWidth(LullIslandCompactTrailing(p: paused4512))
        let wp2h = fittedWidth(LullIslandCompactTrailing(p: paused2h))

        XCTAssertEqual(wp451, shortPin, accuracy: 0.5, "paused 4:51 matches \"00:00\"")
        XCTAssertEqual(wp4512, shortPin, accuracy: 0.5, "paused 45:12 matches \"00:00\"")
        XCTAssertEqual(wp2h, widePin, accuracy: 0.5, "paused 2:14:05 matches \"0:00:00\"")
        XCTAssertLessThan(wp451, wp2h, "paused 4:51 is strictly narrower than paused 2:14:05")
    }

    // MARK: Centered alignment without trailing text alignment

    func testIslandTimerUsesCenteredAlignmentWithoutTrailingTextAlignment() throws {
        let views = try source("LullLiveActivityShared/LullActivityViews.swift")
        let timer = try section(views, from: "struct LullIslandTimerText: View", to: "/// Compact trailing:")
        XCTAssertTrue(timer.contains("ZStack(alignment: .center)"), "LullIslandTimerText must center its ZStack")
        XCTAssertFalse(timer.contains("ZStack(alignment: .trailing)"), "LullIslandTimerText must not right-align its ZStack")
        XCTAssertTrue(timer.contains(".multilineTextAlignment(.center)"), "LullIslandTimerText must explicitly center Text(timerInterval:) digits")
        XCTAssertFalse(timer.contains("Text(Self.widest).hidden()"), "LullIslandTimerText must size its hidden placeholder dynamically")

        let trailing = try section(views, from: "struct LullIslandCompactTrailing: View", to: "/// Minimal:")
        XCTAssertFalse(trailing.contains(".multilineTextAlignment(.trailing)"), "LullIslandCompactTrailing must not force trailing text alignment")
    }
}
