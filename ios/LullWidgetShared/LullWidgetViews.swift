import SwiftUI
import WidgetKit

/// The faces of the Home Screen and Lock Screen widgets. Shared with the app so its tests can draw the real views; the widget extension
/// only adds the timelines and the container backgrounds. Running numbers are native timers (`Text(timerInterval:)`,
/// `ProgressView(timerInterval:)`): nothing reloads each minute.
///
/// Privacy: the baby's name, the target clock times, the feed and day lines and the Lock Screen circular timer are `.privacySensitive()`,
/// so a locked phone and the Always-On display redact them; the phase word stays. The circular and inline Lock Screen faces never carry
/// a name, and read `redactionReasons` so VoiceOver drops the target time too.

/// The colours for the rendering mode: the app's night-calm palette in full colour, the system's tint when the Home Screen is tinted or
/// the Lock Screen is vibrant.
struct WidgetInk {
    var accented: Bool
    var primary: Color { accented ? .primary : LullPalette.text }
    var secondary: Color { accented ? .secondary : LullPalette.dim }
    var faint: Color { accented ? .secondary : LullPalette.faint }
    var pill: Color { accented ? Color.primary.opacity(0.18) : LullPalette.pill }
    var onAccent: Color { accented ? .black : LullPalette.onAccent }
    func accent(_ d: WidgetDisplay) -> Color { accented ? .primary : d.tint.color }
    func clockColor(_ d: WidgetDisplay) -> Color { accented ? .primary : (d.tint == .overdue ? d.tint.color : LullPalette.text) }

    init(_ mode: WidgetRenderingMode) { accented = mode != .fullColor }
}

extension WidgetDisplay {
    /// One sentence for VoiceOver: phase, then the running time's target.
    /// `includingTarget` is false under privacy redaction: the clock time is as private as the name.
    func spoken(includingName: Bool, includingTarget: Bool = true) -> String {
        var parts: [String] = []
        if includingName, let babyName { parts.append(babyName) }
        // LUL-79: no number is read here, so "Nap soon", not a bare "Nap in"
        parts.append(LullActivityPresentation.withoutNumber(phaseLabel))
        if includingTarget, let targetLabel { parts.append(targetLabel) }
        return parts.joined(separator: ". ")
    }
}

/// The circadian sky behind a Home Screen widget: amber by day, warm sand in the cue zone, twilight indigo asleep, deep twilight when
/// there is nothing to show. Only in full colour: a tinted Home Screen draws its own.
struct LullWidgetBackdrop: View {
    let display: WidgetDisplay
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        if mode == .fullColor {
            ZStack {
                LullPalette.bg
                RadialGradient(colors: [glow.opacity(0.55), glow.opacity(0.0)], center: .topTrailing, startRadius: 4, endRadius: 260)
            }
        } else {
            Color.clear
        }
    }

    private var glow: Color {
        switch display.kind {
        case .asleep: LullPalette.hex(0x4B4FB8)
        case .feeding: LullPalette.hex(0x2F8F78)
        case .putDown: display.tint == .overdue ? LullPalette.hex(0xB9601F) : (display.tint == .sand ? LullPalette.hex(0xB08A4A) : LullPalette.hex(0xC9942E))
        case .awake: LullPalette.hex(0xC9942E)
        case .stale, .empty: LullPalette.hex(0x2A2C6B)
        }
    }
}

/// The hero glance of both Home Screen sizes: who, what phase, the running timer, the zone bar and its target.
struct LullWidgetHero: View {
    let display: WidgetDisplay
    var compactTimer = false
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        let ink = WidgetInk(mode)
        let redacted = redaction.contains(.privacy)
        Group { content(ink) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(display.spoken(includingName: !redacted, includingTarget: !redacted))
    }

