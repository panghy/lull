import SwiftUI

/// How the horizon moves: a calm 12 s loop (half the sky's), 15 fps live and 5 in Low Power, and still for Reduce Motion, screenshots and tests.
enum HorizonWaveMotion {
    static let period: TimeInterval = 12.0
    static let liveFps: Double = 15
    static let lowPowerFps: Double = 5

    static func minimumInterval(lowPower: Bool) -> TimeInterval { 1 / (lowPower ? lowPowerFps : liveFps) }

    static func isStill(reduceMotion: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        reduceMotion
            || environment["LULL_SCREENSHOT"] == "1"
            || environment["LULL_STILL_WAVE"] == "1"
            || environment["XCTestConfigurationFilePath"] != nil
    }

    static func phase(at now: Date, since start: Date, still: Bool) -> Double {
        guard !still else { return 0 }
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        ZStack {
            if HorizonQuote.isShown(boxWidth: boxWidth, dynamicTypeSize: dynamicTypeSize, planningMode: planningMode) {
                Text(HorizonQuote.line(isNight: isNight, now: now, calendar: calendar))
                    .font(Theme.ui(11.5 * l.u, weight: .regular))
                    .foregroundStyle(palette.dim.opacity(contrast == .increased ? 0.95 : 0.78))
                    .lineLimit(1).minimumScaleFactor(0.85)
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

/// The sea horizon under the dome: the wave, the dawn and moon at the arc's ends (cut by the live wave), their shimmer on the water and
/// the Day ↔ Night sink and rise. Its own small canvas, so the ring itself never redraws on a frame.
struct HorizonWaveView: View {
    let model: DayRingModel
    var palette: RingPalette
    var boxWidth: CGFloat
    /// A still frame (reference renders, previews); nil runs the wave.
    var fixedPhase: Double? = nil
    /// Holds the wave still (the app is not active, or its page is not showing).
    var paused = false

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
        let night = model.isNight, p = palette, ic = contrast == .increased, rt = reduceTransparency
        return Canvas { ctx, _ in
            Self.draw(&ctx, layout: l, palette: p, isNight: night, phase: θ, transition: tr, increasedContrast: ic, reduceTransparency: rt)
        }
    }

    var body: some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        Group {
            if still && !changing {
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

    /// The waterline at x for phase θ.
    static func waveY(_ x: CGFloat, layout l: DayRingLayout, phase θ: Double) -> CGFloat {
        let f = Double((x - l.horizonLeftX) / (l.horizonRightX - l.horizonLeftX))
        return l.horizonY + 1.4 * l.u * CGFloat(sin(2 * .pi * 2.2 * f - θ)) + 0.5 * l.u * CGFloat(sin(2 * .pi * 3.8 * f + 0.6 * θ))
    }

    private static let samples = 64
    private static func xs(_ l: DayRingLayout) -> [CGFloat] {
        (0...samples).map { l.horizonLeftX + (l.horizonRightX - l.horizonLeftX) * CGFloat($0) / CGFloat(samples) }
    }

    static func draw(_ ctx: inout GraphicsContext, layout l: DayRingLayout, palette p: RingPalette, isNight: Bool, phase θ: Double,
                     transition: (HorizonTransition, HorizonTransition.Phase)?, increasedContrast ic: Bool, reduceTransparency rt: Bool) {
        let u = l.u
        let xs = xs(l)
        let left = CGPoint(x: l.horizonLeftX, y: l.horizonY), right = CGPoint(x: l.horizonRightX, y: l.horizonY)
        let wave: Path = {
            var w = Path()
            for (i, x) in xs.enumerated() {
                let pt = CGPoint(x: x, y: waveY(x, layout: l, phase: θ))
                if i == 0 { w.move(to: pt) } else { w.addLine(to: pt) }
            }
            return w
        }()

        // 1: a faint wash under the water, fading out at both ends
        if !rt {
            ctx.drawLayer { W in
                var wash = wave
                wash.addLine(to: CGPoint(x: l.horizonRightX, y: l.horizonY + 14 * u))
                wash.addLine(to: CGPoint(x: l.horizonLeftX, y: l.horizonY + 14 * u))
                wash.closeSubpath()
                W.fill(wash, with: .linearGradient(SwiftUI.Gradient(colors: [p.lavender.opacity(isNight ? 0.04 : 0.06), p.lavender.opacity(0)]),
                                                    startPoint: CGPoint(x: 0, y: l.horizonY - 2 * u), endPoint: CGPoint(x: 0, y: l.horizonY + 14 * u)))
                W.blendMode = .destinationIn
                W.fill(Path(CGRect(x: 0, y: 0, width: l.boxSize.width, height: l.boxSize.height)),
                       with: .linearGradient(SwiftUI.Gradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.10),
                                                                      .init(color: .black, location: 0.90), .init(color: .clear, location: 1)]),
                                             startPoint: left, endPoint: right))
            }
        }

        // 2, 3: the waterline in the endpoints' colours, and a gentler swell under it
        let boost = ic ? 0.22 : 0
        func a(_ v: Double) -> Double { min(0.75, v + boost) }
        let stops: [(Color, Double, Double)] = isNight
            ? [(p.lavender, 0.10, a(0.30)), (p.dim, 0.50, a(0.18)), (p.sunInk, 0.90, a(0.28))]
            : [(p.sunInk, 0.10, a(0.44)), (p.lavender, 0.50, a(0.24)), (p.lavender, 0.90, a(0.38))]
        func lineGradient(_ k: Double) -> GraphicsContext.Shading {
            let g = SwiftUI.Gradient(stops: [.init(color: stops[0].0.opacity(0), location: 0)]
                                     + stops.map { .init(color: $0.0.opacity($0.2 * k), location: $0.1) }
                                     + [.init(color: stops[2].0.opacity(0), location: 1)])
            return .linearGradient(g, startPoint: left, endPoint: right)
        }
        ctx.stroke(wave, with: lineGradient(1), style: StrokeStyle(lineWidth: (ic ? 1.6 : 1.2) * u, lineCap: .round, lineJoin: .round))
        if !rt {
            var swell = Path()
            for (i, x) in xs.enumerated() {
                let f = Double((x - l.horizonLeftX) / (l.horizonRightX - l.horizonLeftX))
                let pt = CGPoint(x: x, y: l.horizonY + 3.2 * u + 1.0 * u * CGFloat(sin(2 * .pi * 1.7 * f + 0.8 * θ + 1.3)))
                if i == 0 { swell.move(to: pt) } else { swell.addLine(to: pt) }
            }
            ctx.stroke(swell, with: lineGradient(0.5), style: StrokeStyle(lineWidth: 0.85 * u, lineCap: .round, lineJoin: .round))
        }

        // 4: the dawn and moon at both ends, cut by the live wave, and their shimmer on the water
        var sky = Path()
        sky.move(to: .zero)
        sky.addLine(to: CGPoint(x: l.boxSize.width, y: 0))
        sky.addLine(to: CGPoint(x: l.boxSize.width, y: waveY(l.boxSize.width, layout: l, phase: θ)))
        for x in xs.reversed() { sky.addLine(to: CGPoint(x: x, y: waveY(x, layout: l, phase: θ))) }
        sky.addLine(to: CGPoint(x: 0, y: waveY(0, layout: l, phase: θ)))
        sky.closeSubpath()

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
                ctx.drawLayer { S in
                    S.clip(to: sky)
                    if kind == .sun {
                        drawDawn(&S, at: c.x, dy: s.dy, layout: l, palette: sp, variant: v, glow: s.opacity, body: s.bodyOpacity, ic: ic, rt: rt)
                    } else {
                        drawMoon(&S, at: c.x, dy: s.dy, left: isLeft, layout: l, palette: sp, variant: v, glow: s.opacity, body: s.bodyOpacity, ic: ic, rt: rt)
                    }
                }
                drawRim(&ctx, kind: kind, at: c.x, layout: l, palette: sp, variant: v, opacity: s.opacity)
                drawShimmer(&ctx, kind: kind, at: c.x, layout: l, palette: sp, night: v == .night, phase: θ, opacity: s.opacity, rt: rt)
            }
        }
    }

