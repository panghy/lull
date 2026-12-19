import SwiftUI

/// How the horizon moves: the water's 6.5 s loop, 24 fps live and 5 in Low Power, and a still frame for Reduce Motion, screenshots and tests.
enum HorizonWaveMotion {
    static let period: TimeInterval = HorizonPerspectiveWater.period
    /// The still frame's phase: five evenly staggered crests.
    static let stillPhase: Double = 2 * .pi * HorizonPerspectiveWater.stillProgress
    static let liveFps: Double = 24
    static let lowPowerFps: Double = 5

    static func minimumInterval(lowPower: Bool) -> TimeInterval { 1 / (lowPower ? lowPowerFps : liveFps) }

    static func isStill(reduceMotion: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        reduceMotion
            || environment["LULL_SCREENSHOT"] == "1"
            || environment["LULL_STILL_WAVE"] == "1"
            || environment["XCTestConfigurationFilePath"] != nil
    }

    static func phase(at now: Date, since start: Date, still: Bool) -> Double {
        guard !still else { return stillPhase }
        let t = now.timeIntervalSince(start).truncatingRemainder(dividingBy: period)
        let norm = (t < 0 ? t + period : t) / period
        return 2 * .pi * norm
    }
}

/// Day ↔ Night at the horizon: the outgoing dawn and moon sink under the wave, then the incoming ones rise. Under Reduce Motion a plain
/// cross-fade with no travel.
struct HorizonTransition: Equatable {
    var fromNight: Bool
    var toNight: Bool
    var since: Date

    static let liveDuration: TimeInterval = 1.2
    static let reduceMotionDuration: TimeInterval = 0.4
    /// Far enough to put the 9.5 u half sun and the 7.5 u moon under the wave.
    static let maxTravelUnits: CGFloat = 20.0

    struct Phase: Equatable {
        var outgoingOffsetY: CGFloat
        var outgoingOpacity: Double
        var incomingOffsetY: CGFloat
        var incomingOpacity: Double
        var isComplete: Bool
    }

    typealias Kinds = (left: DayRingModel.Anchor.Kind, right: DayRingModel.Anchor.Kind)
    /// By day dawn is on the left and dusk on the right; by night the bedtime moon is on the left and the coming dawn on the right.
    static func kinds(night: Bool) -> Kinds { night ? (.sunset, .sun) : (.sun, .sunset) }
    var outgoing: Kinds { Self.kinds(night: fromNight) }
    var incoming: Kinds { Self.kinds(night: toNight) }

    static func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? reduceMotionDuration : liveDuration
    }

    func phase(at now: Date, reduceMotion: Bool) -> Phase {
        let dur = Self.duration(reduceMotion: reduceMotion)
        let t = min(1, max(0, now.timeIntervalSince(since) / dur))
        if reduceMotion {
            return Phase(outgoingOffsetY: 0, outgoingOpacity: 1 - t, incomingOffsetY: 0, incomingOpacity: t, isComplete: t >= 1)
        }
        // staggered (0...0.52 sink, 0.42...1 rise) so the two bodies are never both above the water
        let outU = min(1, max(0, t / 0.52))
        let outEase = pow(outU, 2.2)
        let inV = min(1, max(0, (t - 0.42) / 0.58))
        let inEase = 1 - pow(1 - inV, 3)
        return Phase(outgoingOffsetY: Self.maxTravelUnits * CGFloat(outEase), outgoingOpacity: 1 - outEase,
                     incomingOffsetY: Self.maxTravelUnits * CGFloat(1 - inEase), incomingOpacity: inEase, isComplete: t >= 1)
    }
}

/// The dawn's rays: seven tapered gradient wedges fanning across the upper half of the sunrise crest, alternating long (primary) and short,
/// 15° clear of the waterline on both sides. Calmer and shorter by night (the coming dawn at 3 a.m.), trimmed under Reduce Transparency.
enum HorizonSunRays {
    enum Variant { case day, night, light }

    /// SwiftUI angles (270° is straight up).
    static let anglesDegrees: [Double] = [195, 220, 245, 270, 295, 320, 345]