    @ViewBuilder private func content(_ ink: WidgetInk) -> some View {
        if display.kind == .empty || display.kind == .stale {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: display.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(ink.accent(display)).widgetAccentable()
                Spacer(minLength: 0)
                Text(display.phaseLabel).font(LullActivityFont.display(28, .semibold, relativeTo: .title)).foregroundStyle(ink.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let t = display.targetLabel {
                    Text(t).font(LullActivityFont.ui(13, .medium)).foregroundStyle(ink.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    if ink.accented { Circle().fill(Color.primary).frame(width: 8, height: 8).widgetAccentable() } else { LullBabyDot(index: display.colorIndex) }
                    Text(display.babyName ?? "Baby").font(LullActivityFont.ui(13, .medium)).foregroundStyle(ink.secondary).lineLimit(1)
                        .privacySensitive()
                    Spacer(minLength: 4)
                    Image(systemName: display.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(ink.accent(display)).widgetAccentable()
                }
                Spacer(minLength: 4)
                Text(display.phaseLabel).font(LullActivityFont.ui(13, .medium)).foregroundStyle(ink.secondary).lineLimit(1)
                LullActivityClockText(clock: display.clock, countdownFrom: display.countdownStart)
                    .font(LullActivityFont.display(compactTimer ? 30 : 34, .semibold, relativeTo: .largeTitle))
                    .foregroundStyle(ink.clockColor(display))
                    .widgetAccentable()
                    .lineLimit(1).minimumScaleFactor(0.55)
                if let e = display.elapsed {
                    // LUL-70: "Awake 2 hr, 5 min", ticked by the system
                    LullElapsedText.text(e).font(LullActivityFont.ui(12, .medium)).foregroundStyle(ink.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                Spacer(minLength: 6)
                // LUL-79: no end, no bar: the target line moves up into its place
                if display.track.showsBar { LullZoneBar(track: display.track, tint: ink.accent(display), height: 3.5).widgetAccentable() }
                Text(display.targetLabel ?? " ").font(LullActivityFont.ui(12, .medium)).foregroundStyle(ink.secondary).lineLimit(1)
                    .padding(.top, display.track.showsBar ? 5 : 0).privacySensitive()
            }
        }
    }
}

struct LullHomeSmallView: View {
    let display: WidgetDisplay
    var body: some View {
        LullWidgetHero(display: display)
    }
}

struct LullHomeMediumView: View {
    let display: WidgetDisplay
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let ink = WidgetInk(mode)
        let links = WidgetLinks(babyId: display.babyId ?? "")
        GeometryReader { g in
            let single = display.kind == .empty || display.kind == .stale
            let gap: CGFloat = 25   // the divider and the air around it
            let left = single ? g.size.width : max(0, g.size.width - gap) * 0.52
            HStack(spacing: 0) {
                LullWidgetHero(display: display, compactTimer: true)
                    .frame(width: left)
                if !single {
                    Rectangle().fill(ink.faint.opacity(0.35)).frame(width: 1).padding(.vertical, 4).padding(.horizontal, 12)
                    VStack(spacing: 8) {
                        infoCard(ink)
                        pills(ink, links: links)
                    }
                    .frame(width: max(0, g.size.width - gap - left))
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func infoCard(_ ink: WidgetInk) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "drop.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.accented ? ink.primary : LullPalette.mint)
                Text(display.feedLine ?? "No feed logged yet").font(LullActivityFont.ui(12, .medium)).foregroundStyle(ink.primary).lineLimit(1).minimumScaleFactor(0.8)
            }
            if let next = display.nextFeed { Text(next).font(LullActivityFont.ui(12)).foregroundStyle(ink.secondary).lineLimit(1).minimumScaleFactor(0.78) }
            Text(display.daySummary ?? "No naps yet today").font(LullActivityFont.ui(12)).foregroundStyle(ink.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ink.accented ? Color.primary.opacity(0.10) : Color.white.opacity(0.07)))
        .privacySensitive()
    }

    /// A round Feed button, then the primary capsule (Woke up / Asleep) across all the width left: neither label is squeezed.
    @ViewBuilder private func pills(_ ink: WidgetInk, links: WidgetLinks) -> some View {
        HStack(spacing: 8) {
            if let feed = links.feed { feedButton(feed, ink: ink) }
            if display.isAsleep {
                if let up = links.baby { primaryPill("Woke up", url: up, label: "Open Lull: woke up", ink: ink) }
            } else if let sleep = links.sleep {
                primaryPill("Asleep", url: sleep, label: "Open Lull: log sleep", ink: ink)
            }
        }
    }

    private func feedButton(_ url: URL, ink: WidgetInk) -> some View {
        Link(destination: url) {
            Image(systemName: "drop.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ink.primary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(ink.pill))
                .contentShape(Circle())
        }
        .accessibilityLabel("Log a feed")
    }

    private func primaryPill(_ title: String, url: URL, label: String, ink: WidgetInk) -> some View {
        Link(destination: url) {
            Text(title)
                .font(LullActivityFont.ui(14, .semibold, relativeTo: .subheadline))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(ink.onAccent)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Capsule().fill(ink.accent(display)))
                .widgetAccentable(true)
                .contentShape(Capsule())
        }
        .accessibilityLabel(label)
    }
}

extension WidgetDisplay {
    /// "Next ~4:30p": the next predicted feed, when the plan has one.
    var nextFeed: String? { nextFeedLine }
}

// MARK: Lock Screen

struct LullLockCircularView: View {
    let display: WidgetDisplay
    @Environment(\.redactionReasons) private var redaction
    /// The moment the gauge is drawn for (the timeline entry's date): the arc is that far along the phase's window.
    var date: Date = .now

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            Gauge(value: display.progress(at: date)) { EmptyView() } currentValueLabel: {
                VStack(spacing: 0) {
                    Image(systemName: display.symbol).font(.system(size: 12, weight: .semibold)).widgetAccentable()
                    if display.kind == .empty || display.kind == .stale {
                        Text("Open").font(.system(size: 9, weight: .semibold, design: .default)).lineLimit(1)
                    } else {
                        // a timer text fills the width it is offered and leans left: centre it in the ring
                        LullActivityClockText(clock: display.clock, countdownFrom: display.countdownStart)
                            .font(.system(size: 10, weight: .semibold, design: .default)).lineLimit(1).minimumScaleFactor(0.5)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .privacySensitive()
                    }
                }
                .padding(.horizontal, 4)
                .multilineTextAlignment(.center)
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(display.spoken(includingName: false, includingTarget: !redaction.contains(.privacy)))
    }
}

struct LullLockRectangularView: View {
    let display: WidgetDisplay
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        if display.kind == .empty || display.kind == .stale {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) { Image(systemName: display.symbol).widgetAccentable(); Text("Lull").font(.system(size: 12, weight: .semibold, design: .default)) }
                Text(display.phaseLabel).font(.system(size: 17, weight: .semibold, design: .default)).lineLimit(1)
                Text(display.targetLabel ?? "").font(.system(size: 11, weight: .regular, design: .default)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: display.symbol).font(.system(size: 11, weight: .semibold)).widgetAccentable()
                    Text(display.phaseLabel).font(.system(size: 12, weight: .semibold, design: .default)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(display.babyName ?? "Baby").font(.system(size: 11, weight: .regular, design: .default)).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    LullActivityClockText(clock: display.clock, countdownFrom: display.countdownStart)
                        .font(.system(size: 20, weight: .bold, design: .default)).lineLimit(1).minimumScaleFactor(0.6)
                        .widgetAccentable()
                    Text(display.targetLabel ?? "").font(.system(size: 11, weight: .regular, design: .default)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        .privacySensitive()
                }
                if let e = display.elapsed {
                    // LUL-70: the third line is the elapsed time, in place of the zone bar
                    LullElapsedText.text(e).font(.system(size: 11, weight: .medium, design: .default)).lineLimit(1).minimumScaleFactor(0.8)
                        .privacySensitive()
                } else if display.track.showsBar {
                    LullZoneBar(track: display.track, tint: .primary, height: 3).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(display.spoken(includingName: !redaction.contains(.privacy), includingTarget: !redaction.contains(.privacy)))
        }
    }
}

struct LullLockInlineView: View {
    let display: WidgetDisplay
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        if display.kind == .empty || display.kind == .stale {
            Label("Open Lull", systemImage: display.symbol)
        } else {
            Label {
                let prefixes = display.inlineElapsedPrefixes(redacted: redaction.contains(.privacy))
                if let e = display.elapsed, !prefixes.isEmpty {
                    // LUL-70: "Nap 3:35p · awake 2 hr, 5 min"; too long, "Awake 2 hr, 5 min"
                    ViewThatFits(in: .horizontal) {
                        ForEach(prefixes, id: \.self) { lead in Text(lead) + Fmt.elapsedText(since: e.since) }
                    }
                } else if let end = display.clockDate, display.hasRunningClock {
                    Text("\(display.phaseLabel) · ") + Text(timerInterval: display.inlineRange(end: end), countsDown: display.countsDown, showsHours: true)
                } else {
                    Text(LullActivityPresentation.withoutNumber(display.phaseLabel))
                }
            } icon: {
                Image(systemName: display.symbol)
            }
            .accessibilityLabel(display.spoken(includingName: false, includingTarget: !redaction.contains(.privacy)))
        }
    }
}
