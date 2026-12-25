import SwiftUI

/// Where things go on the day ring for one size: pure maths, no drawing. The numbers are the Home v2 mock's, in "mock units" (u):
/// the ring is a sky dome (`DayRingGeometry.sweep`, 230°) in a box 360 u wide and 274 u tall, and u is the box's width divided by 360. Its ends rest on a horizon line.
///
/// Angles here are SwiftUI's: 0 at 3 o'clock, increasing clockwise on the screen. The dome runs from 155 (left horizon) through 270 (the top) to 385 (right horizon).
struct DayRingLayout: Equatable {
    let boxWidth: CGFloat
    init(boxWidth: CGFloat) { self.boxWidth = boxWidth }

    static let designWidth: CGFloat = 360
    /// The horizon in units, level with both ends of the arc; the box ends about 32 u under it (an even number of units).
    static let horizonUnits: Double = 180 + 146 * sin(DayRingGeometry.startDegrees * .pi / 180)
    static let designHeight: CGFloat = CGFloat((((horizonUnits + 32) / 2).rounded(.up)) * 2)
    /// Half the open bottom, in degrees: taps split there between the two ends.
    static let halfGap: Double = (360 - DayRingGeometry.sweep) / 2
    /// Width over height: the one source for every ring box's height.
    static let aspectRatio: Double = Double(designWidth / designHeight)

    var u: CGFloat { boxWidth / Self.designWidth }
    var boxSize: CGSize { CGSize(width: Self.designWidth * u, height: Self.designHeight * u) }
    /// The arc's centre: 180 u from the top.
    var center: CGPoint { CGPoint(x: 180 * u, y: 180 * u) }
    /// To the middle of the track.
    var radius: CGFloat { 146 * u }
    var trackWidth: CGFloat { 28 * u }
    /// Sleeps and planned naps are pills inside the track, with 4 u of track showing on each side.
    var pillWidth: CGFloat { 20 * u }
    var windowRadius: CGFloat { 126 * u }
    var labelRadius: CGFloat { 171 * u }
    var anchorRadius: CGFloat { 15 * u }
    /// Feeds and diapers are glyph badges on the track: r 13 u, 26 u across, filling the 28 u track with 1 u to spare on each side (clear
    /// of the time labels at 171 u and the window line at 126 u). A "…" group marker is the same size. Outlines and glyph strokes are 1.6 u.
    var badgeRadius: CGFloat { 13 * u }
    var badgeStroke: CGFloat { 1.6 * u }
    /// LUL-164: logged night wake dot radius on the segmented night ring (5.5 u drawn, 6.5 u hole cutout).
    var wakeDotRadius: CGFloat { 5.5 * u }
    var wakeHoleRadius: CGFloat { 6.5 * u }
    /// LUL-164: thin sand outer ring around a feed badge that absorbed a nearby night wake.
    /// Centerline sits at 15.0 u (clean dark gap outside the 13 u badge, clear of the 126 u window line and 171 u time labels).
    var mergedWakeRingRadius: CGFloat { badgeRadius + 2.0 * u }
    func mergedWakeRingLineWidth(increasedContrast: Bool) -> CGFloat { (increasedContrast ? 1.8 : 1.4) * u }
    func mergedWakeHoleRadius(increasedContrast: Bool) -> CGFloat { mergedWakeRingRadius + mergedWakeRingLineWidth(increasedContrast: increasedContrast) / 2 }
    var runningFeedWidth: CGFloat { 10 * u }
    /// The centre text block: 62% of the box's width, centred on the ring's centre.
    var centerBlockWidth: CGFloat { 0.62 * boxWidth }