    private static func drawDawn(_ S: inout GraphicsContext, at x: CGFloat, dy: CGFloat, layout l: DayRingLayout, palette p: RingPalette, variant v: Variant,
                                 glow: Double, body: Double, ic: Bool, rt: Bool) {
        let u = l.u, h = l.horizonY + dy
        let (g0, g1, a0, a1): (Color, Color, Double, Double) = switch v {
        case .day: (p.sunInk, p.sunset, 0.38, 0.18)
        case .night: (p.sunInk, p.sunset, 0.26, 0.10)
        case .light: (hex(0xF0B93A), hex(0xE9753A), 0.30, 0.12)
        }
        S.fill(Path(CGRect(x: x - 40 * u, y: h - 40 * u, width: 80 * u, height: 80 * u)),
               with: .radialGradient(SwiftUI.Gradient(stops: [.init(color: g0.opacity(a0 * glow), location: 0), .init(color: g1.opacity(a1 * glow), location: 0.45),
                                                              .init(color: g1.opacity(0), location: 1)]),
                                     center: CGPoint(x: x, y: h), startRadius: 0, endRadius: (rt ? 18 : 28) * u))
        let r = 9.5 * u, cc = CGPoint(x: x, y: h + 1 * u)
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
        let stops: [SwiftUI.Gradient.Stop] = switch v {
        case .day: [.init(color: p.lavender.opacity(0.28 * glow), location: 0), .init(color: hex(0x5E54A8).opacity(0.12 * glow), location: 0.5), .init(color: .clear, location: 1)]
        case .night: [.init(color: p.lavender.opacity(0.22 * glow), location: 0), .init(color: hex(0x3E3770).opacity(0.09 * glow), location: 0.5), .init(color: .clear, location: 1)]
        case .light: [.init(color: p.lavender.opacity(0.22 * glow), location: 0), .init(color: .clear, location: 1)]
        }
        S.fill(Path(CGRect(x: x - 40 * u, y: gc.y - 40 * u, width: 80 * u, height: 80 * u)),
               with: .radialGradient(SwiftUI.Gradient(stops: stops), center: gc, startRadius: 0, endRadius: (rt ? 16 : 26) * u))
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
            ? (26 * u, 1.4 * u, hex(0xFFF2B8).opacity((v == .night ? 0.32 : 0.55) * opacity))
            : (24 * u, 1.2 * u, p.mixedGroup.opacity((v == .night ? 0.22 : 0.35) * opacity))
        ctx.fill(Path(roundedRect: CGRect(x: x - w / 2, y: l.horizonY - hgt / 2, width: w, height: hgt), cornerRadius: hgt / 2),
                 with: .linearGradient(SwiftUI.Gradient(colors: [color.opacity(0), color, color.opacity(0)]),
                                       startPoint: CGPoint(x: x - w / 2, y: 0), endPoint: CGPoint(x: x + w / 2, y: 0)))
    }

