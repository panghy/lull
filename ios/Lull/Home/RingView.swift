import SwiftUI

/// The labeled sleep-zone bar: the window as a gradient, the marks with their times, now, and the time left.
struct ZoneBarView: View {
    let bar: ZoneBarModel
    let now: Date
    var calendar: Calendar = .current
    /// By night the bar wears the night palette (darker, less saturated) instead of being dimmed after the fact.
    var night = false
    /// "opens in 44 min" above the bar. Off where the bar scrolls under the ring (a short phone with a tall banner): it would peek
    /// half-faded above the pinned section. VoiceOver still hears it in the bar's label.
    var showsTimeLeft = true

    /// "past the limit" is the warm amber overdue accent (the night's own by night); the time left, the text.
    static func timeLeftColor(bar: ZoneBarModel, now: Date, night: Bool) -> Color {
        bar.isPastLimit(now: now) ? (night ? RingPalette.night : RingPalette.day).overdue : Theme.text
    }

    /// The day bar's right end: it flows into the overdue amber of "past the limit".
    static let dayGradientEnd = RingPalette.day.overdue.opacity(0.9)

    /// The night's morning bar in two stages (Option A): muted twilight indigo from the start to the "can wake" place, then, from that
    /// place to the end, the lit morning wake zone from lavender to the warm amber of the morning. Nil: the one-stage bar.
    static func morningStops(bar: ZoneBarModel, night: Bool) -> [SwiftUI.Gradient.Stop]? {
        let slots = bar.slots
        guard let i = bar.litFrom, slots.indices.contains(i) else { return nil }
        let p = night ? RingPalette.night : RingPalette.day
        let lit = slots[i]
        let muted: [SwiftUI.Gradient.Stop] = [.init(color: p.lavender.opacity(0.24), location: 0), .init(color: p.lavender.opacity(0.34), location: 1)]
        // the morning zone starts at the bar's end (a cached bedtime with can wake only): all muted, no sliver of amber
        if lit >= 1 { return muted }
        // the whole bar is the morning zone (a re-settle after can wake): lit from the start
        if lit <= 0 {
            let peak = slots.count > 2 ? slots[1] : 0.5
            return [.init(color: p.lavender.opacity(0.72), location: 0), .init(color: p.lavender.opacity(0.88), location: peak),
                    .init(color: p.sunset.opacity(0.86), location: 1)]
        }
        // the lit zone peaks at the next mark (the ideal), else halfway to the end
        let peak = slots.indices.contains(i + 1) && i + 1 < slots.count - 1 ? slots[i + 1] : (lit + 1) / 2
        return [
            .init(color: p.lavender.opacity(0.24), location: 0),
            .init(color: p.lavender.opacity(0.34), location: lit),
            .init(color: p.lavender.opacity(0.72), location: lit),
            .init(color: p.lavender.opacity(0.88), location: peak),
            .init(color: p.sunset.opacity(0.86), location: 1),
        ]
    }

    /// Wide enough for "12:35 PM" (76), narrower when four labels must still sit side by side.
    static func labelWidth(barWidth: Double, count: Int) -> Double { min(76, barWidth / Double(max(1, count))) }

    /// LUL-139: read outside `.dynamicTypeSize(...Theme.ringTypeLimit)` so the zone bar knows when AX sizing is active and wraps mark labels
    /// onto 2 lines (preserving full wording like "sleepy cues" rather than truncating).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// LUL-139: 2-line mark labels at accessibility sizes so "sleepy cues" wraps cleanly instead of clipping; 1 line at non-AX sizes.
    static func labelLineLimit(for dynamicTypeSize: DynamicTypeSize) -> Int {
        dynamicTypeSize.isAccessibilitySize ? 2 : 1
    }
    /// LUL-139: minimum vertical room for the mark label + clock row (78 pt at AX sizes for 2-line wrapped labels, 40 pt at non-AX sizes).
    static func minLabelRowHeight(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 78 : 40
    }
    static func labelRowHeight(for marks: [ZoneBarModel.Mark], measured: [String: Double], dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let floor = Self.minLabelRowHeight(for: dynamicTypeSize)
        let tallest = marks.compactMap { measured[$0.key] }.max() ?? 0
        return max(floor, CGFloat(tallest))
    }

    /// Each label's own width & height once laid out, by mark (`Mark.key`), so new marks never use an old label's measurements; until then a
    /// label counts as `labelWidth` wide.
    @State private var widths: [String: Double] = [:]
    @State private var heights: [String: Double] = [:]

    /// The widths to lay the labels out with: each mark's measured width, else `fallback`, never more than `fallback`.
    static func widths(for marks: [ZoneBarModel.Mark], measured: [String: Double], fallback: Double) -> [Double] {
        marks.map { min(measured[$0.key] ?? fallback, fallback) }
    }