    /// The waterline: level with both ends of the arc (about 241.7 u).
    var horizonY: CGFloat { point(.degrees(DayRingGeometry.startDegrees), radius: radius).y }
    /// The sea line runs a little past both ends, fading out.
    var horizonLeftX: CGFloat { 10 * u }
    var horizonRightX: CGFloat { 350 * u }
    /// The centre block (the readout with its context pill) sits just below the middle between the top of the window line and the horizon
    /// (about 151.6 u): clear of both with the tallest state at xxxLarge.
    var centerBlockPosition: CGPoint {
        let winTop = center.y - windowRadius
        return CGPoint(x: center.x, y: winTop + 0.52 * (horizonY - winTop))
    }
    /// The endpoint times hang from here, under the water.
    var timestampY: CGFloat { horizonY + 10 * u }
    /// The horizon quote's top, on the timestamps' band.
    var quoteY: CGFloat { horizonY + 10.5 * u }
    /// Between the endpoint times, with room for them on both sides.
    var quoteMaxWidth: CGFloat {
        let span = 2 * radius * CGFloat(cos((DayRingGeometry.startDegrees - 180) * .pi / 180))
        return max(120 * u, span - 86 * u)
    }

    func point(_ a: Angle, radius r: CGFloat) -> CGPoint {
        CGPoint(x: center.x + r * CGFloat(cos(a.radians)), y: center.y + r * CGFloat(sin(a.radians)))
    }

    /// Half a stroke's width along the track, in degrees: what a round cap adds past the end of its arc.
    func capDegrees(_ width: CGFloat) -> Double { Double((width / 2) / radius) * 180 / .pi }
    /// Where an arc running up to now ends: now itself (never before its start). cappedArc pulls the spine in by the cap, so the round end
    /// touches the shading's edge.
    func arcEndAtNow(start: Double, now: Double) -> Double { max(start, now) }
    /// Where the elapsed shading's spine ends: pulled back from now by its round cap (half the track's width), so the cap's tip is now,
    /// the same point as an open sleep's round tip. Never before the start: a shading shorter than its cap is a round dot there.
    func shadingEnd(from start: Double, to now: Double) -> Double { max(start, now - capDegrees(trackWidth)) }

    func arc(from a: Angle, to b: Angle, radius r: CGFloat) -> Path {
        var p = Path()
        p.addArc(center: center, radius: r, startAngle: a, endAngle: Angle(degrees: max(a.degrees, b.degrees)), clockwise: false)
        return p
    }

    /// The angles of a round-capped stroke of `width` that should end exactly on `a` and `b`: each end is pulled in by the cap (width / 2 at
    /// the track's radius). A span shorter than its caps becomes a dot at its middle.
    func cappedAngles(from a: Angle, to b: Angle, width: CGFloat) -> (Angle, Angle) {
        let d = Double((width / 2) / radius) * 180 / .pi
        let lo = a.degrees + d, hi = b.degrees - d
        if lo >= hi { let mid = (a.degrees + b.degrees) / 2; return (.degrees(mid), .degrees(mid)) }
        return (.degrees(lo), .degrees(hi))
    }

    /// The spine of a round-capped stroke that ends on `a` and `b` (`cappedAngles`). A dot is a 0.01 degree arc, never a zero-length one:
    /// a zero-length arc strokes to an empty path, so nothing at all is drawn (LUL-103: a 23 minute nap had a label but no tube).
    func cappedArc(from a: Angle, to b: Angle, width: CGFloat) -> Path {
        let (s, e) = cappedAngles(from: a, to: b, width: width)
        return arc(from: s, to: .degrees(max(e.degrees, s.degrees + Self.dotDegrees)), radius: radius)
    }
    /// The spine of a dot: long enough for its round caps to be stroked.
    static let dotDegrees = 0.01

    /// A pill between two angles: the outline of the capped arc stroked at the pill's width with round caps.
    func pill(from a: Angle, to b: Angle) -> Path {
        cappedArc(from: a, to: b, width: pillWidth).strokedPath(StrokeStyle(lineWidth: pillWidth, lineCap: .round))
    }

    // MARK: Sleep tubes (LUL-103)

