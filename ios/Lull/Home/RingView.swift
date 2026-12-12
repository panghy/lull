import SwiftUI

/// The labeled sleep-zone bar: the window as a gradient, the marks with their times, now, and the time left.
struct ZoneBarView: View {
    let bar: ZoneBarModel
    let now: Date
    var calendar: Calendar = .current
    /// By night the bar wears the night palette (darker, less saturated) instead of being dimmed after the fact.
    var night = false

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
                    Capsule().fill(LinearGradient(colors: night ? RingPalette.night.zoneBarColors : [Theme.lavenderSolid.opacity(0.55), Theme.lavender.opacity(0.9), Color(red: 0.85, green: 0.45, blue: 0.45)],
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
        .accessibilityElement(children: .combine).accessibilityIdentifier("zoneBar")
    }
}