    /// The bar grows with the text up to the ring's limit: it is already sized to the screen.
    var body: some View { content.dynamicTypeSize(...Theme.ringTypeLimit) }

    @ViewBuilder private var content: some View {
        VStack(spacing: 6) {
            if showsTimeLeft {
                HStack {
                    Spacer()
                    Text(bar.timeLeft(now: now)).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Self.timeLeftColor(bar: bar, now: now, night: night))
                        .accessibilityIdentifier("zoneLeft").layoutProbe("zoneLeft")
                }
            }
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    if let stops = Self.morningStops(bar: bar, night: night) {
                        // the night's morning bar, in two stages: the overnight stretch muted, the morning wake zone lit from "can wake"
                        Rectangle().fill(LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)).frame(height: 10)
                    } else {
                        Rectangle().fill(LinearGradient(colors: night ? RingPalette.night.zoneBarColors : [Theme.lavenderSolid.opacity(0.55), Theme.lavender.opacity(0.9), Self.dayGradientEnd],
                                                      startPoint: .leading, endPoint: .trailing)).frame(height: 10).opacity(0.85)
                    }
                    // ticks and labels share the same fixed places; the knob moves between them by time
                    ForEach(Array(bar.marks.enumerated()), id: \.offset) { i, _ in
                        Rectangle().fill(Theme.text.opacity(0.5)).frame(width: 1.5, height: 16).offset(x: ZoneBarModel.tickX(slot: bar.slots[i], width: w, tickWidth: 1.5))
                    }
                    Circle().fill(.white).frame(width: 20, height: 20).overlay(Circle().stroke(Theme.bg, lineWidth: 3))
                        .offset(x: min(max(w * bar.position(of: now) - 10, 0), w - 20))
                }
                .frame(height: 20)
            }.frame(height: 20)
            // each label is centred under its tick, the end ones aligned with the bar's ends; labels move only when they would touch
            let lineLimit = Self.labelLineLimit(for: dynamicTypeSize)
            let isAX = dynamicTypeSize.isAccessibilitySize
            let rowHeight = Self.labelRowHeight(for: bar.marks, measured: heights, dynamicTypeSize: dynamicTypeSize)
            GeometryReader { g in
                let lw = Self.labelWidth(barWidth: g.size.width, count: bar.marks.count)
                let last = bar.marks.count - 1
                let centers = ZoneBarModel.labelCenters(ticks: bar.slots.map { $0 * g.size.width },
                                                        widths: Self.widths(for: bar.marks, measured: widths, fallback: lw), barWidth: g.size.width)
                // one view per mark (not per place), so a new mark is measured as it appears
                ForEach(Array(bar.marks.enumerated()), id: \.element.key) { i, m in
                    let hAlign: HorizontalAlignment = i == 0 ? .leading : (i == last ? .trailing : .center)
                    let textAlign: TextAlignment = i == 0 ? .leading : (i == last ? .trailing : .center)
                    VStack(alignment: hAlign, spacing: 1) {
                        Text(m.label).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                            .lineLimit(lineLimit)
                            .multilineTextAlignment(textAlign)
                            .minimumScaleFactor(isAX ? 0.85 : 0.8)
                            .fixedSize(horizontal: false, vertical: isAX)
                            .layoutProbe("zoneMark.label.\(i)")
                        let z = Fmt.zoneClock(m.time, calendar: calendar)
                        // "1:10" with a smaller "PM": the suffix is a different size, so one Text of two runs, joined by NBSP
                        (Text(z.main).font(Theme.ui(16, weight: .semibold)) + Text(z.suffix.map { "\u{00A0}" + $0 } ?? "").font(Theme.ui(10, weight: .semibold)))
                            .foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
                            .accessibilityLabel(z.text)
                    }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in
                        widths[m.key] = Double(sz.width)
                        heights[m.key] = Double(sz.height)
                    }
                    .frame(maxWidth: lw)
                    .layoutProbe("zoneMark.\(i)")
                    .position(x: centers[i], y: rowHeight / 2)
                }
            }.frame(height: rowHeight)
        }
        // the marks changed: forget the widths and heights of labels that are gone
        .onChange(of: bar.marks.map(\.key)) { _, keys in
            widths = widths.filter { keys.contains($0.key) }
            heights = heights.filter { keys.contains($0.key) }
        }
        .accessibilityElement(children: .combine).accessibilityLabel(bar.accessibilityLabel(now: now, calendar: calendar)).accessibilityIdentifier("zoneBar")
        .layoutProbe("zoneBar")   // LUL-84: LullTests' layout harness (debug only)
    }
}
