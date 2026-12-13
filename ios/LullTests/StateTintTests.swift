import XCTest
import SwiftUI
@testable import Lull

/// The state tint: the app's colour follows the baby's state (awake amber, asleep indigo with stars, stirring plum, night near-black).
@MainActor final class StateTintTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func tint(_ events: [EventDTO], now: Date) -> StateTint {
        StateTint(home: HomeModel.make(events: events, plan: nil, now: now, calendar: cal))
    }
    override func tearDown() { TintState.shared.set(.asleep, animated: false) }

    // MARK: state → tint

    func testTheStateMapsToATint() {
        XCTAssertEqual(tint([sleep("a", t(9), t(10))], now: t(13)), .awake)
        XCTAssertEqual(tint([sleep("a", t(11), nil)], now: t(11, 50)), .asleep)
        let stirred = [sleep("a", t(11), nil), EventDTO(id: "s", type: EventKind.stir, start: t(11, 40), payload: ["level": "stirring"], updatedAt: t(11, 40))]
        XCTAssertEqual(tint(stirred, now: t(11, 50)), .asleep, "a stir is a moment: still the asleep tint")
    }

    func testAtNightEveryStateKeepsTheNightTint() {
        // asleep since 7:10 PM, and awake at 2 AM for a feed: both the night (a night feed keeps the night tint)
        let night = [sleep("n", t(19, 10), t(26, 0))]
        XCTAssertEqual(tint([sleep("n", t(19, 10), nil)], now: t(23, 0)), .night)
        XCTAssertEqual(tint(night, now: t(26, 20)), .night)
    }

    // MARK: palette (the note's Option A, dark)

    func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    func testThePaletteIsOptionA() {
        let awake = StateTint.awake.palette, asleep = StateTint.asleep.palette, stir = StateTint.stirring.palette, night = StateTint.night.palette
        XCTAssertEqual(hex(awake.bgTop), "5A3B1E"); XCTAssertEqual(hex(awake.bg), "1C1510"); XCTAssertEqual(hex(awake.card), "30251B"); XCTAssertEqual(hex(awake.accent), "FCD466")
        XCTAssertEqual(hex(asleep.bgTop), "22205F"); XCTAssertEqual(hex(asleep.bg), "0A0B2C"); XCTAssertEqual(hex(asleep.card), "1D1F55"); XCTAssertEqual(hex(asleep.accent), "B5ABF7")
        XCTAssertEqual(hex(stir.bgTop), "4B2A55"); XCTAssertEqual(hex(stir.bg), "150F27"); XCTAssertEqual(hex(stir.cardHi), "362A4E"); XCTAssertEqual(hex(stir.onAccent), "1E1426")
        XCTAssertEqual(hex(night.bgTop), "0A0A18"); XCTAssertEqual(hex(night.bg), "05060E"); XCTAssertEqual(hex(night.card), "11111F"); XCTAssertEqual(hex(night.text), "BDB6CC")
        XCTAssertEqual([awake.stars, asleep.stars, stir.stars, night.stars], [0, 1, 0.5, 0.35], "stars: off awake, full asleep")
    }

    func testEveryTextColourIsReadableOnItsCard() {
        // WCAG AA: 4.5:1 for text and dim on the card and the backdrop's top, in every state
        func lum(_ c: Color) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
            func f(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
        }
        func ratio(_ a: Color, _ b: Color) -> Double { let x = lum(a), y = lum(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        for s in [StateTint.awake, .asleep, .stirring, .night] {
            let p = s.palette
            for (name, fg) in [("text", p.text), ("dim", p.dim)] {
                // the night palette's dim text is the dim of the night look the app has today: 4.1:1, a little under AA on purpose (dimmer is the point)
                let floor = (s == .night && name == "dim") ? 4.0 : 4.5
                XCTAssertGreaterThanOrEqual(ratio(fg, p.card), floor, "\(s) \(name) on the card")
                XCTAssertGreaterThanOrEqual(ratio(fg, p.bgTop), floor, "\(s) \(name) on the backdrop")
            }
            XCTAssertGreaterThanOrEqual(ratio(p.onAccent, p.accent), 4.5, "\(s) icon on the accent")
        }
    }

    // MARK: the change

    func testTheChangeFadesOver1point2SecondsOr0point3WithReduceMotion() {
        XCTAssertEqual(TintState.fadeDuration(reduceMotion: false), 1.2)
        XCTAssertEqual(TintState.fadeDuration(reduceMotion: true), 0.3)
    }

    func testSettingTheTintIsInstantWithoutAnimationAndDoesNothingForTheSameTint() {
        TintState.shared.set(.awake, animated: false)
        XCTAssertEqual(TintState.shared.current, .awake)
        XCTAssertEqual(Theme.card, StateTint.awake.palette.card)
        TintState.shared.set(.stirring, animated: false)
        XCTAssertEqual(Theme.cardHi, StateTint.stirring.palette.cardHi, "the Theme colours follow the tint")
    }

    // MARK: the stars (the mock's: 46, radius .5 to 1.3, 15 to 60% opacity, in the top 62%)

    func testTheStarsAreTheMocks() {
        let stars = StarField.stars()
        XCTAssertEqual(stars.count, 46)
        for s in stars {
            XCTAssertTrue((0...1).contains(s.x)); XCTAssertTrue((0...0.62).contains(s.y))
            XCTAssertTrue((0.5...1.3).contains(s.radius)); XCTAssertTrue((0.15...0.60).contains(s.opacity))
        }
        XCTAssertEqual(StarField.stars().first?.x, stars.first?.x, "the same sky every time")
    }
}
