import SwiftUI

// MARK: Ambient backdrops (flat style)
//
// The sky behind Home, one of four scenes: day awake, a nap, night asleep and a night waking. Flat shapes (clouds with a flat base and
// a lighter top tone, a sun with rays, a crescent moon with craters, dots and 4-point stars); only the sun and the moon keep a soft glow.
// Everything moves on a 24 s loop of sines whose periods divide it, so the loop has no seam. A state change moves every number at once
// with an exponential ease-out (τ 0.42 s: most of it within a second, settled by about 4 s). See the note "Ambient backdrops and state
// transitions" and its viewer, whose drawing this ports.

/// A colour as the viewer's numbers (0 to 255), so scenes can be mixed.
struct AmbientRGB: Equatable {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    func mix(_ o: AmbientRGB, _ e: Double) -> AmbientRGB { AmbientRGB(r + (o.r - r) * e, g + (o.g - g) * e, b + (o.b - b) * e) }
    func color(_ a: Double = 1) -> Color { Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a) }
}

/// One scene's numbers: the sky's two colours, the sun, the moon, the clouds, how many stars show, the low warm glow. The sun and the
/// moon are placed in the open sky of the screen they are drawn on (`AmbientOrbPlacement`); the clouds and the stars in the layout's
/// design space (the phone's 402 × 874, the iPad's 1194 × 834 landscape).
struct AmbientScene: Equatable {
    var top: AmbientRGB, bottom: AmbientRGB
    var sun: AmbientOrbAnchors, sunAlpha: Double, sunGlow: Double, sunColor: AmbientRGB, sunHighlight: AmbientRGB, rays: Double
    var moon: AmbientOrbAnchors, moonAlpha: Double, moonColor: AmbientRGB, moonGlow: Double
    var cloudAlpha: Double, cloudDy: Double, cloudColor: AmbientRGB, cloudTop: AmbientRGB
    /// 0 to 1: the share of the stars that show.
    var stars: Double
    var warm: Double
    /// 0 to 1: the near (largest) cloud layer; none by day.
    var near: Double
    /// The clouds' sway (by day about a third slower).
    var sway: Double

    /// Every number from `self` toward `o` by `e` (0 to 1).
    func mix(_ o: AmbientScene, _ e: Double) -> AmbientScene {
        func m(_ a: Double, _ b: Double) -> Double { a + (b - a) * e }
        var r = self
        r.top = top.mix(o.top, e); r.bottom = bottom.mix(o.bottom, e)
        r.sun = sun.mix(o.sun, e); r.sunAlpha = m(sunAlpha, o.sunAlpha); r.sunGlow = m(sunGlow, o.sunGlow)
        r.sunColor = sunColor.mix(o.sunColor, e); r.sunHighlight = sunHighlight.mix(o.sunHighlight, e); r.rays = m(rays, o.rays)
        r.moon = moon.mix(o.moon, e); r.moonAlpha = m(moonAlpha, o.moonAlpha)
        r.moonColor = moonColor.mix(o.moonColor, e); r.moonGlow = m(moonGlow, o.moonGlow)
        r.cloudAlpha = m(cloudAlpha, o.cloudAlpha); r.cloudDy = m(cloudDy, o.cloudDy)
        r.cloudColor = cloudColor.mix(o.cloudColor, e); r.cloudTop = cloudTop.mix(o.cloudTop, e)
        r.stars = m(stars, o.stars); r.warm = m(warm, o.warm); r.near = m(near, o.near); r.sway = m(sway, o.sway)
        return r
    }
}

/// Which scene Home shows: by day awake or a nap, at night asleep or a night waking (a night feed is a waking too).
enum AmbientState: String, CaseIterable, Equatable {
    case dayAwake, dayNap, nightAsleep, nightWaking

    static func of(_ h: HomeModel) -> AmbientState {
        switch (h.isNight, h.phase) {
        case (false, .awake): .dayAwake
        case (false, .asleep): .dayNap
        case (true, .asleep): .nightAsleep
        case (true, .awake): .nightWaking
        }
    }