    /// The odd rays (220°, 270°, 320°) are the long ones.
    static func isPrimary(index: Int) -> Bool { index % 2 == 1 }
    /// Where each ray starts: 2 u clear of the 9.5 u half sun.
    static func innerRadius(u: CGFloat) -> CGFloat { 11.5 * u }
    static func outerRadius(index: Int, night: Bool, reduceTransparency: Bool, u: CGFloat) -> CGFloat {
        let base: CGFloat = isPrimary(index: index) ? (night ? 18.0 : 21.5) : (night ? 15.0 : 17.5)
        return (base - (reduceTransparency ? 2.0 : 0)) * u
    }
    static func baseHalfWidth(u: CGFloat, increasedContrast: Bool) -> CGFloat { (increasedContrast ? 1.15 : 0.95) * u }
    static func tipHalfWidth(u: CGFloat) -> CGFloat { 0.22 * u }
    /// The ray's brightest alpha (at its base, before the glow and body opacity), a little stronger with Increase Contrast.
    static func peakAlpha(_ v: Variant, increasedContrast: Bool) -> Double {
        let a: Double = switch v { case .day: 0.42; case .night: 0.22; case .light: 0.36 }
        return min(0.68, a + (increasedContrast ? 0.14 : 0))
    }

    /// Ray `index` around the sun's centre: a tapered wedge from the inner to the outer radius, with both ends for its gradient.
    static func ray(index: Int, center c: CGPoint, night: Bool, reduceTransparency: Bool, increasedContrast: Bool, u: CGFloat)
        -> (path: Path, inner: CGPoint, outer: CGPoint) {
        let a = anglesDegrees[index] * .pi / 180
        let d = CGPoint(x: CGFloat(cos(a)), y: CGFloat(sin(a))), n = CGPoint(x: -d.y, y: d.x)
        let r0 = innerRadius(u: u), r1 = outerRadius(index: index, night: night, reduceTransparency: reduceTransparency, u: u)
        let w0 = baseHalfWidth(u: u, increasedContrast: increasedContrast), w1 = tipHalfWidth(u: u)
        func pt(_ r: CGFloat, _ w: CGFloat) -> CGPoint { CGPoint(x: c.x + d.x * r + n.x * w, y: c.y + d.y * r + n.y * w) }
        let inner = pt(r0, 0), outer = pt(r1, 0)
        var p = Path()
        p.move(to: pt(r0, w0))
        p.addLine(to: pt(r1 - w1, w1))
        // a rounded tip whose apex is exactly at the outer radius
        p.addQuadCurve(to: pt(r1 - w1, -w1), control: pt(r1 + w1, 0))
        p.addLine(to: pt(r0, -w0))
        p.closeSubpath()
        return (p, inner, outer)
    }
}

/// A short calm line under the water, one per three hours: the same line all through a block, a new one the next.
enum HorizonQuote {
    static let dayLines = [
        "Small rhythms add up.",
        "Rest comes in waves.",
        "One quiet stretch at a time.",
        "Every day finds its pace.",
        "Calm moments shape the day.",
        "Follow the next calm cue.",
        "Unrushed hours, steady days.",
        "Easy rhythm, calm hours.",
        "Little rests carry the day.",
        "Meet the day as it unfolds.",
    ]
    static let nightLines = [
        "Every night passes.",
        "Morning always arrives.",
        "Quiet hours, gentle breath.",
        "The night is holding steady.",
        "Still water until dawn.",
        "Slow breath. Dawn is coming.",
        "Soft dark, gentle rest.",
        "One quiet hour at a time.",
        "First light isn't far.",
        "Steady through the quiet.",
    ]

    static func line(isNight: Bool, now: Date, calendar: Calendar = .current) -> String {
        let pool = isNight ? nightLines : dayLines
        let day = calendar.ordinality(of: .day, in: .era, for: now) ?? 0
        let block = calendar.component(.hour, from: now) / 3
        // gcd(3, 10) == 1: the same hour on ten nights in a row shows ten lines
        let index = abs(day * 3 + block) % pool.count
        return pool[index]
    }

    /// Hidden while "Updating plan…" has its place, at the accessibility sizes, and on a ring too small for it.
    static func isShown(boxWidth: CGFloat, dynamicTypeSize: DynamicTypeSize, planningMode: PlanningIndicator.Mode) -> Bool {
        planningMode != .label && !dynamicTypeSize.isAccessibilitySize && boxWidth >= 280
    }
}

