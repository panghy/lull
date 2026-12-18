import SwiftUI
import WidgetKit

/// The Watch face complication: a phase icon and one running time, nothing that names the baby. It reads only the zero-PII
/// `ComplicationSnapshot` from the Watch-local App Group.
struct LullComplicationEntry: TimelineEntry {
    let date: Date
    let snapshot: ComplicationSnapshot?
}

struct LullComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> LullComplicationEntry {
        LullComplicationEntry(date: .now, snapshot: ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: Date().addingTimeInterval(-1500), phaseLabel: "Asleep", updatedAt: .now,
                                                                                                  tint: .asleep, trackStart: Date().addingTimeInterval(-1500), trackEnd: Date().addingTimeInterval(1500)))
    }

    func getSnapshot(in context: Context, completion: @escaping (LullComplicationEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : LullComplicationEntry(date: .now, snapshot: ComplicationStore().load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LullComplicationEntry>) -> Void) {
        let now = Date()
        let snapshot = ComplicationStore().load()
        // One entry per minute for the next hour (the always-on compact timer), then a stretched tail to the end of the track so the arc, orb and corner gauge advance; the Watch app reloads on every change.
        let entries = ComplicationTimeline.entryDates(now: now, snapshot: snapshot).map { LullComplicationEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(ComplicationTimeline.refreshDate(now: now, snapshot: snapshot))))
    }
}