    var scene: AmbientScene {
        switch self {
        case .dayAwake:
            AmbientScene(top: .init(90, 59, 30), bottom: .init(28, 21, 16),
                         sun: .init(compact: .init(fx: 0.80, fy: 0.135, maxDy: 68), rail: .init(fx: 0.86, fy: 0.115), wide: .init(fx: 0.85, fy: 0.125)),
                         sunAlpha: 0.7, sunGlow: 0.30,
                         sunColor: .init(255, 196, 102), sunHighlight: .init(255, 222, 150), rays: 0.22,
                         moon: AmbientOrbPlacement.parkedMoon, moonAlpha: 0, moonColor: .init(226, 224, 250), moonGlow: 0.14,
                         cloudAlpha: 0.065, cloudDy: 0, cloudColor: .init(255, 236, 214), cloudTop: .init(255, 242, 226), stars: 0, warm: 0, near: 0, sway: 0.67)
        case .dayNap:
            AmbientScene(top: .init(34, 32, 95), bottom: .init(10, 11, 44),
                         sun: .init(compact: .init(fx: 0.90, fy: 0.240, maxDy: 148), rail: .init(fx: 0.90, fy: 0.18), wide: .init(fx: 0.88, fy: 0.220)),
                         sunAlpha: 0.3, sunGlow: 0.10,
                         sunColor: .init(232, 176, 140), sunHighlight: .init(244, 202, 170), rays: 0,
                         moon: AmbientOrbPlacement.parkedMoon, moonAlpha: 0, moonColor: .init(226, 224, 250), moonGlow: 0.14,
                         cloudAlpha: 0.05, cloudDy: 28, cloudColor: .init(196, 192, 240), cloudTop: .init(206, 202, 246), stars: 0.12, warm: 0, near: 0, sway: 0.67)
        case .nightAsleep:
            AmbientScene(top: .init(10, 10, 24), bottom: .init(5, 6, 14), sun: AmbientOrbPlacement.parkedSun, sunAlpha: 0, sunGlow: 0,
                         sunColor: .init(232, 176, 140), sunHighlight: .init(244, 202, 170), rays: 0,
                         moon: .init(compact: .init(fx: 0.79, fy: 0.150, maxDy: 78), rail: .init(fx: 0.86, fy: 0.120), wide: .init(fx: 0.85, fy: 0.130)),
                         moonAlpha: 0.95, moonColor: .init(226, 224, 250), moonGlow: 0.14,
                         cloudAlpha: 0.05, cloudDy: -36, cloudColor: .init(120, 120, 170), cloudTop: .init(150, 150, 196), stars: 1, warm: 0, near: 1, sway: 1)
        case .nightWaking:
            AmbientScene(top: .init(26, 20, 40), bottom: .init(11, 8, 18), sun: AmbientOrbPlacement.parkedSun, sunAlpha: 0, sunGlow: 0,
                         sunColor: .init(232, 176, 140), sunHighlight: .init(244, 202, 170), rays: 0,
                         moon: .init(compact: .init(fx: 0.79, fy: 0.140, maxDy: 70), rail: .init(fx: 0.85, fy: 0.112), wide: .init(fx: 0.84, fy: 0.120)),
                         moonAlpha: 0.9, moonColor: .init(246, 226, 184), moonGlow: 0.22,
                         cloudAlpha: 0.06, cloudDy: -26, cloudColor: .init(150, 126, 140), cloudTop: .init(178, 152, 160), stars: 0.42, warm: 0.08, near: 1, sway: 1)
        }
    }
}

/// How the backdrop moves.
enum AmbientMotion: Equatable {
    /// The loop runs at this many frames a second.
    case live(fps: Double)
    /// One still frame per scene; a change cross-fades.
    case still

    static let fps: Double = 15
    /// Read once: the body asks for the motion on every frame. Debug builds only: a release build never reads the screenshot switch.
    private static let screenshotMode: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["LULL_SCREENSHOT"] == "1"
        #else
        false
        #endif
    }()
    static let lowPowerFps: Double = 5

    /// Reduce Motion: still frames. Low Power Mode: 5 fps. Else 15 fps. App Store screenshots (`LULL_SCREENSHOT=1`): still frames, so
    /// every run draws the same sky.
    static func of(reduceMotion: Bool, lowPower: Bool, environment: [String: String]? = nil) -> AmbientMotion {
        if reduceMotion || (environment.map { $0["LULL_SCREENSHOT"] == "1" } ?? screenshotMode) { return .still }
        return .live(fps: lowPower ? lowPowerFps : fps)
    }
}

/// The timing of a change between scenes.
enum AmbientTiming {
    /// The ambient loop.
    static let loop: TimeInterval = 24
    /// The ease-out's time constant: about 94% of the change within 1.2 s.
    static let tau: TimeInterval = 0.42
    /// By then the change has settled (99.9%).
    static let settle: TimeInterval = 3
    /// Reduce Motion: a plain cross-fade, no movement.
    static let crossFade: TimeInterval = 0.4

    /// e = 1 − e^(−s / τ): fast in, a long ease-out.
    static func ease(_ s: TimeInterval) -> Double { s <= 0 ? 0 : 1 - exp(-s / tau) }
    static func fade(_ s: TimeInterval) -> Double { min(1, max(0, s / crossFade)) }
    /// The loop's phase (0 to 2π) at a time; frozen at 0 for a still frame.
    static func phase(_ t: Date, still: Bool) -> Double {
        still ? 0 : 2 * .pi * t.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: loop) / loop
    }
}

