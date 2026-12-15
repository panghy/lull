import XCTest
@testable import Lull

/// The ambient backdrops: which scene each state shows, the change's timing curve, and the Reduce Motion and Low Power Mode rules.
@MainActor final class AmbientBackdropTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func home(_ ev: [EventDTO], _ now: Date) -> HomeModel { HomeModel.make(events: ev, plan: nil, now: now, calendar: cal) }

    func testEachStateHasItsScene() {
        XCTAssertEqual(AmbientState.of(home([sleep("n", t(19, 30, day: 10), t(6, 50))], t(10))), .dayAwake)
        XCTAssertEqual(AmbientState.of(home([sleep("n", t(19, 30, day: 10), t(6, 50)), sleep("nap", t(9, 30), nil)], t(10))), .dayNap)
        XCTAssertEqual(AmbientState.of(home([sleep("n", t(19, 30, day: 10), nil)], t(2, 10))), .nightAsleep)
        XCTAssertEqual(AmbientState.of(home([sleep("n", t(19, 30, day: 10), t(2, 0))], t(2, 10))), .nightWaking, "awake in the night: a night waking")
        // the sky's colours are the state tints' (day awake amber, a nap indigo, night near-black); waking is warmer
        XCTAssertEqual(AmbientState.dayAwake.scene.top, AmbientRGB(90, 59, 30))
        XCTAssertEqual(AmbientState.dayNap.scene.top, AmbientRGB(34, 32, 95))
        XCTAssertEqual(AmbientState.nightAsleep.scene.top, AmbientRGB(10, 10, 24))
        XCTAssertEqual(AmbientState.nightWaking.scene.warm, 0.08)
        // by day: a sun, no moon, no near clouds; at night: a moon and stars, no sun
        for s in [AmbientState.dayAwake, .dayNap] { XCTAssertGreaterThan(s.scene.sunAlpha, 0); XCTAssertEqual(s.scene.moonAlpha, 0); XCTAssertEqual(s.scene.near, 0) }
        for s in [AmbientState.nightAsleep, .nightWaking] { XCTAssertEqual(s.scene.sunAlpha, 0); XCTAssertGreaterThan(s.scene.moonAlpha, 0); XCTAssertGreaterThan(s.scene.stars, 0) }
        XCTAssertEqual(AmbientState.dayAwake.scene.cloudAlpha, 0.065, "the fainter day clouds")
    }

    /// The sun, moon and clouds are laid out in the width left of a trailing strip (the folded Duo's vertical bar), not behind it.
    func testTheSkysThingsKeepClearOfATrailingSafeInset() {
        let size = CGSize(width: 466, height: 1000)
        let plain = AmbientPainter.scale(size: size, trailingInset: 0)
        let strip = AmbientPainter.scale(size: size, trailingInset: 100)
        XCTAssertEqual(plain.sx, 466 / 402, accuracy: 1e-9)
        XCTAssertEqual(strip.sx, 366 / 402, accuracy: 1e-9, "scaled into the 366 pt left of the strip")
        XCTAssertEqual(strip.sy, plain.sy, "the height is untouched")
        // the sun's design x (right edge of its rays) ends left of the strip
        let sunRight = (AmbientState.dayAwake.scene.sunX + 60) * strip.sx
        XCTAssertLessThanOrEqual(sunRight, size.width - 100 + 0.5)
        XCTAssertEqual(AmbientPainter.scale(size: size, trailingInset: -5).sx, plain.sx, "a negative inset counts as none")
        XCTAssertEqual(AmbientPainter.scale(size: size, trailingInset: 500).sx, 0, accuracy: 1e-9, "never negative")
    }

    /// Only the vertical bar's strip moves the sky; a notch in landscape (a safe inset too) leaves it where it was.
    func testTheSkyIgnoresATrailingInsetUnlessTheVerticalBarIsInUse() {
        XCTAssertEqual(AmbientBackdrop.stripInset(trailingSafeInset: 59, verticalBar: false), 0, "a notched iPhone in landscape: pixel-identical")
        XCTAssertEqual(AmbientBackdrop.stripInset(trailingSafeInset: 100, verticalBar: true), 100, "the folded Duo's strip")
        XCTAssertEqual(AmbientBackdrop.stripInset(trailingSafeInset: -3, verticalBar: true), 0)
    }

    func testAChangeIsFastInWithALongEaseOut() {
        XCTAssertEqual(AmbientTiming.ease(0), 0)
        XCTAssertEqual(AmbientTiming.ease(0.42), 1 - exp(-1), accuracy: 1e-9, "τ = 0.42 s")
        XCTAssertGreaterThan(AmbientTiming.ease(1.2), 0.94, "about 94% within 1.2 s")
        XCTAssertGreaterThan(AmbientTiming.ease(AmbientTiming.settle), 0.999, "settled")
        // the scene moves every number together, from the old toward the new
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let tr = AmbientTransition(from: AmbientState.dayAwake.scene, to: .dayNap, since: start)
        let mid = tr.frame(at: start.addingTimeInterval(0.42), motion: .live(fps: 15))
        XCTAssertNil(mid.over)
        XCTAssertEqual(mid.base.sunAlpha, 0.7 + (0.3 - 0.7) * (1 - exp(-1)), accuracy: 1e-9)
        XCTAssertEqual(mid.base.top.b, 30 + (95 - 30) * (1 - exp(-1)), accuracy: 1e-9)
        XCTAssertEqual(tr.frame(at: start.addingTimeInterval(4), motion: .live(fps: 15)).base, AmbientState.dayNap.scene)
        XCTAssertTrue(tr.isRunning(at: start.addingTimeInterval(1), motion: .live(fps: 15)))
        XCTAssertFalse(tr.isRunning(at: start.addingTimeInterval(4), motion: .live(fps: 15)))
    }

    func testReduceMotionIsStillFramesThatCrossFadeAndLowPowerIsSlower() {
        XCTAssertEqual(AmbientMotion.of(reduceMotion: false, lowPower: false), .live(fps: 15))
        XCTAssertEqual(AmbientMotion.of(reduceMotion: true, lowPower: false), .still)
        XCTAssertEqual(AmbientMotion.of(reduceMotion: false, lowPower: true), .live(fps: 5), "Low Power Mode: 5 fps")
        XCTAssertEqual(AmbientMotion.of(reduceMotion: true, lowPower: true), .still)
        // a still backdrop: the loop's clock is frozen, and a change is the old scene with the new one faded over it in 0.4 s, no movement
        XCTAssertEqual(AmbientTiming.phase(Date(), still: true), 0)
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let tr = AmbientTransition(from: AmbientState.nightAsleep.scene, to: .nightWaking, since: start)
        let half = tr.frame(at: start.addingTimeInterval(0.2), motion: .still)
        XCTAssertEqual(half.base, AmbientState.nightAsleep.scene, "the old scene does not move")
        XCTAssertEqual(half.over, AmbientState.nightWaking.scene)
        XCTAssertEqual(half.overlay, 0.5, accuracy: 1e-9)
        let done = tr.frame(at: start.addingTimeInterval(0.4), motion: .still)
        XCTAssertEqual(done.base, AmbientState.nightWaking.scene); XCTAssertNil(done.over)
        XCTAssertFalse(tr.isRunning(at: start.addingTimeInterval(0.6), motion: .still), "then it stops drawing")
    }

    func testTheLoopIsSeamless() {
        let a = Date(timeIntervalSinceReferenceDate: 48), b = Date(timeIntervalSinceReferenceDate: 72)
        XCTAssertEqual(AmbientTiming.phase(a, still: false), AmbientTiming.phase(b, still: false), accuracy: 1e-9, "24 s apart: the same frame")
    }

    func testMoreStarsWithAFewLargerOnes() {
        let phone = AmbientSky.stars(.phone), pad = AmbientSky.stars(.padLandscape)
        XCTAssertEqual(phone.count, 120, "about 1.5 times the mock's 80")
        XCTAssertEqual(pad.count, 165, "about 1.5 times the mock's 110")
        let big = phone.filter { $0.size >= 3.2 }
        XCTAssertGreaterThanOrEqual(big.count, 5); XCTAssertLessThanOrEqual(big.count, 10, "a few")
        XCTAssertTrue(big.allSatisfy(\.fourPoint))
        XCTAssertTrue(phone.filter { $0.size < 3.2 }.allSatisfy { $0.size <= 3.2 })
        // the iPad's stars stay left of the Today column and clear of the ring's centre text
        XCTAssertTrue(pad.allSatisfy { $0.x <= 736 && hypot($0.x - 427, ($0.y - 376) * 1.3) > 215 })
        XCTAssertEqual(AmbientSky.stars(.phone), phone, "the same sky every time")
        // nor on the phone's centre text ("Asleep for 6 h 29 min")
        XCTAssertTrue(phone.allSatisfy { hypot($0.x - 201, ($0.y - 290) * 1.4) > 140 })
    }

    func testTheLayoutFollowsTheScreen() {
        XCTAssertEqual(AmbientLayout.of(CGSize(width: 402, height: 874)), .phone)
        XCTAssertEqual(AmbientLayout.of(CGSize(width: 375, height: 667)), .phone)
        XCTAssertEqual(AmbientLayout.of(CGSize(width: 1194, height: 834)), .padLandscape)
        XCTAssertEqual(AmbientLayout.of(CGSize(width: 834, height: 1194)), .phone, "iPad portrait: the phone's layout, scaled")
    }
}
