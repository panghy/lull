import SwiftUI

/// The day ring: wake-up (sun, with its time) to bedtime (sunset, with its time) on 270 degrees. Past naps are solid, planned naps
/// dotted capsules with a start time, feeds are icons (a running feed has a green tail to now), now is a marker.
struct RingView: View {
    let events: [EventDTO]
    let plan: PlanDTO?
    let now: Date
    let phase: HomeModel.Phase
    var calendar: Calendar = .current
    /// The plan row of the nap he is in (not drawn as a plan), and the point he should wake by (the sleep is drawn up to it, lighter).
    var openSleepRowID: String?
    var wakeBy: Date?

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2 - 6)
            let r = side / 2 - 34
            let g = DayRingGeometry.make(events: events, plan: plan, now: now, calendar: calendar)
            let angle: (Date) -> Angle = { .degrees(g.degrees(at: $0)) }
            let arc: (Date, Date, CGFloat) -> Path = { a, b, radius in
                var p = Path()
                p.addArc(center: c, radius: radius, startAngle: angle(a), endAngle: angle(max(a, b)), clockwise: false)
                return p
            }
            let point: (Date, CGFloat) -> CGPoint = { t, radius in
                let a = angle(t).radians
                return CGPoint(x: c.x + radius * CGFloat(cos(a)), y: c.y + radius * CGFloat(sin(a)))
            }
            let labelFont = Theme.ui(11, weight: .medium)
            let green = Color(red: 0.45, green: 0.85, blue: 0.7)

            // the track, and the part of the day already passed, brighter
            ctx.stroke(arc(g.start, g.end, r), with: .color(.white.opacity(0.08)), style: StrokeStyle(lineWidth: 14, lineCap: .round))
            if now > g.start { ctx.stroke(arc(g.start, min(now, g.end), r), with: .color(.white.opacity(0.17)), style: StrokeStyle(lineWidth: 14, lineCap: .round)) }

            // labels: a start time near each nap, upright, and never two close together
            var labels: [(Date, String, Color)] = []

            // planned naps: dotted capsules with a start time (not the nap he is in)
            for cap in DayRingGeometry.plannedNaps(plan: plan, now: now, excluding: openSleepRowID) where cap.start < g.end {
                ctx.stroke(arc(cap.start, min(cap.end, g.end), r), with: .color(Theme.lavender.opacity(0.75)),
                           style: StrokeStyle(lineWidth: 14, lineCap: .round, dash: [1, 7]))
                labels.append((cap.start, "~" + Fmt.clock(cap.start, calendar: calendar), Theme.lavender))
            }
            // logged sleeps: solid; the one in progress is drawn on to its should-wake point, lighter
            for e in events where e.type == EventKind.sleep && !e.deleted && e.start >= g.start.addingTimeInterval(-3600) && e.start < g.end {
                let end = e.end ?? now
                ctx.stroke(arc(max(e.start, g.start), min(end, g.end), r), with: .color(Theme.lavenderSolid.opacity(0.95)),
                           style: StrokeStyle(lineWidth: 14, lineCap: .round))
                if e.end == nil, let by = wakeBy, by > now {
                    ctx.stroke(arc(now, min(by, g.end), r), with: .color(Theme.lavenderSolid.opacity(0.35)), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                }
                if e.end != nil { labels.append((e.start, Fmt.clock(e.start, calendar: calendar), Theme.textDim)) }
            }
            let shown = Set(RingLabels.visible(labels.map(\.0)))
            for (t, text, color) in labels where shown.contains(t) {
                var p = point(t, r + 28)
                p.x = min(max(p.x, 22), size.width - 22)   // a label at the side of the ring stays on the screen
                ctx.draw(Text(text).font(labelFont).foregroundColor(color), at: p)
            }
            // feeds: icons; a running feed has a tail
            for m in DayRingGeometry.feedMarks(events: events, now: now) where m.at >= g.start && m.at <= g.end {
                if let tail = m.tailEnd { ctx.stroke(arc(m.at, min(tail, g.end), r), with: .color(green), style: StrokeStyle(lineWidth: 5, lineCap: .round)) }
                let p = point(m.at, r + 1)
                let dot = CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20)
                ctx.fill(Path(ellipseIn: dot), with: .color(Theme.bg))
                ctx.stroke(Path(ellipseIn: dot), with: .color(green), lineWidth: 2)
                ctx.draw(Text(Image(systemName: m.isBreast ? "heart.fill" : "drop.fill")).font(.system(size: 9)).foregroundColor(green), at: p)
            }
            // now
            let np = point(min(max(now, g.start), g.end), r)
            let nowDot = CGRect(x: np.x - 8, y: np.y - 8, width: 16, height: 16)
            ctx.fill(Path(ellipseIn: nowDot), with: .color(.white))
            ctx.stroke(Path(ellipseIn: nowDot), with: .color(Theme.bg), lineWidth: 3)
            // anchors with their times: wake-up and bedtime by day; bedtime and the morning at night. A guess has a "~".
            let a0 = point(g.start, r + 4), a1 = point(g.end, r + 4)
            let startIcon = g.isNight ? "moon.fill" : "sun.max.fill", endIcon = g.isNight ? "sunrise.fill" : "sunset.fill"
            let startColor = g.isNight ? Theme.lavender : Theme.sun, endColor = g.isNight ? Theme.sun : Theme.sunset
            ctx.draw(Text(Image(systemName: startIcon)).font(.system(size: 22)).foregroundColor(startColor), at: a0.offset(dx: -4, dy: 22))
            ctx.draw(Text((g.startIsGuess ? "~" : "") + Fmt.clockAmPm(g.start, calendar: calendar).uppercased()).font(Theme.ui(13, weight: .semibold)).foregroundColor(startColor), at: a0.offset(dx: -4, dy: 46))
            ctx.draw(Text(Image(systemName: endIcon)).font(.system(size: 22)).foregroundColor(endColor), at: a1.offset(dx: 4, dy: 22))
            ctx.draw(Text((g.endIsGuess ? "~" : "") + Fmt.clockAmPm(g.end, calendar: calendar).uppercased())
                .font(Theme.ui(13, weight: .semibold)).foregroundColor(endColor), at: a1.offset(dx: 4, dy: 46))
        }
        .accessibilityHidden(true)
    }
}