/// A change in progress: from what was on screen to a scene, since a time.
struct AmbientTransition: Equatable {
    var from: AmbientScene
    var to: AmbientState
    var since: Date

    /// What to draw at `t`: the moving scene, or (still) the old scene with the new one faded over it at `overlay`.
    func frame(at t: Date, motion: AmbientMotion) -> (base: AmbientScene, over: AmbientScene?, overlay: Double) {
        let s = t.timeIntervalSince(since)
        if motion == .still {
            let x = AmbientTiming.fade(s)
            return x >= 0.999 ? (to.scene, nil, 0) : (from, to.scene, x)
        }
        let e = AmbientTiming.ease(s)
        return (e >= 0.999 ? to.scene : from.mix(to.scene, e), nil, 0)
    }

    /// Whether frames are still needed for the change (a still backdrop stops drawing once it is done).
    func isRunning(at t: Date, motion: AmbientMotion) -> Bool {
        t.timeIntervalSince(since) < (motion == .still ? AmbientTiming.crossFade + 0.1 : AmbientTiming.settle)
    }
}

// MARK: The sun and the moon in the open sky (LUL-2)

/// Which of the screen's layouts the sun and the moon are placed for: the phone's (`compact`), one column beside the rail (`rail`: the
/// unfolded Duo in portrait or in landscape with side safe areas, the iPads in portrait), or the ring beside a second pane (`wide`).
enum AmbientOrbBucket: Equatable { case compact, rail, wide }

/// Where an orb sits, as fractions of the open sky: `fx` across it, `fy` down the screen; on the phone also at most `maxDy` under the
/// safe area's top (the folded Duo's 1020 pt is very tall).
struct AmbientOrbAnchor: Equatable {
    var fx: Double, fy: Double, maxDy: Double = .infinity
    func mix(_ o: AmbientOrbAnchor, _ e: Double) -> AmbientOrbAnchor {
        func m(_ a: Double, _ b: Double) -> Double { a.isInfinite || b.isInfinite ? (e < 0.5 ? a : b) : a + (b - a) * e }
        return AmbientOrbAnchor(fx: m(fx, o.fx), fy: m(fy, o.fy), maxDy: m(maxDy, o.maxDy))
    }
}

/// An orb's anchor in each layout.
struct AmbientOrbAnchors: Equatable {
    var compact: AmbientOrbAnchor, rail: AmbientOrbAnchor, wide: AmbientOrbAnchor
    subscript(_ b: AmbientOrbBucket) -> AmbientOrbAnchor {
        switch b { case .compact: compact; case .rail: rail; case .wide: wide }
    }
    func mix(_ o: AmbientOrbAnchors, _ e: Double) -> AmbientOrbAnchors {
        AmbientOrbAnchors(compact: compact.mix(o.compact, e), rail: rail.mix(o.rail, e), wide: wide.mix(o.wide, e))
    }
}

/// What the sky knows of the screen: its size, the layout, the content beside the rail (0: not measured), the folded Duo's strip, and
/// the window's safe area at the top and the left.
struct AmbientSkyMetrics: Equatable {
    var size: CGSize
    var layoutMode: LayoutMode
    var contentWidth: Double
    var trailingInset: Double
    var safeTop: Double
    var safeLeading: Double
    /// The system's vertical bar carries the navigation (the iPhone Duo folded, or unfolded in landscape): no rail at the left.
    var verticalBarInUse: Bool
    /// A screen with no app chrome (the sign-in landing, LUL-45): no rail and no second pane, the whole width is open sky.
    var chromeless: Bool
    init(size: CGSize, layoutMode: LayoutMode? = nil, contentWidth: Double = 0, trailingInset: Double = 0, safeTop: Double = 0, safeLeading: Double = 0,
         verticalBarInUse: Bool = false, chromeless: Bool = false) {
        self.size = size; self.layoutMode = layoutMode ?? LayoutMode.pick(size: size); self.contentWidth = contentWidth
        self.trailingInset = max(0, trailingInset); self.safeTop = max(0, safeTop); self.safeLeading = max(0, safeLeading)
        self.verticalBarInUse = verticalBarInUse
        self.chromeless = chromeless
    }
    /// The left rail shows (`LayoutMode.showsLeftRail`; the phone's dock is a phone-landscape fallback the sky treats like the bar).
    var showsLeftRail: Bool { !chromeless && LayoutMode.showsLeftRail(layoutMode, usesVerticalBar: verticalBarInUse, usesDock: false) }
}

/// The open sky: right of the rail, left of a second pane and of the vertical bar's strip.
struct AmbientSkyFrame: Equatable {
    var skyLeft: Double, skyRight: Double
    var bucket: AmbientOrbBucket
    var twoPane: Bool
    var skyWidth: Double { max(0, skyRight - skyLeft) }