    /// The shortest a logged sleep's tube is drawn, end to end: 1.5 pill widths (30 u, about 11.8 degrees, about 37 minutes on a 12 hour
    /// ring). P&D's rule: every logged sleep shows at least this, in the normal nap style; its label and the lists keep its real length.
    var minSleepTubeLength: CGFloat { 1.5 * pillWidth }
    var minSleepTubeDegrees: Double { degrees(minSleepTubeLength) }
    /// Where a sleep's tube is drawn: its outer ends (round caps included) in degrees, and its stroke's width.
    struct TubeSpan: Equatable { var from: Double; var to: Double; var width: CGFloat }
    /// The tubes of a ring's sleeps (in time order, each `from`...`to` in degrees, the open one running to now):
    /// - a finished sleep shorter than `minSleepTubeDegrees` grows to it, centred on its middle;
    /// - an open sleep keeps its tip at now (the shading's edge) and is at least a dot as wide as the pill, ending there;
    /// - when that would poke its cap past the ring's end or start (`ring`), it slides inward until the cap ends exactly there;
    /// - two tubes that would then overlap touch instead: both stop at the middle of the real gap between the sleeps, so each still covers
    ///   its own times. A tube cut shorter than the pill's width is drawn thinner (as wide as it is long), so it never pokes past the cut.
    /// Sleeps that really overlap are left as they are.
    func sleepTubeSpans(_ spans: [(from: Double, to: Double, isOpen: Bool)], ring: ClosedRange<Double>? = nil) -> [TubeSpan] {
        let minD = minSleepTubeDegrees, dot = 2 * capDegrees(pillWidth)
        var out: [(Double, Double)] = spans.map { s in
            if s.isOpen { return (min(s.from, s.to - dot), s.to) }
            guard s.to - s.from < minD else { return (s.from, s.to) }
            let mid = (s.from + s.to) / 2
            var lo = mid - minD / 2, hi = mid + minD / 2
            // near either end the pill slides inward until its cap ends exactly at the ring's end (or start), its length unchanged
            if let ring {
                if hi > ring.upperBound { lo -= hi - ring.upperBound; hi = ring.upperBound }
                if lo < ring.lowerBound { hi += ring.lowerBound - lo; lo = ring.lowerBound }
            }
            return (lo, hi)
        }
        for i in out.indices.dropFirst() where out[i].0 < out[i - 1].1 && spans[i].from >= spans[i - 1].to {
            let cut = (spans[i - 1].to + spans[i].from) / 2
            out[i - 1].1 = min(out[i - 1].1, cut)
            out[i].0 = max(out[i].0, cut)
        }
        return out.map { TubeSpan(from: $0.0, to: $0.1, width: min(pillWidth, max(0, CGFloat(($0.1 - $0.0) * .pi / 180) * radius))) }
    }
    /// A tube's outline: its spine stroked with round caps, the caps' tips on its ends.
    func tubePath(_ t: TubeSpan) -> Path {
        let w = max(t.width, 0.5 * u)
        return cappedArc(from: .degrees(t.from), to: .degrees(t.to), width: w).strokedPath(StrokeStyle(lineWidth: w, lineCap: .round))
    }

    /// Where a time label goes and how it turns: on the label circle, turned to the tangent, and a further 180 degrees on the lower half
    /// (mock angle 100 to 260) so that none is upside down.
    func labelPlacement(at a: Angle) -> (point: CGPoint, rotation: Angle) {
        var mock = (a.degrees + 90).truncatingRemainder(dividingBy: 360); if mock < 0 { mock += 360 }
        let flipped = mock >= 100 && mock <= 260
        return (point(a, radius: labelRadius), .degrees(flipped ? mock + 180 : mock))
    }

    /// A drawn time label's footprint along the ring: where it is centred and how long its text is along the label circle, with `labelGapSpaces` of a space
    /// more (the clear gap two labels need between them). Labels all sit on one circle, turned to its tangent, so the room they take
    /// is measured along the ring (not across it, where a neighbour's tilt would eat into the gap).
    struct LabelBox: Equatable {
        var degrees: Double
        var radius: CGFloat
        /// The text's length along the ring plus `labelGapSpaces` of a space.
        var length: CGFloat