/// The quote, centred under the water between the endpoint times. Decorative: VoiceOver skips it.
struct HorizonQuoteView: View {
    let boxWidth: CGFloat
    let isNight: Bool
    let now: Date
    let palette: RingPalette
    var planningMode: PlanningIndicator.Mode = .none
    var calendar: Calendar = .current
    /// A line of its own instead of the rotating one (the landing screen's fixed day and night lines).
    var fixedText: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        ZStack {
            if HorizonQuote.isShown(boxWidth: boxWidth, dynamicTypeSize: dynamicTypeSize, planningMode: planningMode) {
                Text(fixedText ?? HorizonQuote.line(isNight: isNight, now: now, calendar: calendar))
                    .font(Theme.ui(11.5 * l.u, weight: .regular))
                    .foregroundStyle(palette.dim.opacity(contrast == .increased ? 0.95 : 0.78))
                    .lineLimit(1).minimumScaleFactor(DayRingGeometry.sweep > 240 ? 0.80 : 0.85)
                    .dynamicTypeSize(...Theme.ringTypeLimit)
                    .frame(maxWidth: l.quoteMaxWidth)
                    .position(x: l.center.x, y: l.quoteY + 7 * l.u)
            }
        }
        .frame(width: l.boxSize.width, height: l.boxSize.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The sea under the dome: the horizon line and flowing crests, the dawn and moon at the arc's ends (cut at the horizon), their shimmer on the water and
/// the Day ↔ Night sink and rise. Its own small canvas, so the ring itself never redraws on a frame. Home draws it as two layers: the water
/// (`.water`) behind the ring, so the far crests recede behind the dome's lower edge, and the sun, moon and their rims (`.celestials`) above it,
/// so the arc's badges and ghosts go behind them.
struct HorizonWaveView: View {
    /// The water plane (wash, horizon line, crests, the bodies' shimmer), the bodies (halo, rays, half sun, moon, rim), or both.
    enum Layer: Equatable {
        case water, celestials, all
        var drawsWater: Bool { self != .celestials }
        var drawsCelestials: Bool { self != .water }
    }
    let model: DayRingModel
    var palette: RingPalette
    var boxWidth: CGFloat
    /// A still frame (reference renders, previews); nil runs the wave.
    var fixedPhase: Double? = nil
    /// Holds the wave still (the app is not active, or its page is not showing).
    var paused = false
    /// Which part this canvas draws (Home: `.water` behind the ring, `.celestials` above it).
    var layer: Layer = .all

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var began = Date()
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var transition: HorizonTransition?
    /// A Day ↔ Night change is still drawing (a still wave runs its clock only then).
    @State private var changing = false

    private var still: Bool { fixedPhase != nil || HorizonWaveMotion.isStill(reduceMotion: reduceMotion) }

    private func canvas(at date: Date) -> some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        let θ = fixedPhase ?? HorizonWaveMotion.phase(at: date, since: began, still: still)
        let tr = transition.map { ($0, $0.phase(at: date, reduceMotion: reduceMotion)) }.flatMap { $0.1.isComplete ? nil : $0 }
        let night = model.isNight, p = palette, ic = contrast == .increased, rt = reduceTransparency, layer = layer
        return Canvas { ctx, _ in
            Self.draw(&ctx, layout: l, palette: p, isNight: night, phase: θ, transition: tr, increasedContrast: ic, reduceTransparency: rt, layer: layer)
        }
        // the water runs a little past the ring box (its front swell fades out by then): a taller canvas, hung from the box's top, never cuts it
        .frame(width: l.boxSize.width, height: layer.drawsWater ? HorizonPerspectiveWater.canvasHeight(l) : l.boxSize.height)
        .frame(width: l.boxSize.width, height: l.boxSize.height, alignment: .top)
    }

    var body: some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        Group {
            // the bodies hold still between Day ↔ Night changes (only the water flows): their canvas never redraws per frame
            if (still || !layer.drawsWater) && !changing {
                canvas(at: began)
            } else {
                TimelineView(.animation(minimumInterval: HorizonWaveMotion.minimumInterval(lowPower: lowPower), paused: paused && !changing)) { tl in
                    canvas(at: tl.date)
                }
            }
        }
        .frame(width: l.boxSize.width, height: l.boxSize.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: model.isNight) { old, new in
            // screenshots and tests stay settled on the new state
            guard fixedPhase == nil, !HorizonWaveMotion.isStill(reduceMotion: false) else { return }
            let tr = HorizonTransition(fromNight: old, toNight: new, since: Date())
            transition = tr
            changing = true
            let rm = reduceMotion
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(HorizonTransition.duration(reduceMotion: rm) + 0.1))
                if transition == tr { transition = nil; changing = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    // MARK: Drawing

    private static func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: 1)
    }
    private enum Variant { case day, night, light }
    private static func variant(_ p: RingPalette, night: Bool) -> Variant { p == .light ? .light : (night ? .night : .day) }
    private static func palette(for v: Variant) -> RingPalette { switch v { case .day: .day; case .night: .night; case .light: .light } }

