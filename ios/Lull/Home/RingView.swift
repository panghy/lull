import SwiftUI

/// The open day ring: wake-up (sun) to predicted bedtime (sunset). Naps are pills, logged feeds and diapers are badges.
struct RingView: View {
    let events: [EventDTO]
    let plan: PlanDTO?
    let now: Date
    let phase: HomeModel.Phase
    var zone: HomeModel.Zone?

    private let startAngle = 135.0
    private let sweep = 270.0

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = side / 2 - 30
            let (d0, d1) = span()
            func angle(_ t: Date) -> Angle {
                let f = min(1, max(0, t.timeIntervalSince(d0) / max(1, d1.timeIntervalSince(d0))))
                return .degrees(startAngle + sweep * f)
            }
            func arc(_ a: Date, _ b: Date, radius: CGFloat) -> Path {
                var p = Path()
                p.addArc(center: c, radius: radius, startAngle: angle(a), endAngle: angle(max(a, b)), clockwise: false)
                return p
            }
            func point(_ t: Date, radius: CGFloat) -> CGPoint {
                let a = angle(t).radians
                return CGPoint(x: c.x + radius * CGFloat(cos(a)), y: c.y + radius * CGFloat(sin(a)))
            }

            ctx.stroke(arc(d0, d1, radius: r), with: .color(.white.opacity(0.08)), style: StrokeStyle(lineWidth: 14, lineCap: .round))

            // planned (dotted)
            for row in (plan?.rows ?? []) where row.kind == PlanKind.nap && row.likely > now {
                let end = row.likely.addingTimeInterval(65 * 60)
                ctx.stroke(arc(row.likely, end, radius: r), with: .color(Theme.lavender.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 12, lineCap: .round, dash: [1, 7]))
                ctx.draw(Text(Fmt.clock(row.likely)).font(Theme.ui(11)).foregroundColor(Theme.textDim),
                         at: point(row.likely.addingTimeInterval(20 * 60), radius: r + 22))
            }
            // logged sleeps (solid)
            for e in events where e.type == EventKind.sleep && e.start >= d0.addingTimeInterval(-3600) {
                let end = e.end ?? now
                ctx.stroke(arc(max(e.start, d0), min(end, d1), radius: r), with: .color(Theme.lavender),
                           style: StrokeStyle(lineWidth: 14, lineCap: .round))
                if e.end != nil {
                    ctx.draw(Text(Fmt.clock(e.start)).font(Theme.ui(11)).foregroundColor(Theme.textDim),
                             at: point(e.start, radius: r + 22))
                }
            }
            // feeds and diapers inside the ring
            for e in events where [EventKind.breast, EventKind.bottle, EventKind.diaper].contains(e.type) && e.start >= d0 && e.start <= d1 {
                let p = point(e.start, radius: r - 24)
                let color = e.type == EventKind.diaper ? Color(red: 0.55, green: 0.8, blue: 0.95) : Theme.sand
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(color))
            }
            // zone line
            if let z = zone {
                let color = z.intensity > 0.6 ? Theme.coral : Theme.lavender.opacity(0.5 + z.intensity * 0.5)
                ctx.stroke(arc(d0, min(now, d1), radius: r + 10), with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            // now marker
            let np = point(min(max(now, d0), d1), radius: r)
            ctx.fill(Path(ellipseIn: CGRect(x: np.x - 7, y: np.y - 7, width: 14, height: 14)), with: .color(.white))
            ctx.stroke(Path(ellipseIn: CGRect(x: np.x - 7, y: np.y - 7, width: 14, height: 14)), with: .color(Theme.bg), lineWidth: 3)
            // sun and sunset
            ctx.draw(Text(Image(systemName: "sun.max.fill")).font(.system(size: 20)).foregroundColor(Theme.sun), at: point(d0, radius: r + 4).offset(dx: -2, dy: 22))
            ctx.draw(Text(Image(systemName: "sunset.fill")).font(.system(size: 20)).foregroundColor(Theme.sunset), at: point(d1, radius: r + 4).offset(dx: 2, dy: 22))
        }
        .accessibilityHidden(true)
    }

    private func span() -> (Date, Date) {
        let cal = Calendar.current
        // Without a plan day start: the first wake today, else 6:30 today (never a sleep from days ago).
        let d0 = plan?.dayStart
            ?? events.filter { $0.type == EventKind.sleep }.compactMap(\.end).filter { cal.isDate($0, inSameDayAs: now) && $0 <= now }.min()
            ?? cal.date(bySettingHour: 6, minute: 30, second: 0, of: now)!
        let bed = plan?.rows.last(where: { $0.kind == PlanKind.bedtime })?.likely
        var d1 = bed ?? d0.addingTimeInterval(13 * 3600)
        if d1 <= d0.addingTimeInterval(3600) { d1 = d0.addingTimeInterval(13 * 3600) }
        return (d0, d1)
    }
}

private extension CGPoint {
    func offset(dx: CGFloat, dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}

/// The soft zone bar under the ring.
struct ZoneBar: View {
    let zone: HomeModel.Zone
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [Theme.lavender.opacity(0.35), zone.intensity > 0.5 ? Theme.coral : Theme.lavender],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(10, g.size.width * zone.progress))
            }
        }
        .frame(height: 10)
    }
}