        /// Whether two labels would overlap, or touch, or leave less than `labelGapSpaces` of a space between their texts.
        func intersects(_ o: LabelBox) -> Bool {
            abs(degrees - o.degrees) * .pi / 180 * radius <= (length + o.length) / 2
        }
    }
    static func uiCategory(_ t: DynamicTypeSize) -> UIContentSizeCategory {
        switch t {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }
    /// The two fonts a ring's labels are set in, built once for a drawing or a measuring pass: one (size, weight) source for both, so what is
    /// measured is what is drawn. A planned time is 12.5 u semibold, the rest 12 u medium, scaled to the text size (the ring stops growing at
    /// `Theme.ringTypeLimit`); Inter, else the system font at the same size and weight.
    struct LabelFonts {
        /// What is measured.
        var planned: UIFont, regular: UIFont
        /// What is drawn: the same design size and weight through `Theme.ui`, so the pixels are the ones the ring has always drawn.
        var plannedText: Font, regularText: Font
        func uiFont(_ style: DayRingModel.Label.Style) -> UIFont { style == .planned ? planned : regular }
        func text(_ style: DayRingModel.Label.Style) -> Font { style == .planned ? plannedText : regularText }
    }
    func labelFonts(typeSize: DynamicTypeSize) -> LabelFonts {
        let category = Self.uiCategory(min(typeSize, Theme.ringTypeLimit))
        func font(_ spec: Spec) -> UIFont {
            // the design size times the text size's factor (what Font.custom relative to its style does); `scaledValue` of the size itself
            // would round it to a third of a point
            let size = spec.design * u
            let factor = UIFontMetrics(forTextStyle: Theme.textStyle(forSize: size))
                .scaledValue(for: 100, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)) / 100
            let f = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: "Inter", .traits: [UIFontDescriptor.TraitKey.weight: spec.uiWeight]]), size: size * factor)
            return f.familyName == "Inter" ? f : .systemFont(ofSize: size * factor, weight: spec.uiWeight)
        }
        func text(_ spec: Spec) -> Font { Theme.ui(spec.design * u, weight: spec.weight) }
        return LabelFonts(planned: font(Self.plannedSpec), regular: font(Self.regularSpec), plannedText: text(Self.plannedSpec), regularText: text(Self.regularSpec))
    }
    /// A label's design size (in units) and weight, written once: a planned time is 12.5 u semibold, the rest 12 u medium.
    typealias Spec = (design: CGFloat, weight: Font.Weight, uiWeight: UIFont.Weight)
    static let plannedSpec: Spec = (12.5, .semibold, .semibold)
    static let regularSpec: Spec = (12, .medium, .medium)
    /// Where a label is and how much room it takes at `degrees`: digits count as the widest digit (the text is drawn with tabular figures),
    /// and 3/4 of a space more along the ring.
    func labelBox(text: String, style: DayRingModel.Label.Style, degrees: Double, typeSize: DynamicTypeSize = .large) -> LabelBox {
        labelBox(text: text, style: style, degrees: degrees, fonts: labelFonts(typeSize: typeSize))
    }
    /// The clear gap two labels need between their texts, in spaces of the label's own font: 3/4 (P&D). It is the floor: below it long labels' boxes cross.
    static let labelGapSpaces: CGFloat = 0.75
    func labelBox(text: String, style: DayRingModel.Label.Style, degrees: Double, fonts: LabelFonts) -> LabelBox {
        let font = fonts.uiFont(style)
        let measured = String(text.map { $0.isNumber ? "0" : $0 })
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        return LabelBox(degrees: degrees, radius: labelRadius, length: (measured as NSString).size(withAttributes: [.font: font]).width + Self.labelGapSpaces * space)
    }

    /// Degrees after the time at which its label is centred.
    enum LabelKind { case past, open, planned }
    static func labelOffset(_ k: LabelKind) -> Double { k == .planned ? 6 : 5 }
    /// A past sleep's label is left out when it starts within 14 degrees of the ring's start, where it would run into the anchor.
    static func omitsPastLabel(atDegrees d: Double) -> Bool { d - DayRingGeometry.startDegrees < 14 }
    /// By night an open sleep that began within 10 minutes of the ring's start has no label: the anchor already says that time. Counted in
    /// minutes, so the rule is the same on a long night ring and a short one.
    static let nightOpenLabelDropMinutes = 10.0
    static func dropsOpenLabel(minutesAfterStart m: Double, night: Bool) -> Bool { night && m < nightOpenLabelDropMinutes }
    /// Where an open sleep's label sits. By night one that began up to 14 degrees on is pushed clear of the anchor.
    static func openLabelDegrees(timeAtDegrees d: Double, night: Bool) -> Double {
        let from = d - DayRingGeometry.startDegrees
        guard night else { return d + labelOffset(.open) }
        return DayRingGeometry.startDegrees + max(from, 14) + labelOffset(.open)
    }

    // MARK: Feeds and diapers

    struct MarkPoint: Equatable { var id: String; var degrees: Double }
    /// One mark on the ring: an entry's badge, or a "…" marker for entries whose badges would touch (`ids` in time order).
    struct Marker: Equatable {
        var ids: [String]
        var degrees: Double
        var isGroup: Bool { ids.count > 1 }
    }

    private func degrees(_ length: CGFloat) -> Double { Double(length / radius) * 180 / .pi }
    /// Two badges touch when their centres are under 2 × 13 + 2 = 28 u apart along the track (11 degrees, about 27 minutes on a 12-hour ring).
    var markerMergeDegrees: Double { degrees(2 * badgeRadius + 2 * u) }
    /// A due ghost ("Feed now") sits just after the shading's edge at now, clear of the last feed before it.
    var dueGhostOffsetDegrees: Double { degrees(badgeRadius + u) }
    /// One badge's width along the track.
    var badgeWidthDegrees: Double { degrees(2 * badgeRadius) }
    /// LUL-164: angular threshold in degrees below which a night wake merges into a feed badge on the drawn ring:
    /// `(badgeRadius + wakeDotRadius) / radius * (180 / .pi)` = `(13 + 5.5) / 146 * 180 / π ≈ 7.26008°`.
    var wakeFeedMergeDegrees: Double { degrees(badgeRadius + wakeDotRadius) }
    /// Floating-point boundary epsilon (degrees) so an exact-threshold wake never merges due to IEEE-754 rounding drift.
    static let wakeFeedMergeEpsilonDegrees: Double = 1e-9

    /// Circular angular distance in degrees on `[0, 180]`, accounting for wrap-around across 0°/360°.
    static func circularAngularDistanceDegrees(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(diff, 360 - diff)
    }

    /// Where a planned time's label goes: where it is, or, within one badge width of a badge, moved to one width from the nearest badge on
    /// its own side; nil (hidden) when that spot is near a badge too.
    static func plannedLabelDegrees(_ d: Double, badges: [Double], width w: Double) -> Double? {
        let near = badges.filter { abs($0 - d) < w }
        guard let nearest = near.min(by: { abs($0 - d) < abs($1 - d) }) else { return d }
        let moved = nearest + (d >= nearest ? w : -w)
        return badges.allSatisfy({ abs($0 - moved) >= w - 1e-9 }) ? moved : nil
    }
    /// How far from a ring end a badge's centre must be to clear the anchor badge there.
    var badgeEndClearance: Double { degrees(anchorRadius + badgeRadius + u) }

    /// The markers: each entry is first kept clear of the anchors; then the two nearest markers that touch merge into one at the average
    /// angle of all their entries, again and again until nothing touches (a group that grows can reach the next badge).
    func markers(_ points: [MarkPoint]) -> [Marker] {
        let lo = DayRingGeometry.startDegrees + badgeEndClearance, hi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - badgeEndClearance
        var groups: [[MarkPoint]] = points.map { MarkPoint(id: $0.id, degrees: min(max($0.degrees, lo), hi)) }
            .sorted { $0.degrees < $1.degrees }.map { [$0] }
        func centre(_ g: [MarkPoint]) -> Double { g.map(\.degrees).reduce(0, +) / Double(g.count) }
        while groups.count > 1 {
            let gaps = (1..<groups.count).map { centre(groups[$0]) - centre(groups[$0 - 1]) }
            // the nearest pair first; on a tie (within rounding) the earlier one
            guard let least = gaps.min(), least < markerMergeDegrees, let k = gaps.firstIndex(where: { $0 <= least + 1e-9 }) else { break }
            groups[k] += groups[k + 1]; groups.remove(at: k + 1)
        }
        return groups.map { Marker(ids: $0.map(\.id), degrees: centre($0)) }
    }
}