    static func of(_ m: AmbientSkyMetrics) -> AmbientSkyFrame {
        let w = Double(m.size.width)
        let rail = NavRailMetrics.of(safeLeading: m.safeLeading, safeTop: m.safeTop, safeBottom: 0)
        let skyLeft = m.showsLeftRail ? max(m.safeLeading, rail.physicalRight) : 0
        let content = m.contentWidth > 0 ? m.contentWidth : w - m.safeLeading - m.trailingInset - (m.showsLeftRail ? rail.railWidth : 0)
        let twoPane = !m.chromeless && LayoutMode.homeHasSecondPane(m.layoutMode, contentWidth: content, isLandscape: m.size.width > m.size.height)
        let skyRight = w - m.trailingInset - (twoPane ? LayoutMode.secondaryPaneWidth + Double(EdgeMargins.side(m.layoutMode)) : 0)
        let bucket: AmbientOrbBucket = m.layoutMode == .compact ? .compact : (twoPane ? .wide : .rail)
        return AmbientSkyFrame(skyLeft: skyLeft, skyRight: max(skyLeft, skyRight), bucket: bucket, twoPane: twoPane)
    }
}

/// The sun and the moon in the open sky's upper right on every screen, where the rail, the +, the baby's chip, the buttons and a second
/// pane never are, and clear of the dome's shoulder.
enum AmbientOrbPlacement {
    static let sunRadius = 34.0, moonRadius = 24.0
    /// The sun at night, off the right edge; the moon by day, above the upper right. A change glides through the upper right.
    static let parkedSun = AmbientOrbAnchors(compact: .init(fx: 1.06, fy: 0.42, maxDy: 300), rail: .init(fx: 1.06, fy: 0.42), wide: .init(fx: 1.06, fy: 0.42))
    static let parkedMoon = AmbientOrbAnchors(compact: .init(fx: 0.84, fy: -0.14, maxDy: 44), rail: .init(fx: 0.84, fy: -0.14), wide: .init(fx: 0.84, fy: -0.14))

    static func point(_ anchors: AmbientOrbAnchors, radius r: Double, metrics m: AmbientSkyMetrics) -> CGPoint {
        let f = AmbientSkyFrame.of(m)
        let a = anchors[f.bucket]
        let margin = (m.trailingInset > 0 || f.twoPane) ? 10.0 : 6.0
        // in the sky the clamps hold; an anchor past the right edge (fx > 1) or above the top (fy < 0) is a parked orb, and the clamps ease
        // out toward it (fully gone at the parked sun's and moon's anchors), so it is off screen when parked and a change has no jump
        let rawX = f.skyLeft + a.fx * f.skyWidth, clampX = min(rawX, f.skyRight - r - margin)
        let x = clampX + (rawX - clampX) * easeOut(a.fx - 1, over: parkedSun.rail.fx - 1)
        let rawY = a.fy * Double(m.size.height), clampY = max(m.safeTop + 44, rawY)
        var y = clampY + (rawY - clampY) * easeOut(-a.fy, over: -parkedMoon.rail.fy)
        if f.bucket == .compact { y = min(y, m.safeTop + a.maxDy) }
        return CGPoint(x: x, y: y)
    }
    /// 0 inside the sky, rising to 1 at `over` past its edge.
    private static func easeOut(_ past: Double, over: Double) -> Double { over > 0 ? min(1, max(0, past / over)) : 0 }
    static func sun(_ p: AmbientScene, _ m: AmbientSkyMetrics) -> CGPoint { point(p.sun, radius: sunRadius, metrics: m) }
    static func moon(_ p: AmbientScene, _ m: AmbientSkyMetrics) -> CGPoint { point(p.moon, radius: moonRadius, metrics: m) }
}

// MARK: The sky's things

enum AmbientLayout: Equatable {
    case phone, padLandscape
    /// The iPad's landscape design (ring left, Today column right) for a wide screen; the phone's, scaled, for the rest.
    static func of(_ size: CGSize) -> AmbientLayout { size.width > size.height && size.width >= 900 ? .padLandscape : .phone }
    var design: CGSize { self == .phone ? CGSize(width: 402, height: 874) : CGSize(width: 1194, height: 834) }
}

struct AmbientStar: Equatable { var x: Double, y: Double, alpha: Double, size: Double, fourPoint: Bool, rate: Double, phase: Double }
struct AmbientCloud: Equatable { var shape: Int, x: Double, y: Double, scale: Double, depth: Int, phase: Double }

enum AmbientSky {
    /// About 1.5 times the viewer's stars (80 on the phone, 110 on the iPad), and every 16th a slightly larger 4-point star. None sits on
    /// the ring's centre text.
    static let phoneStarCount = 120, padStarCount = 165
    /// Every star is drawn at half its brightness, so the sky stays quiet behind the ring.
    static let starBrightness = 0.5