/// Lull's phase gradients (sRGB constants matching the app palette).
private extension ComplicationTint {
    var colors: [Color] {
        switch self {
        case .awake: [Color(hex: 0x93DCC4), Color(hex: 0xE6D1A8)]
        case .cue: [Color(hex: 0xFCD466), Color(hex: 0xF59342)]
        case .asleep: [Color(hex: 0xB5ABF7), Color(hex: 0x8378E0)]
        case .overdue: [Color(hex: 0xF59342), Color(hex: 0xFF6B66)]
        case .feeding: [Color(hex: 0xE6D1A8), Color(hex: 0xE6D1A8)]
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

struct LullComplicationView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.isLuminanceReduced) private var reduced
    let entry: LullComplicationEntry

    private var snapshot: ComplicationSnapshot? { entry.snapshot }
    private var full: Bool { renderingMode == .fullColor }
    private var tint: ComplicationTint { snapshot?.tint ?? .awake }
    private var gradient: LinearGradient { LinearGradient(colors: tint.colors, startPoint: .leading, endPoint: .trailing) }
    /// Follows the arc itself: start colour at the arc's start, end colour at its far end, whatever the rotation.
    private var arcGradient: AngularGradient {
        AngularGradient(colors: tint.colors, center: .center, startAngle: .degrees(0), endAngle: .degrees(ComplicationLayout.arcSweepDegrees))
    }
    private var progress: Double? { snapshot?.progress(at: entry.date) }
    private var accent: Color { full ? tint.colors[0] : .white }

    var body: some View {
        switch family {
        case .accessoryCorner: corner
        default: circular
        }
    }

    // MARK: circular: the 230 degree horizon arc

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            if full && !reduced {
                RadialGradient(colors: [tint.colors[0].opacity(0.22), Color(hex: 0x0D0E1F).opacity(0.0)], center: .top, startRadius: 0, endRadius: 40)
                    .clipShape(Circle())
            }
            arc
            VStack(spacing: 0) {
                glyph.font(.system(size: 10, weight: .semibold))
                timer
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(ComplicationLayout.timerMinimumScale)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, ComplicationLayout.timerHorizontalInset)
                if showsMouth { Text(snapshot?.mouthLabel ?? "LULL")
                    .font(.system(size: ComplicationLayout.mouthFontSize, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.75).lineLimit(1)
                    .foregroundStyle(accent.opacity(reduced ? 0.7 : 1))
                    .widgetAccentable()
                    .padding(.horizontal, 8)
                    .padding(.top, 1) }
            }
            .padding(.top, 1)
        }
    }

    /// The empty state already says "Lull" in the timer slot, so the mouth stays clear rather than repeating it.
    private var showsMouth: Bool {
        guard let snapshot else { return false }
        return !(snapshot.targetDate == nil && snapshot.phaseLabel.caseInsensitiveCompare(snapshot.mouthLabel) == .orderedSame)
    }

    private var arc: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let inset = ComplicationLayout.arcLineWidth / 2 + 1
            let sweep = ComplicationLayout.arcSweepDegrees / 360
            // trim starts at 3 o'clock; rotate so the 230 degree sweep is centred on the top (-115 to +115 around 12 o'clock)
            let rotation = -90 - ComplicationLayout.arcSweepDegrees / 2
            let style = StrokeStyle(lineWidth: ComplicationLayout.arcLineWidth, lineCap: .round)
            ZStack {
                Circle().trim(from: 0, to: sweep).stroke(Color.white.opacity(0.14), style: style)
                if let p = progress {
                    if p > 0 {
                        Circle().trim(from: 0, to: sweep * p)
                            .stroke(full ? AnyShapeStyle(arcGradient) : AnyShapeStyle(Color.white), style: style)
                            .widgetAccentable()
                    }
                } else {
                    Circle().trim(from: 0, to: sweep)
                        .stroke(tint == .overdue ? (full ? AnyShapeStyle(arcGradient) : AnyShapeStyle(Color.white)) : AnyShapeStyle(accent.opacity(0.25)), style: style)
                        .widgetAccentable()
                }
            }
            .rotationEffect(.degrees(rotation))
            .padding(inset)
            .frame(width: side, height: side)
            .overlay { if let p = progress { orb(progress: p, side: side - inset * 2) } }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func orb(progress p: Double, side: CGFloat) -> some View {
        let angle = (-ComplicationLayout.arcSweepDegrees / 2 + ComplicationLayout.arcSweepDegrees * p) * .pi / 180
        let r = side / 2
        return Circle().fill(Color.white)
            .overlay(Circle().stroke(accent, lineWidth: ComplicationLayout.orbStroke))
            .frame(width: ComplicationLayout.orbDiameter, height: ComplicationLayout.orbDiameter)
            .offset(x: r * sin(angle), y: -r * cos(angle))
            .widgetAccentable()
    }

    // MARK: corner: glyph and timer inside, the gauge along the bezel

    @ViewBuilder private var corner: some View {
        let content = VStack(spacing: 0) {
            glyph.font(.system(size: 10, weight: .semibold))
            timer
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .minimumScaleFactor(ComplicationLayout.cornerTimerMinimumScale)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        if let p = progress {
            content.widgetLabel {
                Gauge(value: p, in: 0...1) { Text(snapshot?.mouthLabel ?? "Lull") }
                    .tint(full ? gradient : LinearGradient(colors: [.white], startPoint: .leading, endPoint: .trailing))
                    .widgetAccentable()
            }
        } else {
            content.widgetLabel { Text(snapshot?.mouthLabel ?? "Open").widgetAccentable() }
        }
    }

    private var glyph: some View {
        Image(systemName: snapshot?.phaseIcon ?? "moon.stars.fill")
            .foregroundStyle(accent)
            .widgetAccentable()
    }

    @ViewBuilder private var timer: some View {
        if let target = snapshot?.targetDate {
            if reduced {
                Text(ComplicationFormatter.reducedTimer(target: target, now: entry.date)).foregroundStyle(.white)
            } else {
                Text(target, style: .timer).foregroundStyle(.white)
            }
        } else {
            Text(snapshot?.phaseLabel ?? "Lull").foregroundStyle(.white)
        }
    }
}

struct LullComplication: Widget {
    static let kind = "baby.lull.app.watch.phase"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: LullComplicationProvider()) { entry in
            LullComplicationView(entry: entry)
                .containerBackground(.black, for: .widget)
                .widgetURL(URL(string: "lull://watch/now"))
        }
        .configurationDisplayName("Lull")
        .description("Asleep or awake, and for how long. No names on the watch face.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

@main
struct LullWatchWidgetsBundle: WidgetBundle {
    var body: some Widget { LullComplication() }
}