/// The planning light: a soft light moving along the track from the start to the end, 32 degrees long, brightest (30%) in the middle and
/// 0 at each end. One trip is `PlanningIndicator.period` seconds.
enum PlanningLight {
    static let lengthDegrees = 32.0
    static let peak = 0.30
    /// Opacity along the light's own length, 0 at its tail, `peak` in the middle, 0 at its head.
    static func opacity(at f: Double) -> Double { peak * (1 - abs(2 * min(1, max(0, f)) - 1)) }
    /// The angles the light covers at a point of the trip (0...1), kept on the ring: its head runs from the start to the end.
    static func span(progress p: Double) -> ClosedRange<Double> {
        let start = DayRingGeometry.startDegrees, end = start + DayRingGeometry.sweep
        let head = start + (end - start) * min(1, max(0, p))
        return max(start, head - lengthDegrees)...head
    }
}

/// The ring's colours, from the mock. The app is dark; night is its own, dimmer set. `light` is the mock's light theme, for reference
/// renders only (the app has no light appearance yet).
struct RingPalette: Equatable {
    var bg: Color, track: Color, nap: Color, napNow: Color, lavender: Color, zone: Color, mint: Color
    var sunInk: Color, sunset: Color, text: Color, dim: Color, faint: Color, sand: Color, chipBg: Color
    /// Diapers on the ring: peach.
    var diaper: Color
    /// A "…" marker that mixes feeds and diapers: white by day, dark ink in the light theme, the knob colour at night.
    var mixedGroup: Color
    /// The palette's coral (alarm red). Not used for overdue any more: see `overdue`.
    var coral: Color
    /// Overdue (a put-down past its down-by, a feed 15 minutes late, asleep past must-wake): a calm warm amber-orange, muted by night.
    var overdue: Color