    private static let rippleDy: [CGFloat] = [2.6, 5.4, 8.4, 11.6, 15.0]
    private static let rippleHalfWidth: [CGFloat] = [16.0, 13.0, 10.0, 7.2, 4.6]
    private static let rippleWidth: [CGFloat] = [1.8, 1.5, 1.3, 1.1, 0.9]
    private static let rippleDecay: [Double] = [1.0, 0.72, 0.48, 0.28, 0.14]

    /// The sun's or the moon's shimmer under it: a soft glow and tapering ripples that sway and pulse with the wave.
    private static func drawShimmer(_ ctx: inout GraphicsContext, kind: DayRingModel.Anchor.Kind, at x: CGFloat, layout l: DayRingLayout, palette p: RingPalette,
                                    night: Bool, phase θ: Double, opacity: Double, rt: Bool) {
        guard opacity > 0 else { return }
        let u = l.u
        let (hi, lo): (Color, Color) = kind == .sun ? (p.sunInk, p.sunset) : (p.mixedGroup, p.lavender)
        let peak = (kind == .sun ? (night ? 0.22 : 0.36) : (night ? 0.20 : 0.30)) * opacity
        if !rt {
            var G = ctx
            let c = CGPoint(x: x, y: l.horizonY + 6 * u)
            G.translateBy(x: c.x, y: c.y)
            G.scaleBy(x: 1, y: 9 / 22)
            G.fill(Path(ellipseIn: CGRect(x: -22 * u, y: -22 * u, width: 44 * u, height: 44 * u)),
                   with: .radialGradient(SwiftUI.Gradient(colors: [hi.opacity(peak * 0.35), hi.opacity(0)]), center: .zero, startRadius: 0, endRadius: 22 * u))
        }
        for i in 0..<(rt ? 3 : 5) {
            let d = Double(i)
            let dx = (1.6 + 0.5 * d) * u * CGFloat(sin(θ * (1 + 0.35 * d) + d * 1.15))
            let alpha = peak * rippleDecay[i] * (0.78 + 0.22 * sin(θ + d * 1.1))
            let y = l.horizonY + rippleDy[i] * u, hw = rippleHalfWidth[i] * u
            var line = Path()
            line.move(to: CGPoint(x: x + dx - hw, y: y)); line.addLine(to: CGPoint(x: x + dx + hw, y: y))
            ctx.stroke(line, with: .linearGradient(SwiftUI.Gradient(colors: [lo.opacity(alpha * 0.6), hi.opacity(alpha), lo.opacity(alpha * 0.6)]),
                                                   startPoint: CGPoint(x: x + dx - hw, y: y), endPoint: CGPoint(x: x + dx + hw, y: y)),
                       style: StrokeStyle(lineWidth: rippleWidth[i] * u, lineCap: .round))
        }
    }
}