    static func draw(_ ctx: inout GraphicsContext, layout l: DayRingLayout, palette p: RingPalette, isNight: Bool, phase θ: Double,
                     transition: (HorizonTransition, HorizonTransition.Phase)?, increasedContrast ic: Bool, reduceTransparency rt: Bool,
                     layer: Layer = .all) {
        let u = l.u
        let left = CGPoint(x: l.horizonLeftX, y: l.horizonY), right = CGPoint(x: l.horizonRightX, y: l.horizonY)
        let W = HorizonPerspectiveWater.self
        let water = layer.drawsWater, bodies = layer.drawsCelestials

        // 1: a faint wash under the water, fading out at both ends
        if water && !rt {
            ctx.drawLayer { G in
                let front = W.y(s: 1, layout: l)
                G.fill(Path(CGRect(x: l.horizonLeftX, y: l.horizonY, width: l.horizonRightX - l.horizonLeftX, height: front - l.horizonY)),
                       with: .linearGradient(SwiftUI.Gradient(colors: [p.lavender.opacity(isNight ? 0.04 : 0.06), p.lavender.opacity(0)]),
                                             startPoint: CGPoint(x: 0, y: l.horizonY), endPoint: CGPoint(x: 0, y: front)))
                G.blendMode = .destinationIn
                G.fill(Path(CGRect(x: 0, y: 0, width: l.boxSize.width, height: W.canvasHeight(l))),
                       with: .linearGradient(SwiftUI.Gradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.10),
                                                                      .init(color: .black, location: 0.90), .init(color: .clear, location: 1)]),
                                             startPoint: left, endPoint: right))
            }
        }

        // the water's colours follow the endpoints: warm toward the dawn, cool toward the moon
        let tones: [(Color, Double)] = isNight ? [(p.lavender, 1), (p.dim, 0.6), (p.sunInk, 0.93)] : [(p.sunInk, 1), (p.lavender, 0.55), (p.lavender, 0.86)]
        func feathered(_ alpha: Double, from a: CGPoint, to b: CGPoint) -> GraphicsContext.Shading {
            let g = SwiftUI.Gradient(stops: [.init(color: tones[0].0.opacity(0), location: 0),
                                             .init(color: tones[0].0.opacity(alpha * tones[0].1), location: 0.12),
                                             .init(color: tones[1].0.opacity(alpha * tones[1].1), location: 0.5),
                                             .init(color: tones[2].0.opacity(alpha * tones[2].1), location: 0.88),
                                             .init(color: tones[2].0.opacity(0), location: 1)])
            return .linearGradient(g, startPoint: a, endPoint: b)
        }

        // 2: the quiet horizon line: the sky's edge, where the sun and the moon are cut
        var hair = Path(); hair.move(to: left); hair.addLine(to: right)
        if water { ctx.stroke(hair, with: feathered((isNight ? 0.18 : 0.24) + (ic ? 0.16 : 0), from: left, to: right), lineWidth: 0.85 * u) }

        // 3: five crests gliding from just behind the dome's lower edge toward the viewer, spaced and tapered by perspective, born and dissolving softly
        let depths = water ? W.depths(progress: θ / (2 * .pi)) : []
        for s in depths {
            let env = W.envelope(s)
            guard env > 0.001 else { continue }
            let span = W.span(s: s, layout: l)
            let crest = W.crest(s: s, from: span.lowerBound, to: span.upperBound, layout: l)
            ctx.stroke(crest, with: feathered(W.baseOpacity(s: s, night: isNight, increasedContrast: ic),
                                              from: CGPoint(x: span.lowerBound, y: 0), to: CGPoint(x: span.upperBound, y: 0)),
                       style: StrokeStyle(lineWidth: W.lineWidth(s: s, layout: l, increasedContrast: ic), lineCap: .round, lineJoin: .round))
        }

        // 4: the dawn and moon at both ends, cut at the horizon, and their light riding the crests
        let sky = Path(CGRect(x: 0, y: 0, width: l.boxSize.width, height: l.horizonY))

        let ends = (l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius),
                    l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius))
        struct BodySet { var night: Bool; var dy: CGFloat; var opacity: Double; var bodyOpacity: Double }
        var sets: [BodySet] = []
        if let (tr, ph) = transition {
            // with no travel (Reduce Motion) the bodies cross-fade too; while moving they stay solid and the wave cuts them
            let fade = ph.outgoingOffsetY == 0 && ph.incomingOffsetY == 0
            sets.append(BodySet(night: tr.fromNight, dy: ph.outgoingOffsetY * u, opacity: ph.outgoingOpacity, bodyOpacity: fade ? ph.outgoingOpacity : 1))
            sets.append(BodySet(night: tr.toNight, dy: ph.incomingOffsetY * u, opacity: ph.incomingOpacity, bodyOpacity: fade ? ph.incomingOpacity : 1))
        } else {
            sets.append(BodySet(night: isNight, dy: 0, opacity: 1, bodyOpacity: 1))
        }
        let v0 = variant(p, night: isNight)
        for s in sets {
            let v: Variant = v0 == .light ? .light : (s.night ? .night : .day)
            let sp = palette(for: v)
            let kinds = HorizonTransition.kinds(night: s.night)
            for (kind, c, isLeft) in [(kinds.left, ends.0, true), (kinds.right, ends.1, false)] {
                if bodies {
                    ctx.drawLayer { S in
                        S.clip(to: sky)
                        if kind == .sun {
                            drawDawn(&S, at: c.x, dy: s.dy, layout: l, palette: sp, variant: v, glow: s.opacity, body: s.bodyOpacity, ic: ic, rt: rt)
                        } else {
                            drawMoon(&S, at: c.x, dy: s.dy, left: isLeft, layout: l, palette: sp, variant: v, glow: s.opacity, body: s.bodyOpacity, ic: ic, rt: rt)
                        }
                    }
                    drawRim(&ctx, kind: kind, at: c.x, layout: l, palette: sp, variant: v, opacity: s.opacity)
                }
                if water { drawShimmer(&ctx, kind: kind, at: c.x, layout: l, palette: sp, night: v == .night, phase: θ, opacity: s.opacity, ic: ic, rt: rt) }
            }
        }
    }

    private static func drawDawn(_ S: inout GraphicsContext, at x: CGFloat, dy: CGFloat, layout l: DayRingLayout, palette p: RingPalette, variant v: Variant,
                                 glow: Double, body: Double, ic: Bool, rt: Bool) {
        let u = l.u, h = l.horizonY + dy
        // the warm halo: a bright core into the sun's ink, then the sunset, wide enough to read around the rays
        let (stops, end): ([SwiftUI.Gradient.Stop], CGFloat) = switch v {
        case .day: ([.init(color: hex(0xFFF6CC).opacity(0.62 * glow), location: 0), .init(color: p.sunInk.opacity(0.42 * glow), location: 0.28),
                     .init(color: p.sunset.opacity(0.18 * glow), location: 0.62), .init(color: p.sunset.opacity(0), location: 1)], rt ? 22 : 36)
        case .night: ([.init(color: hex(0xE8D494).opacity(0.38 * glow), location: 0), .init(color: p.sunInk.opacity(0.24 * glow), location: 0.30),
                       .init(color: p.sunset.opacity(0.10 * glow), location: 0.62), .init(color: p.sunset.opacity(0), location: 1)], rt ? 20 : 32)
        case .light: ([.init(color: hex(0xF5C74C).opacity(0.42 * glow), location: 0), .init(color: hex(0xE9753A).opacity(0.18 * glow), location: 0.42),
                       .init(color: hex(0xE9753A).opacity(0), location: 1)], rt ? 20 : 34)
        }
        S.fill(Path(CGRect(x: x - 48 * u, y: h - 48 * u, width: 96 * u, height: 96 * u)),
               with: .radialGradient(SwiftUI.Gradient(stops: stops), center: CGPoint(x: x, y: h), startRadius: 0, endRadius: end * u))
        let r = 9.5 * u, cc = CGPoint(x: x, y: h + 1 * u)
        // the rays, over the halo and under the crest; they rise and sink with it and fade with its glow
        let rv: HorizonSunRays.Variant = switch v { case .day: .day; case .night: .night; case .light: .light }
        let peak = HorizonSunRays.peakAlpha(rv, increasedContrast: ic) * glow * body
        if peak > 0.001 {
            let (c0, c1, c2): (Color, Color, Color) = switch v {
            case .day: (hex(0xFFF2B8), p.sunInk, p.sunInk)
            case .night: (hex(0xD8BE7A), p.sunInk, p.sunInk)
            case .light: (hex(0xE8B838), hex(0xE9753A), hex(0xE9753A))
            }
            let mid: Double = switch v { case .day: 0.22 / 0.42; case .night: 0.10 / 0.22; case .light: 0.5 }
            for i in HorizonSunRays.anglesDegrees.indices {
                let ray = HorizonSunRays.ray(index: i, center: cc, night: v == .night, reduceTransparency: rt, increasedContrast: ic, u: u)
                let g = v == .light
                    ? SwiftUI.Gradient(stops: [.init(color: c0.opacity(peak), location: 0), .init(color: c2.opacity(0), location: 1)])
                    : SwiftUI.Gradient(stops: [.init(color: c0.opacity(peak), location: 0), .init(color: c1.opacity(peak * mid), location: 0.5),
                                               .init(color: c2.opacity(0), location: 1)])
                S.fill(ray.path, with: .linearGradient(g, startPoint: ray.inner, endPoint: ray.outer))
            }
        }
        var crest = Path()
        crest.addArc(center: cc, radius: r, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        crest.closeSubpath()
        let colors: [Color] = switch v {
        case .day: [hex(0xFFF2B8), p.sunInk, p.sunset]
        case .night: [hex(0xD8BE7A), p.sunInk, p.sunset]
        case .light: [hex(0xE8B838), hex(0xE9753A)]
        }
        var B = S
        B.opacity = body
        B.fill(crest, with: .linearGradient(SwiftUI.Gradient(colors: colors), startPoint: CGPoint(x: x, y: h - r), endPoint: CGPoint(x: x, y: h)))
        if ic {
            var rim = Path()
            rim.addArc(center: cc, radius: r, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            B.stroke(rim, with: .color(p.sunInk), lineWidth: 1.4 * u)
        }
    }

    private static func drawMoon(_ S: inout GraphicsContext, at x: CGFloat, dy: CGFloat, left: Bool, layout l: DayRingLayout, palette p: RingPalette,
                                 variant v: Variant, glow: Double, body: Double, ic: Bool, rt: Bool) {
        let u = l.u, h = l.horizonY + dy
        let gc = CGPoint(x: x, y: h - 6 * u)
        // the cool halo: a pale core into lavender, then a deep violet fringe
        let (stops, end): ([SwiftUI.Gradient.Stop], CGFloat) = switch v {
        case .day: ([.init(color: hex(0xF4F2FF).opacity(0.46 * glow), location: 0), .init(color: p.lavender.opacity(0.30 * glow), location: 0.32),
                     .init(color: hex(0x6F65BD).opacity(0.14 * glow), location: 0.65), .init(color: .clear, location: 1)], rt ? 20 : 34)
        case .night: ([.init(color: hex(0xDDD8F4).opacity(0.34 * glow), location: 0), .init(color: p.lavender.opacity(0.22 * glow), location: 0.32),
                       .init(color: hex(0x4E4688).opacity(0.10 * glow), location: 0.65), .init(color: .clear, location: 1)], rt ? 18 : 31)
        case .light: ([.init(color: p.lavender.opacity(0.32 * glow), location: 0), .init(color: hex(0x6E61CC).opacity(0.14 * glow), location: 0.5),
                       .init(color: .clear, location: 1)], rt ? 18 : 30)
        }
        S.fill(Path(CGRect(x: x - 48 * u, y: gc.y - 48 * u, width: 96 * u, height: 96 * u)),
               with: .radialGradient(SwiftUI.Gradient(stops: stops), center: gc, startRadius: 0, endRadius: end * u))
        let r = 7.5 * u, m = CGPoint(x: x, y: h - 7.5 * u), ri = 0.8 * r
        // the cutout leans in toward the dome
        let ic0 = CGPoint(x: m.x + (left ? 3.4 : -3.4) * u, y: m.y - 2.6 * u)
        let crescent = Path(ellipseIn: CGRect(x: m.x - r, y: m.y - r, width: 2 * r, height: 2 * r))
            .subtracting(Path(ellipseIn: CGRect(x: ic0.x - ri, y: ic0.y - ri, width: 2 * ri, height: 2 * ri)))
        let colors: [Color] = switch v {
        case .day: [hex(0xF0EEFF), p.lavender, hex(0x7D74C8)]
        case .night: [p.mixedGroup, hex(0x9A90D4), hex(0x635B9B)]
        case .light: [hex(0x6E61CC), hex(0x493D9E)]
        }
        var B = S
        B.opacity = body
        B.fill(crescent, with: .linearGradient(SwiftUI.Gradient(colors: colors), startPoint: CGPoint(x: m.x - r, y: m.y - r), endPoint: CGPoint(x: m.x + r, y: m.y + r)))
        if ic { B.stroke(crescent, with: .color(v == .night ? p.mixedGroup : p.text), lineWidth: 1.4 * u) }
    }

    /// The bright line where a body meets the water.
    private static func drawRim(_ ctx: inout GraphicsContext, kind: DayRingModel.Anchor.Kind, at x: CGFloat, layout l: DayRingLayout, palette p: RingPalette,
                                variant v: Variant, opacity: Double) {
        let u = l.u
        let (w, hgt, color): (CGFloat, CGFloat, Color) = kind == .sun
            ? (30 * u, 1.4 * u, hex(0xFFF2B8).opacity((v == .night ? 0.40 : 0.68) * opacity))
            : (26 * u, 1.2 * u, p.mixedGroup.opacity((v == .night ? 0.30 : 0.46) * opacity))
        ctx.fill(Path(roundedRect: CGRect(x: x - w / 2, y: l.horizonY - hgt / 2, width: w, height: hgt), cornerRadius: hgt / 2),
                 with: .linearGradient(SwiftUI.Gradient(colors: [color.opacity(0), color, color.opacity(0)]),
                                       startPoint: CGPoint(x: x - w / 2, y: 0), endPoint: CGPoint(x: x + w / 2, y: 0)))
    }

    /// The sun's or the moon's light on the water: a soft glow under it and a shimmer along each crest, swaying with the flow, brightest in
    /// the midground and fading toward the viewer.
    private static func drawShimmer(_ ctx: inout GraphicsContext, kind: DayRingModel.Anchor.Kind, at x: CGFloat, layout l: DayRingLayout, palette p: RingPalette,
                                    night: Bool, phase θ: Double, opacity: Double, ic: Bool, rt: Bool) {
        guard opacity > 0 else { return }
        let u = l.u, W = HorizonPerspectiveWater.self
        let (hi, lo): (Color, Color) = kind == .sun ? (p.sunInk, p.sunset) : (p.mixedGroup, p.lavender)
        let peak = (night ? 0.44 : 0.62) * opacity
        if !rt {
            var G = ctx
            let c = CGPoint(x: x, y: l.horizonY + 6 * u)
            G.translateBy(x: c.x, y: c.y)
            G.scaleBy(x: 1, y: 9 / 22)
            G.fill(Path(ellipseIn: CGRect(x: -22 * u, y: -22 * u, width: 44 * u, height: 44 * u)),
                   with: .radialGradient(SwiftUI.Gradient(colors: [hi.opacity(peak * 0.30), hi.opacity(0)]), center: .zero, startRadius: 0, endRadius: 22 * u))
        }
        for s in W.depths(progress: θ / (2 * .pi)) {
            let alpha = peak * pow(1 - s, 0.7) * pow(max(0, sin(.pi * s)), 0.6)
            guard alpha > 0.002 else { continue }
            let sway = Double(W.sway(s: s, layout: l))
            let hw = (11.0 + 14.0 * (1.0 - abs(s - 0.35))) * Double(u)
            let x0 = x + CGFloat(sway - hw), x1 = x + CGFloat(sway + hw)
            let span = W.span(s: s, layout: l)
            let crest = W.crest(s: s, from: x0, to: x1, layout: l, spanForPhase: span)
            ctx.stroke(crest, with: .linearGradient(SwiftUI.Gradient(stops: [.init(color: lo.opacity(0), location: 0), .init(color: lo.opacity(alpha * 0.7), location: 0.25),
                                                                             .init(color: hi.opacity(alpha), location: 0.5), .init(color: lo.opacity(alpha * 0.7), location: 0.75),
                                                                             .init(color: lo.opacity(0), location: 1)]),
                                                    startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x1, y: 0)),
                       style: StrokeStyle(lineWidth: W.lineWidth(s: s, layout: l, increasedContrast: ic) * 1.35, lineCap: .round, lineJoin: .round))
        }
    }
}