    /// The zone bar's gradient: lavender to rose, in this palette's own tones.
    var zoneBarColors: [Color] { [lavender.opacity(0.55), lavender.opacity(0.9), sunset.opacity(0.9)] }

    private static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }
    static let day = RingPalette(bg: hex(0x0E1030), track: hex(0xB5ABF7, 0.11), nap: hex(0x8F85E6), napNow: hex(0xC3BBFF),
                                 lavender: hex(0xB5ABF7), zone: hex(0xE6D1A8), mint: hex(0x93DCC4), sunInk: hex(0xFCD466), sunset: hex(0xFA9454),
                                 text: hex(0xF0F0FC), dim: hex(0xC4C8F5), faint: hex(0x7C7FB0), sand: hex(0xE6D1A8), chipBg: hex(0x0E1030, 0.68),
                                 diaper: hex(0xF2B48C), mixedGroup: hex(0xFFFFFF), coral: hex(0xFF6B66),
                                 overdue: hex(0xF59342))
    static let night = RingPalette(bg: hex(0x05060E), track: hex(0x7A70B8, 0.10), nap: hex(0x4F4790), napNow: hex(0x7F74C4),
                                   lavender: hex(0x968AE0), zone: hex(0xA8946F), mint: hex(0x5E9484), sunInk: hex(0xB89648), sunset: hex(0xA8663F),
                                   text: hex(0xBDB6CC), dim: hex(0x9C96BA), faint: hex(0x55516B), sand: hex(0xA8946F), chipBg: hex(0x05060E, 0.72),
                                   diaper: hex(0xB08A70), mixedGroup: hex(0xD9D2E8), coral: hex(0xC85A56),
                                   overdue: hex(0xCC7D3B))
    static let light = RingPalette(bg: hex(0xF4F1FB), track: hex(0x6E61CC, 0.13), nap: hex(0x8E83E0), napNow: hex(0x5B4EC2),
                                   lavender: hex(0x6E61CC), zone: hex(0xC9973A), mint: hex(0x2E9C7E), sunInk: hex(0xB27C00), sunset: hex(0xE9753A),
                                   text: hex(0x1B1A3A), dim: hex(0x5E5C86), faint: hex(0x8886AB), sand: hex(0x8A6A2B), chipBg: hex(0x6E61CC, 0.10),
                                   diaper: hex(0xC46A2F), mixedGroup: hex(0x1B1A3A), coral: hex(0xD9433E),
                                   overdue: hex(0xAD520E))
}