private extension CGPoint {
    func offset(dx: CGFloat, dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}

/// The labeled sleep-zone bar: the window as a gradient, the marks with their times, now, and the time left.
struct ZoneBarView: View {
    let bar: ZoneBarModel
    let now: Date
    var calendar: Calendar = .current
    /// Title, time left and the bar only: pinned on short screens, where the full bar is below the fold.
    var compact = false

    /// Wide enough for "12:35 PM" (76), narrower when four labels must still sit side by side.
    static func labelWidth(barWidth: Double, count: Int) -> Double { min(76, barWidth / Double(max(1, count))) }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(bar.title).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.textDim)
                Spacer()
                Text(bar.timeLeft(now: now)).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text).accessibilityIdentifier("zoneLeft")
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: [Theme.lavenderSolid.opacity(0.55), Theme.lavender.opacity(0.9), Color(red: 0.85, green: 0.45, blue: 0.45)],
                                                  startPoint: .leading, endPoint: .trailing)).frame(height: 10).opacity(0.85)
                    // ticks and labels share the same fixed places; the knob moves between them by time
                    ForEach(Array(bar.marks.enumerated()), id: \.offset) { i, _ in
                        Rectangle().fill(Theme.text.opacity(0.5)).frame(width: 1.5, height: 16).offset(x: w * bar.slots[i] - 0.75)
                    }
                    Circle().fill(.white).frame(width: 20, height: 20).overlay(Circle().stroke(Theme.bg, lineWidth: 3))
                        .offset(x: min(max(w * bar.position(of: now) - 10, 0), w - 20))
                }
                .frame(height: 20)
            }.frame(height: 20)
            if !compact {
            // each label is centred under its tick (kept inside the bar at the two ends)
                GeometryReader { g in
                    let lw = Self.labelWidth(barWidth: g.size.width, count: bar.marks.count)
                    let centers = bar.labelCenters(width: g.size.width, labelWidth: lw)
                    ForEach(Array(bar.marks.enumerated()), id: \.offset) { i, m in
                        VStack(spacing: 1) {
                            Text(m.label).font(Theme.ui(12)).foregroundStyle(Theme.textDim).lineLimit(1).minimumScaleFactor(0.8)
                            let z = Fmt.zoneClock(m.time, calendar: calendar)
                            // "1:10" with a smaller "PM": the suffix is a different size, so one Text of two runs
                            (Text(z.main).font(Theme.ui(16, weight: .semibold)) + Text(z.suffix.map { " " + $0 } ?? "").font(Theme.ui(10, weight: .semibold)))
                                .foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
                                .accessibilityLabel(z.text)
                        }
                        .frame(width: lw)
                        .position(x: centers[i], y: 20)
                    }
                }.frame(height: 40)
            }
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier(compact ? "zoneBarCompact" : "zoneBar")
    }
}

/// While a plan is being made: a soft light travels along the ring track (never a spinner); under Reduce Motion, a still label in
/// the gap at the bottom of the ring instead. Both say "Updating plan" to VoiceOver.
struct PlanningShimmer: View {
    let metrics: RingMetrics
    let mode: PlanningIndicator.Mode
    @State private var began = Date()

    var body: some View {
        switch mode {
        case .none: EmptyView()
        case .label:
            Text(PlanningIndicator.labelText).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 8)
                .accessibilityIdentifier("updating")
        case .shimmer:
            TimelineView(.animation) { tl in
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2 - 6)
                    let p = PlanningIndicator.progress(at: tl.date, since: began)
                    let mid = DayRingGeometry.startDegrees + DayRingGeometry.sweep * p
                    // a soft head: seven short arcs, brightest in the middle
                    for i in -3...3 {
                        var path = Path()
                        let a0 = mid + Double(i) * 4
                        let lo = max(DayRingGeometry.startDegrees, a0), hi = min(DayRingGeometry.startDegrees + DayRingGeometry.sweep, a0 + 4.5)
                        guard hi > lo else { continue }
                        path.addArc(center: c, radius: metrics.radius, startAngle: .degrees(lo), endAngle: .degrees(hi), clockwise: false)
                        ctx.stroke(path, with: .color(Theme.lavender.opacity(0.32 * (1 - abs(Double(i)) / 4))), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement().accessibilityLabel(PlanningIndicator.labelText).accessibilityIdentifier("updating")
        }
    }
}