/// The water under the horizon: `bandCount` crests that glide toward the viewer over `period` seconds, from 10 u behind the dome's lower
/// edge (the water is drawn behind the ring) to 40 u under the horizon. Depth `s` runs 0 (farthest) to 1 (the front edge); spacing, breadth,
/// stroke and opacity all follow it, so far crests are tight and faint and the front ones broad, and each is born and dissolves at zero opacity.
enum HorizonPerspectiveWater {
    static let bandCount = 5
    static let period: TimeInterval = 6.5
    /// The still frame (Reduce Motion, screenshots, tests): five evenly staggered crests.
    static let stillProgress = 0.35

    /// Where the farthest crest is born, from the horizon: 10 u above it, behind the ring's lower edge.
    static func topOffset(_ l: DayRingLayout) -> CGFloat { -10 * l.u }
    /// From the farthest crest to the front edge: 50 u (to 40 u under the horizon).
    static func waterDepth(_ l: DayRingLayout) -> CGFloat { 50 * l.u }
    /// The largest undulation of a crest at depth s (see `waveOffset`).
    static func waveOffsetAmplitude(s: Double, layout l: DayRingLayout) -> CGFloat { (0.45 + 1.15 * CGFloat(s)) * l.u }
    /// The water canvas's height: past the 274 u ring box, down to the front swell with its undulation and widest stroke, so it is never cut.
    static func canvasHeight(_ l: DayRingLayout) -> CGFloat {
        max(l.boxSize.height, (y(s: 1, layout: l) + waveOffsetAmplitude(s: 1, layout: l) + lineWidth(s: 1, layout: l, increasedContrast: true) + 1 * l.u).rounded(.up))
    }