/// The line glyphs of the anchors and of the feed and diaper badges, drawn around (0, 0) and scaled by `u`.
/// How a predicted feed's ghost is drawn: its glyph (a drop for a breast feed, else a bottle), solid when due or in its window (else dashed and
/// dimmer), and, for the dream feed, a small moon on its rim. Mint while coming, sand while due, the warm amber overdue accent with a halo once overdue.
struct GhostStyle: Equatable {
    enum Glyph: Equatable { case bottle, drop }
    enum Tint: Equatable { case mint, sand, overdue }
    var glyph: Glyph
    var prominent: Bool
    var moon: Bool
    var tint: Tint
    var halo: Bool { tint == .overdue }

    init(_ f: FeedPrediction, now: Date) {
        glyph = f.method == .breast ? .drop : .bottle
        prominent = f.isDueNow || f.isInWindow(now: now)
        moon = f.isDreamFeed
        tint = f.isOverdue ? .overdue : (f.isDueNow ? .sand : .mint)
    }

    func color(in p: RingPalette) -> Color {
        switch tint { case .mint: p.mint; case .sand: p.sand; case .overdue: p.overdue }
    }
}

enum RingGlyphs {
    /// The dream feed's moon: a small filled crescent on the ghost's upper right rim, outside its glyph.
    static func moon(at c: CGPoint, u: CGFloat, badgeRadius r: CGFloat) -> Path {
        let m = CGPoint(x: c.x + r * 0.78, y: c.y - r * 0.78), k = 6 * u
        let outer = Path(ellipseIn: CGRect(x: m.x - k, y: m.y - k, width: 2 * k, height: 2 * k))
        let ic = CGPoint(x: m.x + 0.5 * k, y: m.y - 0.4 * k), ik = 0.82 * k
        return outer.subtracting(Path(ellipseIn: CGRect(x: ic.x - ik, y: ic.y - ik, width: 2 * ik, height: 2 * ik)))
    }
    /// A stir: two short waves, one over the other.
    static func stir(at c: CGPoint, u: CGFloat) -> Path {
        var p = Path()
        for dy in [-2.6, 2.6] {
            let y = c.y + CGFloat(dy) * u
            p.move(to: CGPoint(x: c.x - 6 * u, y: y))
            p.addQuadCurve(to: CGPoint(x: c.x - 2 * u, y: y), control: CGPoint(x: c.x - 4 * u, y: y - 2.4 * u))
            p.addQuadCurve(to: CGPoint(x: c.x + 2 * u, y: y), control: CGPoint(x: c.x, y: y + 2.4 * u))
            p.addQuadCurve(to: CGPoint(x: c.x + 6 * u, y: y), control: CGPoint(x: c.x + 4 * u, y: y - 2.4 * u))
        }
        return p
    }
    /// A settled stir: a small check.
    static func check(at c: CGPoint, u: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: c.x - 4.6 * u, y: c.y + 0.2 * u))
        p.addLine(to: CGPoint(x: c.x - 1.4 * u, y: c.y + 3.4 * u))
        p.addLine(to: CGPoint(x: c.x + 4.8 * u, y: c.y - 3.4 * u))
        return p
    }

    // MARK: Feed and diaper glyphs (revised Option A): line glyphs drawn around the badge's centre, 1.5x the mock's (the diaper 1.42x)

    private static func pt(_ c: CGPoint, _ k: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x * k, y: c.y + y * k) }

    /// The bottle: a cap and a body with rounded corners, outlined.
    static func bottle(at c: CGPoint, u: CGFloat) -> Path {
        let k = 1.5 * u
        var p = Path()
        p.addRect(CGRect(x: c.x - 1.5 * k, y: c.y - 5.6 * k, width: 3 * k, height: 1.9 * k))
        p.move(to: pt(c, k, -2.7, -3.7)); p.addLine(to: pt(c, k, 2.7, -3.7))
        p.addLine(to: pt(c, k, 3.2, -2)); p.addLine(to: pt(c, k, 3.2, 3.3))
        p.addQuadCurve(to: pt(c, k, 1.4, 5.1), control: pt(c, k, 3.2, 5.1))
        p.addLine(to: pt(c, k, -1.4, 5.1))
        p.addQuadCurve(to: pt(c, k, -3.2, 3.3), control: pt(c, k, -3.2, 5.1))
        p.addLine(to: pt(c, k, -3.2, -2)); p.closeSubpath()
        return p
    }

    /// A drop (a breast feed), outlined; `scale` 1 is the badge's glyph size.
    static func drop(at c: CGPoint, u: CGFloat, scale: CGFloat = 1) -> Path {
        let k = 1.5 * u * scale
        var p = Path()
        p.move(to: pt(c, k, 0, -5.6))
        p.addCurve(to: pt(c, k, 3.6, 1.6), control1: pt(c, k, 1.2, -3.6), control2: pt(c, k, 3.6, -1.2))
        p.addArc(center: pt(c, k, 0, 1.6), radius: 3.6 * k, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        p.addCurve(to: pt(c, k, 0, -5.6), control1: pt(c, k, -3.6, -1.2), control2: pt(c, k, -1.2, -3.6))
        p.closeSubpath()
        return p
    }

    /// A diaper: its outline (a waistband and two leg openings), and its marks to fill: a small drop for wet, a dot for dirty, both for both.
    static func diaper(at c: CGPoint, u: CGFloat, kind: DayRingModel.DiaperKind) -> (stroke: Path, fill: Path) {
        let k = 1.42 * u
        var s = Path()
        s.move(to: pt(c, k, -6, -4.2)); s.addLine(to: pt(c, k, 6, -4.2)); s.addLine(to: pt(c, k, 6, -0.6))
        s.addQuadCurve(to: pt(c, k, 2.4, 4.6), control: pt(c, k, 3, 0.6))
        s.addLine(to: pt(c, k, -2.4, 4.6))
        s.addQuadCurve(to: pt(c, k, -6, -0.6), control: pt(c, k, -3, 0.6))
        s.closeSubpath()
        s.move(to: pt(c, k, -6, -2.2)); s.addLine(to: pt(c, k, 6, -2.2))   // the waistband
        var f = Path()
        func dot(_ x: CGFloat) { f.addEllipse(in: CGRect(x: c.x + (x - 1.1) * k, y: c.y + (1.1 - 1.1) * k, width: 2.2 * k, height: 2.2 * k)) }
        func wet(_ x: CGFloat) { f.addPath(drop(at: pt(c, k, x, 1.3), u: u, scale: 0.34 * 1.42 / 1.5)) }
        switch kind {
        case .wet: wet(0)
        case .dirty: dot(0)
        case .both: wet(-1.8); dot(2.0)
        }
        return (s, f)
    }
}