    static func stars(_ layout: AmbientLayout) -> [AmbientStar] {
        var seed: UInt64 = 7
        func rnd() -> Double { seed = (seed &* 1664525 &+ 1013904223) % 4294967296; return Double(seed) / 4294967296 }
        func star(_ x: Double, _ y: Double, big: Bool) -> AmbientStar {
            let a = 0.35 + rnd() * 0.55, s = 1 + rnd() * 2.2, four = rnd() < 0.28, k = 1 + floor(rnd() * 4), ph = rnd() * 2 * .pi
            // a larger star: 4-point, 3.2 to 4 pt across its arms, bright
            return big ? AmbientStar(x: x, y: y, alpha: max(a, 0.7), size: 3.2 + rnd() * 0.8, fourPoint: true, rate: k, phase: ph)
                       : AmbientStar(x: x, y: y, alpha: a, size: s, fourPoint: four, rate: k, phase: ph)
        }
        var out: [AmbientStar] = []
        switch layout {
        case .phone:
            // clear of the ring's centre text, as on the iPad
            while out.count < phoneStarCount {
                let x = rnd() * 402, y = 20 + rnd() * 580
                let s = star(x, y, big: out.count % 16 == 15)
                if hypot(x - 201, (y - 290) * 1.4) > 140 { out.append(s) }
            }
        case .padLandscape:
            // only left of the Today column, clear of an ellipse round the ring's centre text
            while out.count < padStarCount {
                let x = 100 + rnd() * 636, y = 15 + rnd() * 800
                let s = star(x, y, big: out.count % 16 == 15)
                if hypot(x - 427, (y - 376) * 1.3) > 215 { out.append(s) }
            }
        }
        return out
    }

    static func clouds(_ layout: AmbientLayout) -> [AmbientCloud] {
        switch layout {
        case .phone:
            [AmbientCloud(shape: 1, x: 40, y: 88, scale: 0.8, depth: 0, phase: 0), AmbientCloud(shape: 0, x: 250, y: 70, scale: 0.75, depth: 0, phase: 2.1),
             AmbientCloud(shape: 0, x: 150, y: 150, scale: 1.05, depth: 1, phase: 1.0), AmbientCloud(shape: 1, x: 300, y: 205, scale: 1.0, depth: 1, phase: 3.6),
             AmbientCloud(shape: 2, x: 10, y: 270, scale: 1.2, depth: 2, phase: 4.6), AmbientCloud(shape: 2, x: 250, y: 330, scale: 1.15, depth: 2, phase: 0.6)]
        case .padLandscape:
            [AmbientCloud(shape: 1, x: 300, y: 40, scale: 0.8, depth: 0, phase: 0), AmbientCloud(shape: 0, x: 540, y: 52, scale: 0.75, depth: 0, phase: 2.1),
             AmbientCloud(shape: 0, x: 140, y: 760, scale: 1.0, depth: 1, phase: 1.0), AmbientCloud(shape: 1, x: 470, y: 805, scale: 1.05, depth: 1, phase: 3.6),
             AmbientCloud(shape: 2, x: 280, y: 730, scale: 1.2, depth: 2, phase: 4.6), AmbientCloud(shape: 2, x: 560, y: 770, scale: 1.1, depth: 2, phase: 0.6)]
        }
    }

    /// Cloud silhouettes: lobes as (dx, dy, r) from the base-left corner; the base is flat at y = 0.
    static let shapes: [[(Double, Double, Double)]] = [
        [(18, -10, 14), (40, -22, 20), (66, -16, 16), (86, -8, 11)],
        [(14, -8, 11), (32, -18, 16), (52, -12, 12)],
        [(20, -12, 16), (48, -26, 24), (80, -20, 19), (104, -10, 12)],
    ]
    /// Far, mid and near: opacity and sway.
    static let depths: [(alpha: Double, sway: Double)] = [(0.55, 10), (0.8, 18), (1, 28)]
}

// MARK: Drawing

enum AmbientPainter {
    private static let phoneStars = AmbientSky.stars(.phone), padStars = AmbientSky.stars(.padLandscape)
    private static let phoneClouds = AmbientSky.clouds(.phone), padClouds = AmbientSky.clouds(.padLandscape)

    /// Draws a scene at the loop's phase `w`, filling `size`. The design space is scaled to the size (the iPad's landscape design on a
    /// wide screen, the phone's elsewhere); the shapes keep their size in points.
    /// The design space's scale for a canvas of `size` whose right `trailingInset` points are under a system strip (the folded iPhone Duo's
    /// vertical bar): the sun, the moon, the clouds and the stars are laid out in the width left of it.
    static func scale(size: CGSize, trailingInset: Double) -> (sx: Double, sy: Double) {
        let d = AmbientLayout.of(size).design
        return (max(0, size.width - max(0, trailingInset)) / d.width, size.height / d.height)
    }

