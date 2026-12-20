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
        // the sun (and the tips of its rays, 22 pt past its disc) ends left of the strip
        for st in AmbientState.allCases where st.scene.sunAlpha > 0 {
            let m = AmbientSkyMetrics(size: size, trailingInset: 100, verticalBarInUse: true)
            let sun = AmbientOrbPlacement.sun(st.scene, m)
            XCTAssertLessThanOrEqual(sun.x + AmbientOrbPlacement.sunRadius + (st.scene.rays > 0 ? 22 : 0), size.width - 100 + 0.5, "\(st)")
        }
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

    // MARK: LUL-2: the sun and the moon in the open sky, on every screen

    /// A screen the app runs on: the window, its layout, the content beside the rail, the folded Duo's strip and the safe area.
    @MainActor struct Profile {
        var name: String
        var w: Double, h: Double
        var mode: LayoutMode
        var trailingInset = 0.0, safeTop = 0.0, safeLeading = 0.0, safeTrailing = 0.0, safeBottom = 0.0
        /// The system's vertical bar (the folded Duo, the unfolded Duo in landscape): its strip is `trailingInset`, and there is no rail.
        var verticalBar = false
        var size: CGSize { CGSize(width: w, height: h) }
        var showsLeftRail: Bool { LayoutMode.showsLeftRail(mode, usesVerticalBar: verticalBar, usesDock: false) }
        var railWidth: Double { showsLeftRail ? NavRailMetrics.of(safeLeading: safeLeading, safeTop: safeTop, safeBottom: safeBottom).railWidth : 0 }
        var headerTop: Double { Double(EdgeMargins.top(safeTop: safeTop, mode: mode)) }
        /// What the root sets: the window inside its safe area, less the rail.
        var contentWidth: Double { w - safeLeading - safeTrailing - railWidth }
        var metrics: AmbientSkyMetrics {
            AmbientSkyMetrics(size: size, layoutMode: mode, contentWidth: contentWidth, trailingInset: trailingInset, safeTop: safeTop, safeLeading: safeLeading,
                              verticalBarInUse: verticalBar)
        }
        var twoPane: Bool { LayoutMode.homeHasSecondPane(mode, contentWidth: contentWidth, isLandscape: w > h) }
    }

    static let profiles: [Profile] = [
        Profile(name: "iPhone 17 Pro", w: 402, h: 874, mode: .compact, safeTop: 62, safeBottom: 34),
        Profile(name: "iPhone 17 Pro Max", w: 440, h: 956, mode: .compact, safeTop: 62, safeBottom: 34),
        Profile(name: "iPhone SE", w: 375, h: 667, mode: .compact, safeTop: 20),
        Profile(name: "folded Duo", w: 466, h: 1020, mode: .compact, trailingInset: 100, safeTop: 0, safeTrailing: 100, safeBottom: 20, verticalBar: true),
        Profile(name: "Duo portrait", w: 669, h: 951, mode: .rail, safeTop: 54, safeBottom: 21),
        // the unfolded Duo in landscape: the system's vertical bar at the right (no rail), a two-pane Home in the 851 pt left of it
        Profile(name: "Duo landscape, vertical bar, two panes", w: 951, h: 669, mode: .rail, trailingInset: 100, safeTrailing: 100, safeBottom: 21, verticalBar: true),
        // and with a safe area at its left too: one column
        Profile(name: "Duo landscape, vertical bar, one column", w: 951, h: 669, mode: .rail, trailingInset: 100, safeLeading: 40, safeTrailing: 100, safeBottom: 21, verticalBar: true),
        Profile(name: "iPad mini portrait", w: 744, h: 1133, mode: .rail, safeTop: 24, safeBottom: 20),
        Profile(name: "iPad mini landscape", w: 1133, h: 744, mode: .wide, safeTop: 24, safeBottom: 20),
        Profile(name: "iPad 11 portrait", w: 834, h: 1194, mode: .rail, safeTop: 24, safeBottom: 20),
        Profile(name: "iPad 11 landscape", w: 1194, h: 834, mode: .wide, safeTop: 24, safeBottom: 20),
        Profile(name: "iPad 13 portrait", w: 1024, h: 1366, mode: .rail, safeTop: 24, safeBottom: 20),
        Profile(name: "iPad 13 landscape", w: 1376, h: 1032, mode: .wide, safeTop: 24, safeBottom: 20),
    ]

    /// Where the dome is at its highest on that screen (the ring box as high as the layout ever puts it): its arc's centre and the outer
    /// edge of its track (160 u).
    func dome(_ p: Profile) -> (center: CGPoint, outer: Double) {
        let headerBottom = p.safeTop + p.headerTop + 40
        let side: Double, cx: Double, top: Double
        switch p.mode {
        case .compact:
            let col = p.w - p.trailingInset
            side = RingMetrics.side(mode: .compact, columnWidth: col, availableHeight: .infinity); cx = col / 2; top = headerBottom + 6
        default:
            let left = p.safeLeading + p.railWidth
            if p.twoPane {
                let leftWidth = p.contentWidth - LayoutMode.secondaryPaneWidth - 3 * 28
                side = RingMetrics.side(mode: .wide, columnWidth: leftWidth, availableHeight: WideRingFit.availableHeight(sizeHeight: p.h - p.safeTop - p.safeBottom, hasZoneBar: false))
                cx = left + 28 + leftWidth / 2; top = headerBottom + 14 + 14
            } else {
                let visible = p.h - p.safeBottom - headerBottom
                let widthSide = RingMetrics.side(mode: .rail, columnWidth: p.contentWidth - 56, availableHeight: .infinity)
                side = RailColumnFit.side(widthSide: widthSide, visible: visible, statusHeight: 230)
                cx = left + p.contentWidth / 2
                top = headerBottom + (RailColumnFit.centresHero(visible: visible) ? RailColumnFit.topPadding + min(RailColumnFit.compactTopGap, 12) : RailColumnFit.tallTopPadding)
            }
        }
        let u = side / 360
        return (CGPoint(x: cx, y: top + 180 * u), 160 * u)
    }

    /// Every screen, every scene: the visible sun or moon is in the open sky at the upper right: beside the rail, under the status bar, clear
    /// of the baby's chip, left of the folded Duo's strip and of a second pane, above the buttons, and outside the dome.
    func testTheOrbsSitInTheOpenSkyOnEveryScreenInEveryScene() {
        var cases = 0
        for p in Self.profiles {
            let frame = AmbientSkyFrame.of(p.metrics)
            XCTAssertEqual(frame.twoPane, p.twoPane, p.name)
            XCTAssertEqual(frame.bucket, p.mode == .compact ? .compact : (p.twoPane ? .wide : .rail), p.name)
            let dome = dome(p)
            for st in AmbientState.allCases {
                cases += 1
                let tag = "\(p.name), \(st)"
                let scene = st.scene
                let day = scene.sunAlpha > scene.moonAlpha
                let c = day ? AmbientOrbPlacement.sun(scene, p.metrics) : AmbientOrbPlacement.moon(scene, p.metrics)
                let r = day ? AmbientOrbPlacement.sunRadius : AmbientOrbPlacement.moonRadius
                if p.showsLeftRail { XCTAssertGreaterThanOrEqual(c.x - r, frame.skyLeft + 8, "\(tag): right of the rail") }
                XCTAssertGreaterThanOrEqual(c.y, p.safeTop + 44, "\(tag): under the status bar")
                XCTAssertLessThanOrEqual(c.x + r, p.w - p.trailingInset, "\(tag): left of the strip")
                XCTAssertLessThanOrEqual(c.x + r, frame.skyRight, "\(tag): left of the second pane")
                XCTAssertGreaterThan(c.x, frame.skyLeft + 0.5 * frame.skyWidth, "\(tag): the right half of the sky")
                XCTAssertLessThan(c.y, 0.35 * p.h, "\(tag): the upper sky")
                if !frame.twoPane { XCTAssertLessThanOrEqual(c.y + r, p.h - p.safeBottom - 240, "\(tag): above the buttons") }
                // the chip: the content's top left, up to 200 pt wide
                let contentLeft = p.safeLeading + p.railWidth + EdgeMargins.side(p.mode)
                let chip = CGRect(x: contentLeft, y: p.safeTop + p.headerTop, width: 200, height: 40)
                XCTAssertFalse(chip.intersects(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), "\(tag): clear of the chip")
                let d = hypot(c.x - dome.center.x, c.y - dome.center.y)
                XCTAssertGreaterThanOrEqual(d, dome.outer + 15, "\(tag): outside the dome (\(d) from its centre, track to \(dome.outer))")
            }
        }
        XCTAssertEqual(cases, 52)
    }

    /// LUL-2 review (Clement): on iPad mini portrait the nap sun's disc touched the ring track's outer edge at the upper right. Beside the
    /// rail, the whole disc (not just its centre) now clears the track with room to spare, on every rail screen.
    func testTheRailNapSunDiscClearsTheRingTrack() {
        for p in Self.profiles where AmbientSkyFrame.of(p.metrics).bucket == .rail {
            let sun = AmbientOrbPlacement.sun(AmbientState.dayNap.scene, p.metrics)
            let dome = dome(p)
            let gap = hypot(sun.x - dome.center.x, sun.y - dome.center.y) - AmbientOrbPlacement.sunRadius - dome.outer
            XCTAssertGreaterThanOrEqual(gap, 8, "\(p.name): the sun's disc clears the ring track (gap \(gap) pt)")
        }
    }

    /// TF31: on the unfolded Duo in landscape the nap's sun sat low on the left, behind the + and the Stirring button.
    func testTheDuoNapSunIsNeverLowOnTheLeft() {
        for p in Self.profiles where p.w == 951 && p.h == 669 {
            let sun = AmbientOrbPlacement.sun(AmbientState.dayNap.scene, p.metrics)
            let frame = AmbientSkyFrame.of(p.metrics)
            XCTAssertGreaterThan(sun.x, frame.skyLeft + 0.75 * frame.skyWidth, "\(p.name): far right in the open sky")
            XCTAssertGreaterThan(sun.x, dome(p).center.x + 120, "\(p.name): right of the dome's centre")
            XCTAssertLessThan(sun.y, 220, p.name)
            if !p.verticalBar { XCTAssertGreaterThan(sun.x, 450, p.name) }
            XCTAssertLessThanOrEqual(sun.x + AmbientOrbPlacement.sunRadius, p.w - p.trailingInset, "\(p.name): left of the vertical bar")
        }
        // a Duo-size window beside the rail (the simulator's stand-in, no vertical bar): two panes, the sun right of the middle
        let rail = Profile(name: "Duo-size window beside the rail", w: 951, h: 669, mode: .rail, safeTop: 24, safeBottom: 21)
        let railSun = AmbientOrbPlacement.sun(AmbientState.dayNap.scene, rail.metrics)
        XCTAssertTrue(AmbientSkyFrame.of(rail.metrics).twoPane)
        XCTAssertGreaterThan(railSun.x, 450); XCTAssertLessThan(railSun.y, 220)
        XCTAssertGreaterThanOrEqual(hypot(railSun.x - dome(rail).center.x, railSun.y - dome(rail).center.y), dome(rail).outer + 15)
        // with no environment at all (a bare window of the Duo's size) too
        let bare = AmbientOrbPlacement.sun(AmbientState.dayNap.scene, AmbientSkyMetrics(size: CGSize(width: 951, height: 669)))
        XCTAssertGreaterThan(bare.x, 450); XCTAssertLessThan(bare.y, 220)
    }

    /// A change of scene glides the orbs through the upper right, never across the dome, the chip, the + or Stirring.
    func testAChangeGlidesThroughTheUpperRightSky() {
        for p in Self.profiles {
            let frame = AmbientSkyFrame.of(p.metrics)
            for (a, b) in [(AmbientState.dayAwake, AmbientState.dayNap), (.dayNap, .nightAsleep), (.nightAsleep, .nightWaking), (.nightWaking, .dayAwake)] {
                let mid = a.scene.mix(b.scene, 0.5)
                for c in [AmbientOrbPlacement.sun(mid, p.metrics), AmbientOrbPlacement.moon(mid, p.metrics)] {
                    XCTAssertGreaterThan(c.x, frame.skyLeft + 0.5 * frame.skyWidth, "\(p.name), \(a) to \(b)")
                    XCTAssertLessThan(c.y, 0.55 * p.h, "\(p.name), \(a) to \(b)")
                }
            }
        }
    }

    /// The anchors as specified, and the parked orbs (the sun at night, the moon by day) off the upper right.
    func testTheAnchors() {
        let nap = AmbientState.dayNap.scene.sun
        XCTAssertEqual(nap.compact, AmbientOrbAnchor(fx: 0.90, fy: 0.240, maxDy: 148))
        XCTAssertEqual(nap.rail.fx, 0.90); XCTAssertEqual(nap.rail.fy, 0.18)
        XCTAssertEqual(nap.wide.fx, 0.88); XCTAssertEqual(nap.wide.fy, 0.220)
        XCTAssertEqual(AmbientState.dayAwake.scene.sun.compact, AmbientOrbAnchor(fx: 0.80, fy: 0.135, maxDy: 68))
        XCTAssertEqual(AmbientState.nightAsleep.scene.moon.rail.fx, 0.86); XCTAssertEqual(AmbientState.nightWaking.scene.moon.wide.fy, 0.120)
        XCTAssertEqual(AmbientState.nightAsleep.scene.sun, AmbientOrbPlacement.parkedSun)
        XCTAssertEqual(AmbientState.dayAwake.scene.moon, AmbientOrbPlacement.parkedMoon)
        XCTAssertEqual(AmbientOrbPlacement.parkedSun.rail.fx, 1.06); XCTAssertEqual(AmbientOrbPlacement.parkedSun.rail.fy, 0.42)
        XCTAssertEqual(AmbientOrbPlacement.parkedMoon.wide.fx, 0.84); XCTAssertEqual(AmbientOrbPlacement.parkedMoon.wide.fy, -0.14)
        // the sky beside the rail and left of a second pane
        let duo = AmbientSkyFrame.of(AmbientSkyMetrics(size: CGSize(width: 951, height: 669), layoutMode: .rail, contentWidth: 853, safeTop: 24))
        XCTAssertEqual(duo.bucket, .wide); XCTAssertEqual(duo.skyLeft, 98); XCTAssertEqual(duo.skyRight, 951 - 340 - 28)
        let phone = AmbientSkyFrame.of(AmbientSkyMetrics(size: CGSize(width: 402, height: 874)))
        XCTAssertEqual(phone.bucket, .compact); XCTAssertEqual(phone.skyLeft, 0); XCTAssertEqual(phone.skyRight, 402)
        // the unfolded Duo in landscape with the system's vertical bar: no rail at the left, the bar's strip off the right of the sky
        let bar = AmbientSkyFrame.of(AmbientSkyMetrics(size: CGSize(width: 951, height: 669), layoutMode: .rail, contentWidth: 851, trailingInset: 100, verticalBarInUse: true))
        XCTAssertEqual(bar.bucket, .wide); XCTAssertEqual(bar.skyLeft, 0); XCTAssertEqual(bar.skyRight, 951 - 100 - 340 - 28)
        let barOneColumn = AmbientSkyFrame.of(AmbientSkyMetrics(size: CGSize(width: 951, height: 669), layoutMode: .rail, contentWidth: 811, trailingInset: 100, verticalBarInUse: true))
        XCTAssertEqual(barOneColumn.bucket, .rail); XCTAssertEqual(barOneColumn.skyRight, 951 - 100)
    }

    /// PR review: the parked orbs (the sun at night, the moon by day) stay off screen, past the right edge and above the top, rather than
    /// being clamped back near the ring; a change still glides through the upper right, and every visible orb is where it was.
    func testParkedOrbsStayOffScreen() {
        for p in Self.profiles {
            let frame = AmbientSkyFrame.of(p.metrics)
            for st in [AmbientState.nightAsleep, .nightWaking] {
                let sun = AmbientOrbPlacement.sun(st.scene, p.metrics)
                XCTAssertGreaterThan(sun.x, frame.skyRight, "\(p.name), \(st): the parked sun is past the right edge of the sky")
            }
            for st in [AmbientState.dayAwake, .dayNap] {
                let moon = AmbientOrbPlacement.moon(st.scene, p.metrics)
                XCTAssertLessThan(moon.y, 0, "\(p.name), \(st): the parked moon is above the top edge")
            }
            // the clamps ease out as an anchor leaves the sky: continuous across the edge (no jump mid-change)
            let edge = AmbientOrbAnchors(compact: .init(fx: 1.0, fy: 0.3, maxDy: 300), rail: .init(fx: 1.0, fy: 0.3), wide: .init(fx: 1.0, fy: 0.3))
            let past = AmbientOrbAnchors(compact: .init(fx: 1.001, fy: 0.3, maxDy: 300), rail: .init(fx: 1.001, fy: 0.3), wide: .init(fx: 1.001, fy: 0.3))
            let a = AmbientOrbPlacement.point(edge, radius: AmbientOrbPlacement.sunRadius, metrics: p.metrics)
            let b = AmbientOrbPlacement.point(past, radius: AmbientOrbPlacement.sunRadius, metrics: p.metrics)
            XCTAssertLessThan(abs(a.x - b.x), 2, "\(p.name): no jump at the edge")
            let top = AmbientOrbAnchors(compact: .init(fx: 0.8, fy: 0, maxDy: 44), rail: .init(fx: 0.8, fy: 0), wide: .init(fx: 0.8, fy: 0))
            let above = AmbientOrbAnchors(compact: .init(fx: 0.8, fy: -0.001, maxDy: 44), rail: .init(fx: 0.8, fy: -0.001), wide: .init(fx: 0.8, fy: -0.001))
            XCTAssertLessThan(abs(AmbientOrbPlacement.point(top, radius: 24, metrics: p.metrics).y - AmbientOrbPlacement.point(above, radius: 24, metrics: p.metrics).y), 2,
                              "\(p.name): no jump at the top")
        }
    }
}