    /// Each crest's depth at a point of the loop (0...1, wrapping).
    static func depths(progress p: Double) -> [Double] {
        let q = p - p.rounded(.down)
        return (0..<bandCount).map { (Double($0) + q) / Double(bandCount) }
    }
    /// Packed near the horizon, opening up toward the viewer.
    static func y(s: Double, layout l: DayRingLayout) -> CGFloat { l.horizonY + topOffset(l) + waterDepth(l) * CGFloat(pow(s, 1.50)) }
    /// 0 at birth and at the front edge, fullest in the midground.
    static func envelope(_ s: Double) -> Double { pow(max(0, sin(.pi * s)), 0.85) }
    static func lineWidth(s: Double, layout l: DayRingLayout, increasedContrast: Bool) -> CGFloat {
        CGFloat(0.65 + 0.85 * s + (increasedContrast ? 0.3 : 0)) * l.u
    }
    static func baseOpacity(s: Double, night: Bool, increasedContrast: Bool) -> Double {
        ((night ? 0.18 : 0.25) + (increasedContrast ? 0.14 : 0)) * envelope(s)
    }
    /// Narrower at the horizon, a little wider in front.
    static func span(s: Double, layout l: DayRingLayout) -> ClosedRange<CGFloat> {
        let k = CGFloat(s) * 14 * l.u
        return (l.horizonLeftX + 10 * l.u - k)...(l.horizonRightX - 10 * l.u + k)
    }
    /// Band i's depth at a point of the loop (not wrapped: band i at the end of the loop is band i + 1 at its start).
    static func depth(band i: Int, progress p: Double) -> Double { (Double(i) + p) / Double(bandCount) }
    /// Band i's undulation at a point of the loop.
    static func crestOffset(f: Double, band i: Int, progress p: Double, layout l: DayRingLayout) -> CGFloat {
        waveOffset(f: f, s: depth(band: i, progress: p), layout: l)
    }
    /// How far the sun's or moon's light on band i sways sideways at a point of the loop.
    static func shimmerSway(band i: Int, progress p: Double, layout l: DayRingLayout) -> CGFloat {
        sway(s: depth(band: i, progress: p), layout: l)
    }
    /// Short ripples near the horizon, broad calm swells in front. A function of depth only, so a crest changes shape smoothly as it travels
    /// and is the same crest on both sides of the loop's wrap.
    static func waveOffset(f: Double, s: Double, layout l: DayRingLayout) -> CGFloat {
        (0.45 + 1.15 * CGFloat(s)) * l.u * CGFloat(sin(2 * .pi * (3.2 - 1.2 * s) * f + 6.6 * s))
    }
    /// The light's sideways sway on a crest at depth s: also a function of depth only.
    static func sway(s: Double, layout l: DayRingLayout) -> CGFloat {
        (1.2 + 2.2 * CGFloat(s)) * l.u * CGFloat(sin(2 * .pi * 2.0 * s))
    }
    /// The crest between two x's (the undulation measured along its own span, so a part of it matches the whole).
    static func crest(s: Double, from x0: CGFloat, to x1: CGFloat, layout l: DayRingLayout,
                      spanForPhase: ClosedRange<CGFloat>? = nil) -> Path {
        let span = spanForPhase ?? (x0...x1)
        let base = y(s: s, layout: l), n = 40
        var p = Path()
        for k in 0...n {
            let x = x0 + (x1 - x0) * CGFloat(k) / CGFloat(n)
            let f = Double((x - span.lowerBound) / max(1, span.upperBound - span.lowerBound))
            let pt = CGPoint(x: x, y: base + waveOffset(f: f, s: s, layout: l))
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}