    /// `sky`: where the screen's chrome is (the rail, a second pane, the folded Duo's strip, the status bar), so the sun and the moon sit
    /// in the open sky at its upper right; nil: a bare window of `size`.
    static func draw(_ ctx: inout GraphicsContext, size: CGSize, scene p: AmbientScene, phase w: Double, trailingInset: Double = 0, sky: AmbientSkyMetrics? = nil) {
        let layout = AmbientLayout.of(size)
        var m = sky ?? AmbientSkyMetrics(size: size, trailingInset: trailingInset)
        m.size = size; m.trailingInset = trailingInset
        let (sx, sy) = scale(size: size, trailingInset: trailingInset)
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
        let all = CGRect(origin: .zero, size: size)

        // the sky: top colour to the bottom one, reached at 62%
        ctx.fill(Path(all), with: .linearGradient(SwiftUI.Gradient(stops: [.init(color: p.top.color(), location: 0), .init(color: p.bottom.color(), location: 0.62),
                                                                   .init(color: p.bottom.color(), location: 1)]),
                                                  startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        if p.warm > 0.002 {
            let c = CGPoint(x: size.width / 2, y: size.height + 60)
            ctx.fill(Path(all), with: .radialGradient(SwiftUI.Gradient(colors: [AmbientRGB(255, 170, 90).color(p.warm), AmbientRGB(255, 170, 90).color(0)]),
                                                      center: c, startRadius: 0, endRadius: 520))
        }
        if p.stars > 0.002 {
            let stars = layout == .phone ? phoneStars : padStars
            let n = p.stars * Double(stars.count)
            for (i, s) in stars.enumerated() {
                let vis = min(1, max(0, n - Double(i)))
                if vis <= 0 { break }
                let tw = 0.55 + 0.45 * sin(w * s.rate + s.phase)
                let c = pt(s.x, s.y), color = Color(.sRGB, red: 240 / 255, green: 238 / 255, blue: 1, opacity: s.alpha * AmbientSky.starBrightness * tw * vis)
                if s.fourPoint { ctx.fill(star4(c, s.size * 1.9 * (0.8 + 0.2 * tw)), with: .color(color)) }
                else { let r = s.size * 0.45; ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(color)) }
            }
        }
        if p.sunAlpha > 0.002 { drawSun(&ctx, at: AmbientOrbPlacement.sun(p, m), scene: p, phase: w, all: all) }
        if p.moonAlpha > 0.002 { drawMoon(&ctx, at: AmbientOrbPlacement.moon(p, m), scene: p, phase: w) }
        if p.cloudAlpha > 0.002 {
            for cl in layout == .phone ? phoneClouds : padClouds { drawCloud(&ctx, cl, at: pt(cl.x, cl.y), scene: p, phase: w) }
        }
    }

    /// A 4-point star: four quadratic curves through its tips.
    static func star4(_ c: CGPoint, _ s: Double) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - s))
        p.addQuadCurve(to: CGPoint(x: c.x + s, y: c.y), control: CGPoint(x: c.x + s * 0.18, y: c.y - s * 0.18))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + s), control: CGPoint(x: c.x + s * 0.18, y: c.y + s * 0.18))
        p.addQuadCurve(to: CGPoint(x: c.x - s, y: c.y), control: CGPoint(x: c.x - s * 0.18, y: c.y + s * 0.18))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - s), control: CGPoint(x: c.x - s * 0.18, y: c.y - s * 0.18))
        p.closeSubpath()
        return p
    }

    private static func circle(_ c: CGPoint, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }

    private static func drawSun(_ ctx: inout GraphicsContext, at base: CGPoint, scene p: AmbientScene, phase w: Double, all: CGRect) {
        let c = CGPoint(x: base.x + 8 * sin(w), y: base.y + 5 * cos(w)), r = AmbientOrbPlacement.sunRadius
        let glow = 230 * (1 + 0.04 * sin(2 * w))
        ctx.fill(Path(all), with: .radialGradient(SwiftUI.Gradient(stops: [.init(color: p.sunColor.color(p.sunGlow), location: 0),
                                                                   .init(color: p.sunColor.color(p.sunGlow * 0.35), location: 0.4),
                                                                   .init(color: p.sunColor.color(0), location: 1)]),
                                                  center: c, startRadius: r * 0.9, endRadius: glow))
        // 12 flat rays, turning 30° a loop (12-fold, so the loop is seamless)
        if p.rays > 0.002 {
            var rays = Path()
            for i in 0..<12 {
                let a = w / 12 + Double(i + 1) * 2 * .pi / 12
                let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: a)
                var ray = Path()
                ray.move(to: CGPoint(x: -3, y: -r - 8)); ray.addLine(to: CGPoint(x: 3, y: -r - 8))
                ray.addLine(to: CGPoint(x: 1.5, y: -r - 22)); ray.addLine(to: CGPoint(x: -1.5, y: -r - 22)); ray.closeSubpath()
                rays.addPath(ray, transform: t)
            }
            ctx.fill(rays, with: .color(p.sunHighlight.color(p.rays * p.sunAlpha)))
        }
        ctx.drawLayer { l in
            l.opacity = p.sunAlpha
            l.fill(circle(c, r), with: .color(p.sunColor.color()))
            l.fill(circle(CGPoint(x: c.x - 7, y: c.y - 7), r * 0.62), with: .color(p.sunHighlight.color()))
        }
    }

    private static func drawMoon(_ ctx: inout GraphicsContext, at base: CGPoint, scene p: AmbientScene, phase w: Double) {
        let c = CGPoint(x: base.x + 3 * sin(w), y: base.y + 2 * cos(w)), r = AmbientOrbPlacement.moonRadius
        let glow = 110 * (1 + 0.06 * sin(w))
        ctx.fill(circle(c, glow), with: .radialGradient(SwiftUI.Gradient(colors: [p.moonColor.color(p.moonGlow * p.moonAlpha), p.moonColor.color(0)]),
                                                        center: c, startRadius: r * 0.8, endRadius: glow))
        // a crisp crescent: the disc less an offset disc, with craters and a highlight inside it
        let crescent = circle(c, r).subtracting(circle(CGPoint(x: c.x + 12, y: c.y - 8), r * 0.88))
        ctx.drawLayer { l in
            l.opacity = p.moonAlpha
            l.fill(crescent, with: .color(p.moonColor.color()))
            l.clip(to: crescent)
            for (dx, dy, cr) in [(-8.0, -6.0, 5.0), (-12, 8, 3.5), (-1, 12, 2.6), (-15, -1, 2.2)] {
                l.fill(circle(CGPoint(x: c.x + dx, y: c.y + dy), cr), with: .color(.black.opacity(0.10)))
            }
            var hi = Path()
            let hc = CGPoint(x: c.x - 7, y: c.y - 8)
            hi.move(to: hc)
            hi.addArc(center: hc, radius: r * 0.55, startAngle: .radians(.pi), endAngle: .radians(1.5 * .pi), clockwise: false)
            hi.closeSubpath()
            l.fill(hi, with: .color(.white.opacity(0.18)))
        }
    }

    private static func cloudPath(_ lobes: [(Double, Double, Double)]) -> Path {
        var p = Path()
        for (x, y, r) in lobes { p.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
        let minX = lobes[0].0 - lobes[0].2 * 0.75, maxX = lobes[lobes.count - 1].0 + lobes[lobes.count - 1].2 * 0.75
        p.addRoundedRect(in: CGRect(x: minX, y: -12, width: maxX - minX, height: 12), cornerSize: CGSize(width: 6, height: 6))
        return p
    }

    private static func drawCloud(_ ctx: inout GraphicsContext, _ cl: AmbientCloud, at base: CGPoint, scene p: AmbientScene, phase w: Double) {
        let depth = AmbientSky.depths[cl.depth]
        let alpha = p.cloudAlpha * depth.alpha * (cl.depth == 2 ? p.near : 1)
        guard alpha > 0.002 else { return }
        let x = base.x + depth.sway * p.sway * sin(w + cl.phase), y = base.y + p.cloudDy + 2 * sin(2 * w + cl.phase)
        let lobes = AmbientSky.shapes[cl.shape], shape = cloudPath(lobes)
        ctx.drawLayer { l in
            l.opacity = alpha
            l.translateBy(x: x, y: y); l.scaleBy(x: cl.scale, y: cl.scale)
            l.clip(to: Path(CGRect(x: -40, y: -80, width: 200, height: 80)))   // the flat base: nothing below y = 0
            l.fill(shape, with: .color(p.cloudColor.color()))
            // the lighter top tone: the same silhouette moved up, inside the cloud, leaving a darker band along the base
            l.clip(to: shape)
            l.fill(shape.offsetBy(dx: -3, dy: -6), with: .color(p.cloudTop.color()))
        }
    }
}

