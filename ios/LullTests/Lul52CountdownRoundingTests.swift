import XCTest
@testable import Lull

/// LUL-52: the zone bar's "… left" and "opens in …" round the time left up to the whole minute, as the ring's centre does, so the two
/// never disagree by a minute and the bar never says "0 min left" while time remains. Elapsed times still round down.
@MainActor
final class Lul52CountdownRoundingTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func bar(end: Date, opensAt: Date? = nil, opensLabel: String = "opens in ") -> ZoneBarModel {
        ZoneBarModel(title: "Nap window", start: base.addingTimeInterval(-3600), end: end, marks: [], opensAt: opensAt, opensLabel: opensLabel)
    }
    private func ring(_ left: TimeInterval) -> String? {
        RingCentre.countdown(to: base.addingTimeInterval(left), now: base).map(HomeModel.durationText)
    }

    func testTimeLeftRoundsUpLikeTheRingCentre() {
        let cases: [(TimeInterval, String)] = [(1370, "23 min"), (10, "1 min"), (1380, "23 min"), (3540.5, "1 h"), (0.4, "1 min")]
        for (left, want) in cases {
            XCTAssertEqual(bar(end: base.addingTimeInterval(left)).timeLeft(now: base), "\(want) left", "\(left)s")
            XCTAssertEqual(ring(left), want, "the ring centre says the same for \(left)s")
        }
        XCTAssertEqual(bar(end: base.addingTimeInterval(2 * 3600 + 1)).timeLeft(now: base), "2 h 1 min left")
        XCTAssertEqual(bar(end: base.addingTimeInterval(2 * 3600)).timeLeft(now: base), "2 h left", "an exact whole minute gains nothing")
    }

    func testNeverZeroMinutesLeft() {
        XCTAssertEqual(bar(end: base.addingTimeInterval(10)).timeLeft(now: base), "1 min left")
        XCTAssertEqual(bar(end: base).timeLeft(now: base), "past the limit")
        XCTAssertEqual(bar(end: base.addingTimeInterval(-10)).timeLeft(now: base), "past the limit")
    }

    func testOpensInRoundsUp() {
        func opens(_ s: TimeInterval) -> String {
            bar(end: base.addingTimeInterval(7200), opensAt: base.addingTimeInterval(s), opensLabel: "morning in ").timeLeft(now: base)
        }
        XCTAssertEqual(opens(54 * 60 + 10), "morning in 55 min")
        XCTAssertEqual(opens(10), "morning in 1 min")
        XCTAssertEqual(opens(55 * 60), "morning in 55 min")
        XCTAssertEqual(bar(end: base.addingTimeInterval(7200), opensAt: base.addingTimeInterval(74 * 60 + 30)).timeLeft(now: base), "opens in 1 h 15 min")
    }

    func testElapsedStillRoundsDown() {
        XCTAssertEqual(HomeModel.durationText(14 * 60 + 59), "14 min")
        XCTAssertEqual(HomeModel.durationText(59), "0 min")
        XCTAssertEqual(HomeModel.countdownSeconds(22 * 60 + 50), 23 * 60)
        XCTAssertEqual(HomeModel.countdownSeconds(23 * 60), 23 * 60)
        XCTAssertEqual(HomeModel.countdownSeconds(0), 0)
        XCTAssertEqual(HomeModel.countdownSeconds(-5), 0)
    }
}
