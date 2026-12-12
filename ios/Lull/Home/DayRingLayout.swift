import SwiftUI

/// Where things go on the day ring for one size: pure maths, no drawing. The numbers are the Home v2 mock's, in "mock units" (u):
/// the ring sits in a box 360 u wide and 340 u tall, and u is the box's width divided by 360.
///
/// Angles here are SwiftUI's: 0 at 3 o'clock, increasing clockwise on the screen. The mock counts from 12 o'clock, so its 215 is 125 here.
struct DayRingLayout: Equatable {
    let boxWidth: CGFloat
    init(boxWidth: CGFloat) { self.boxWidth = boxWidth }

    var u: CGFloat { boxWidth / 360 }
    var boxSize: CGSize { CGSize(width: 360 * u, height: 340 * u) }
    /// The ring's centre: 180 u from the top and 160 u from the bottom (the anchor times sit under the ends).
    var center: CGPoint { CGPoint(x: 180 * u, y: 180 * u) }
    /// To the middle of the track.
    var radius: CGFloat { 146 * u }
    var trackWidth: CGFloat { 28 * u }
    /// Sleeps and planned naps are pills inside the track, with 4 u of track showing on each side.
    var pillWidth: CGFloat { 20 * u }
    var windowRadius: CGFloat { 126 * u }
    var labelRadius: CGFloat { 171 * u }
    var anchorRadius: CGFloat { 15 * u }
    /// A feed is a small dot on the track (10 u wide, inside the 28 u track and on top of a 20 u pill); feeds that close merge into a
    /// slightly larger "…" marker.
    var feedDotRadius: CGFloat { 5 * u }
    var feedClusterRadius: CGFloat { 8 * u }
    /// The dark ring cut out around a feed marker, so it reads on top of a sleep pill.
    var feedHaloWidth: CGFloat { 1.5 * u }
    var nowHaloRadius: CGFloat { 10.5 * u }
    var knobRadius: CGFloat { 6.5 * u }
    var runningFeedWidth: CGFloat { 10 * u }
    /// The centre text block: 62% of the box's width, centred on the ring's centre.
    var centerBlockWidth: CGFloat { 0.62 * boxWidth }

    func point(_ a: Angle, radius r: CGFloat) -> CGPoint {
        CGPoint(x: center.x + r * CGFloat(cos(a.radians)), y: center.y + r * CGFloat(sin(a.radians)))
    }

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

    func cappedArc(from a: Angle, to b: Angle, width: CGFloat) -> Path {
        let (s, e) = cappedAngles(from: a, to: b, width: width)
        return arc(from: s, to: e, radius: radius)
    }

    /// A pill between two angles: the outline of the capped arc stroked at the pill's width with round caps.
    func pill(from a: Angle, to b: Angle) -> Path {
        var (s, e) = cappedAngles(from: a, to: b, width: pillWidth)
        if e.degrees - s.degrees < 0.01 { e = .degrees(s.degrees + 0.01) }   // a dot still has an outline
        return arc(from: s, to: e, radius: radius).strokedPath(StrokeStyle(lineWidth: pillWidth, lineCap: .round))
    }