// MARK: The view

extension EnvironmentValues {
    /// The sky is drawn behind a screen with no rail and no second pane (the sign-in landing): `AmbientSkyMetrics.chromeless`.
    @Entry var ambientChromeless = false
}

/// Home's sky, behind everything on Home: one Canvas in a TimelineView, 15 frames a second (5 in Low Power Mode), paused when the app is
/// not active. Reduce Motion: a still frame per scene, a 0.4 s cross-fade between them. Home's only backdrop. Decorative: hidden from
/// VoiceOver and never takes a touch.
struct AmbientBackdrop: View {
    let state: AmbientState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var transition: AmbientTransition?
    /// A change is still drawing (a still backdrop runs its clock only then).
    @State private var changing = false
    /// The trailing safe area (the folded Duo's vertical bar), measured by an invisible view that respects it; the sky itself runs under it.
    @State private var trailingInset = 0.0
    /// Set when the system's vertical bar is in use (the folded Duo); only then does the sky make room for the trailing safe area.
    @Environment(\.verticalBarInUse) private var verticalBarInUse
    /// Where the chrome is, so the sun and the moon sit in the open sky (`AmbientOrbPlacement`).
    @Environment(\.layoutMode) private var layoutMode
    @Environment(\.contentWidth) private var contentWidth
    @Environment(\.windowSafeInsets) private var windowSafeInsets
    @Environment(\.ambientChromeless) private var chromeless
    private func skyMetrics(_ size: CGSize) -> AmbientSkyMetrics {
        AmbientSkyMetrics(size: size, layoutMode: layoutMode, contentWidth: contentWidth, trailingInset: stripInset,
                          safeTop: Double(windowSafeInsets.top), safeLeading: Double(windowSafeInsets.leading), verticalBarInUse: verticalBarInUse, chromeless: chromeless)
    }
    private var stripInset: Double { Self.stripInset(trailingSafeInset: trailingInset, verticalBar: verticalBarInUse) }
    /// The width of the strip the sky keeps clear of: the trailing safe inset, but only for the vertical bar (a notch in landscape leaves the sky as it was).
    static func stripInset(trailingSafeInset: Double, verticalBar: Bool) -> Double { verticalBar ? max(0, trailingSafeInset) : 0 }

