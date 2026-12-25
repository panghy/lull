import CoreGraphics
import Foundation
import XCTest
@testable import LullWatch

/// LUL-168: verifies `LullWatchCard`'s live `nonisolated` late-suffix helper, bounded timer scale,
/// and `Fmt.digitalElapsedStyle` compile and behave identically inside the watchOS target
/// (`SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated`).
final class Lul168WatchSmartStackLateTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func t(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m, second: s))!
    }

    func testWatchTargetLiveLateTimerHelpers() {
        let mustWake = t(2, 28)
        let sleepStart = t(1, 0)

        var style = Fmt.digitalElapsedStyle
        style.locale = Locale(identifier: "en_US")
        style.calendar = cal
        XCTAssertEqual(style.format(mustWake..<mustWake.addingTimeInterval(6 * 60 + 4)), "6:04")
        XCTAssertEqual(style.format(mustWake..<mustWake.addingTimeInterval(59 * 60 + 59)), "59:59")
        XCTAssertEqual(style.format(mustWake..<mustWake.addingTimeInterval(72 * 60 + 4)), "1:12:04")
        XCTAssertEqual(style.format(mustWake..<mustWake.addingTimeInterval(2 * 3600)), "2:00:00")

        var should = LullActivityAttributes.ContentState(
            babyName: "Theo",
            babyColorIndex: 2,
            showBabyName: true,
            phase: .napShouldWake
        )
        should.startedAt = floor(sleepStart.timeIntervalSince1970)
        should.windowStartAt = floor(t(2, 8).timeIntervalSince1970)
        should.windowEndAt = floor(mustWake.timeIntervalSince1970)
        should.targetKind = LullActivityTargetKind.wakeBy.rawValue
        should.targetTimeAt = floor(mustWake.timeIntervalSince1970)

        let pBefore = LullActivityPresentation(babyId: "b", style: .compact, state: should, now: mustWake.addingTimeInterval(-1), calendar: cal)
        XCTAssertNil(LullWatchCard.clockSuffix(for: pBefore))

        let pOnTime = LullActivityPresentation(babyId: "b", style: .compact, state: should, now: mustWake, calendar: cal)
        XCTAssertNil(LullWatchCard.clockSuffix(for: pOnTime))

        var late = LullActivityAttributes.ContentState(
            babyName: "Theo",
            babyColorIndex: 2,
            showBabyName: true,
            phase: .napMustWake
        )
        late.startedAt = floor(sleepStart.timeIntervalSince1970)
        late.targetKind = LullActivityTargetKind.wakeNow.rawValue
        late.targetTimeAt = floor(mustWake.timeIntervalSince1970)

        for offset in [1.0, 6 * 60 + 4.0, 72 * 60 + 4.0] {
            let pLate = LullActivityPresentation(babyId: "b", style: .compact, state: late, now: mustWake.addingTimeInterval(offset), calendar: cal)
            XCTAssertEqual(LullWatchCard.clockSuffix(for: pLate), "late")
            XCTAssertEqual(LullWatchCard.clockCountUpStyle(for: pLate), .digital)
        }

        // Non-countUp clock never emits suffix
        var nonCountUp = LullActivityPresentation(babyId: "b", style: .compact, state: late, now: mustWake.addingTimeInterval(360), calendar: cal)
        nonCountUp.clock = .countDown(to: mustWake)
        XCTAssertNil(LullWatchCard.clockSuffix(for: nonCountUp))

        XCTAssertEqual(LullWatchCard.timerMinScale, 0.6, accuracy: 1e-9)
    }
}