    /// Where a time label goes and how it turns: on the label circle, turned to the tangent, and a further 180 degrees on the lower half
    /// (mock angle 100 to 260) so that none is upside down.
    func labelPlacement(at a: Angle) -> (point: CGPoint, rotation: Angle) {
        var mock = (a.degrees + 90).truncatingRemainder(dividingBy: 360); if mock < 0 { mock += 360 }
        let flipped = mock >= 100 && mock <= 260
        return (point(a, radius: labelRadius), .degrees(flipped ? mock + 180 : mock))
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

    // MARK: Feeds

    struct FeedPoint: Equatable { var id: String; var degrees: Double }
    /// One mark on the ring: a feed's dot, or a "…" marker for feeds that are too close to tell apart (`ids` in time order).
    struct FeedMarker: Equatable {
        var ids: [String]
        var degrees: Double
        var isCluster: Bool { ids.count > 1 }
    }

    private func degrees(_ length: CGFloat) -> Double { Double(length / radius) * 180 / .pi }
    /// Feeds closer than two dot diameters along the track merge.
    var feedMergeDegrees: Double { degrees(4 * feedDotRadius) }
    /// How far from a ring end a marker's centre must be to clear the anchor badge there.
    func feedEndClearance(cluster: Bool) -> Double { degrees(anchorRadius + (cluster ? feedClusterRadius : feedDotRadius) + u) }

    /// The feed markers: each feed is first kept clear of the anchors, then feeds within `feedMergeDegrees` of the previous one join its
    /// group (so a chain of close feeds is one group), until the group would reach more than `maxSpanDegrees` past its first feed: a long
    /// run of cluster feeds is then several markers, each near its own feeds. A group of two or more is one "…" marker at the middle of its span.
    func feedMarkers(_ feeds: [FeedPoint], maxSpanDegrees: Double = .infinity) -> [FeedMarker] {
        let lo = DayRingGeometry.startDegrees, hi = lo + DayRingGeometry.sweep
        func clamp(_ d: Double, cluster: Bool) -> Double {
            let c = feedEndClearance(cluster: cluster)
            return min(max(d, lo + c), hi - c)
        }
        var groups: [[FeedPoint]] = []
        for f in feeds.map({ FeedPoint(id: $0.id, degrees: clamp($0.degrees, cluster: false)) }).sorted(by: { $0.degrees < $1.degrees }) {
            if let g = groups.last, let first = g.first, let last = g.last, f.degrees - last.degrees < feedMergeDegrees, f.degrees - first.degrees <= maxSpanDegrees {
                groups[groups.count - 1].append(f)
            } else { groups.append([f]) }
        }
        return groups.map { g in
            let mid = (g[0].degrees + g[g.count - 1].degrees) / 2
            return FeedMarker(ids: g.map(\.id), degrees: g.count > 1 ? clamp(mid, cluster: true) : mid)
        }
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

/// The ring's colours, from the mock (dark only; night is its own, dimmer set).
struct RingPalette: Equatable {
    var bg: Color, track: Color, trackDone: Color, nap: Color, napNow: Color, lavender: Color, zone: Color, mint: Color
    var sunInk: Color, sunset: Color, knob: Color, text: Color, dim: Color, faint: Color, sand: Color, chipBg: Color

    /// The zone bar's gradient: lavender to rose, in this palette's own tones.
    var zoneBarColors: [Color] { [lavender.opacity(0.55), lavender.opacity(0.9), sunset.opacity(0.9)] }

    private static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }
    static let day = RingPalette(bg: hex(0x0E1030), track: hex(0xB5ABF7, 0.11), trackDone: hex(0xB5ABF7, 0.09), nap: hex(0x8F85E6), napNow: hex(0xC3BBFF),
                                 lavender: hex(0xB5ABF7), zone: hex(0xE6D1A8), mint: hex(0x93DCC4), sunInk: hex(0xFCD466), sunset: hex(0xFA9454),
                                 knob: hex(0xFFFFFF), text: hex(0xF0F0FC), dim: hex(0xA8ABD6), faint: hex(0x7C7FB0), sand: hex(0xE6D1A8), chipBg: hex(0xB5ABF7, 0.12))
    static let night = RingPalette(bg: hex(0x05060E), track: hex(0x7A70B8, 0.10), trackDone: hex(0x7A70B8, 0.08), nap: hex(0x4F4790), napNow: hex(0x7F74C4),
                                   lavender: hex(0x7A70B8), zone: hex(0xA8946F), mint: hex(0x5E9484), sunInk: hex(0xB89648), sunset: hex(0xA8663F),
                                   knob: hex(0xD9D2E8), text: hex(0xBDB6CC), dim: hex(0x77728F), faint: hex(0x55516B), sand: hex(0xA8946F), chipBg: hex(0x7A70B8, 0.09))
}

/// The line glyphs of the anchors, from the mock's SVG paths, drawn around (0, 0) and scaled by `u`.
enum RingGlyphs {
    /// The sun: a filled disc and eight rays.
    static func sun(at c: CGPoint, u: CGFloat) -> (fill: Path, stroke: Path) {
        var fill = Path(); fill.addEllipse(in: CGRect(x: c.x - 3.4 * u, y: c.y - 3.4 * u, width: 6.8 * u, height: 6.8 * u))
        var s = Path()
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) { s.move(to: CGPoint(x: c.x + x1 * u, y: c.y + y1 * u)); s.addLine(to: CGPoint(x: c.x + x2 * u, y: c.y + y2 * u)) }
        line(0, -8.2, 0, -9.8); line(0, 8.2, 0, 9.8); line(-8.2, 0, -9.8, 0); line(8.2, 0, 9.8, 0)
        line(-5.8, -5.8, -6.9, -6.9); line(5.8, -5.8, 6.9, -6.9); line(-5.8, 5.8, -6.9, 6.9); line(5.8, 5.8, 6.9, 6.9)
        return (fill, s)
    }
    /// The sunset: a filled half disc on the horizon, two lines under it and three rays above.
    static func sunset(at c: CGPoint, u: CGFloat) -> (fill: Path, stroke: Path) {
        var fill = Path()
        fill.addArc(center: CGPoint(x: c.x, y: c.y + 1.5 * u), radius: 5 * u, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        fill.closeSubpath()
        var s = Path()
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) { s.move(to: CGPoint(x: c.x + x1 * u, y: c.y + y1 * u)); s.addLine(to: CGPoint(x: c.x + x2 * u, y: c.y + y2 * u)) }
        line(-8.5, 1.5, 8.5, 1.5); line(-5.5, 5.3, 5.5, 5.3)
        line(0, -6.2, 0, -8); line(-6, -3.8, -7.2, -5); line(6, -3.8, 7.2, -5)
        return (fill, s)
    }
}