    private var motion: AmbientMotion { AmbientMotion.of(reduceMotion: reduceMotion, lowPower: lowPower) }
    private var paused: Bool { scenePhase != .active || (motion == .still && !changing) }
    private var interval: Double { if case .live(let fps) = motion { 1 / fps } else { 1 / AmbientMotion.fps } }

    /// The frame at `t`: the scene (moving, or mid-change), and with a still backdrop the new scene faded over the old.
    private func canvas(at t: Date) -> some View {
        let f: (base: AmbientScene, over: AmbientScene?, overlay: Double) = transition?.frame(at: t, motion: motion) ?? (state.scene, nil, 0)
        let w = AmbientTiming.phase(t, still: motion == .still)
        return Canvas { ctx, size in
            let sky = skyMetrics(size)
            AmbientPainter.draw(&ctx, size: size, scene: f.base, phase: w, trailingInset: stripInset, sky: sky)
            if let over = f.over {
                ctx.drawLayer { l in l.opacity = f.overlay; AmbientPainter.draw(&l, size: size, scene: over, phase: w, trailingInset: stripInset, sky: sky) }
            }
        }
    }

    /// UI tests only (debug builds, LULL_BACKDROP_PROBE=1): an invisible label that says which scene is drawn and how it moves, since the
    /// backdrop itself is hidden from accessibility.
    private static let probe: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["LULL_BACKDROP_PROBE"] == "1"
        #else
        false
        #endif
    }()
    private var motionWords: String { if case .live(let fps) = motion { "live \(Int(fps)) fps" } else { "still" } }

    var body: some View {
        ZStack {
            sky
            Color.clear.onGeometryChange(for: Double.self) { Double($0.safeAreaInsets.trailing) } action: { trailingInset = $0 }
                .allowsHitTesting(false).accessibilityHidden(true)
            if Self.probe {
                Text("\(state.rawValue), \(motionWords)\(paused ? ", paused" : "")").font(.system(size: 1)).opacity(0.01)
                    .allowsHitTesting(false).accessibilityIdentifier("ambientBackdrop.probe")
            }
        }
    }

    private var sky: some View {
        TimelineView(.animation(minimumInterval: interval, paused: paused)) { tl in
            canvas(at: tl.date)
        }
        .drawingGroup()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)   // decorative: nothing of the sky is in the accessibility tree
        .onChange(of: state) { old, new in
            let now = Date()
            // from what is on screen now, so a change during a change does not jump
            let shown = transition.map { tr -> AmbientScene in let f = tr.frame(at: now, motion: motion); return f.over.map { f.base.mix($0, f.overlay) } ?? f.base }
                ?? old.scene
            transition = AmbientTransition(from: shown, to: new, since: now)
            changing = true
            let span = motion == .still ? AmbientTiming.crossFade + 0.1 : AmbientTiming.settle
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(span))
                if let tr = transition, !tr.isRunning(at: Date(), motion: motion) { changing = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}
