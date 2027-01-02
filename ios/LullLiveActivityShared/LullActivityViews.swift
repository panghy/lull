#if os(iOS)
import AppIntents
import WidgetKit
#endif
import SwiftUI

/// The Live Activity's faces, shared so the app's tests can draw them too. Only native timers move: `Text(timerInterval:)` and
/// `ProgressView(timerInterval:)` keep ticking on the Lock Screen while the card itself is not drawn again.
nonisolated enum LullActivityFont {
    /// Fraunces for the timers and headlines, Inter for the labels, as in the app; both scale with the text size.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold, relativeTo style: Font.TextStyle = .title2) -> Font {
        .custom("Fraunces", size: size, relativeTo: style).weight(weight)
    }
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .subheadline) -> Font {
        .custom("Inter", size: size, relativeTo: style).weight(weight)
    }
}

extension LullActivityPresentation.Tint {
    var color: Color {
        switch self {
        case .lavender: LullPalette.lavender
        case .sand: LullPalette.sand
        case .overdue: LullPalette.overdue
        case .mint: LullPalette.mint
        case .sun: LullPalette.sun
        }
    }
}

/// The running number: count up, count down, or the still feeding time of a paused feed.
struct LullActivityClockText: View {
    /// LUL-116: how count-up elapsed timers render when no `suffix` (`"late"`) is present.
    /// `.minutesOnly` renders live abbreviated minutes-only (`"0 min"`, `"14 min"`, `"1 hr, 5 min"`) on Lock Screen and expanded Dynamic Island;
    /// `.compactMinutesOnly` renders live narrow minutes-only (`"0m"`, `"47m"`, `"1h 5m"`) in the narrow Apple Watch Smart Stack card;
    /// `.digital` keeps `m:ss` / `h:mm:ss` for Watch Now, Home/Lock widgets, and `"6:00 late"` (`LUL-138`).
    nonisolated enum CountUpStyle: Equatable, Sendable { case digital, minutesOnly, compactMinutesOnly }

    let clock: LullActivityPresentation.Clock
    /// The start of the countdown's range (the bar's), so the text does not reserve room for hours it will never show.
    var countdownFrom: Date?
    /// LUL-138: optional qualifier drawn inline beside a count-up timer (e.g. `"late"` past must-wake).
    var suffix: String? = nil
    /// Optional font for `suffix` so e.g. `"6:00 late"` pairs Inter with Fraunces digits.
    var suffixFont: Font? = nil
    /// LUL-116: `.minutesOnly` for Lock Screen and expanded Dynamic Island elapsed timers; `.digital` elsewhere.
    var countUpStyle: CountUpStyle = .digital
    /// How long a count-up runs before it stops: a whole night's sleep (the projection keeps a night's sleep for 18 hours).
    static let countUpSpan: TimeInterval = 18 * 3600
    /// How long a late count-up runs: under ten hours (`0:00:00` max width, exceeding `activeStale` and `morningOverrun`).
    nonisolated static let lateCountUpSpan: TimeInterval = 10 * 3600 - 1

    var body: some View {
        switch clock {
        case .countUp(let from):
            if let suffix {
                let suffixView = suffixFont.map { Text(" " + suffix).font($0) } ?? Text(" " + suffix)
                (Text(timerInterval: from...from.addingTimeInterval(Self.lateCountUpSpan), countsDown: false) + suffixView)
                    .monospacedDigit()
            } else {
                switch countUpStyle {
                case .minutesOnly:
                    Fmt.elapsedMinutesText(since: from).monospacedDigit()
                case .compactMinutesOnly:
                    Fmt.compactElapsedMinutesText(since: from).monospacedDigit()
                case .digital:
                    Text(timerInterval: from...from.addingTimeInterval(Self.countUpSpan), countsDown: false).monospacedDigit()
                }
            }
        case .countDown(let to):
            Text(timerInterval: min(countdownFrom ?? to.addingTimeInterval(-2 * 3600), to)...to, countsDown: true).monospacedDigit()
        case .paused(let seconds):
            switch countUpStyle {
            case .minutesOnly:
                Text(Fmt.elapsedMinutes(TimeInterval(seconds))).monospacedDigit()
            case .compactMinutesOnly:
                Text(Fmt.compactElapsedMinutes(TimeInterval(seconds))).monospacedDigit()
            case .digital:
                Text(Fmt.timer(TimeInterval(seconds))).monospacedDigit()
            }
        case .none:
            EmptyView()
        }
    }
}

/// The zone bar: a native progress over a fixed range on the phase's gradient. LUL-79: nothing when the phase has no end (callers leave it
/// out, so the line under it moves up).
struct LullZoneBar: View {
    let track: LullActivityPresentation.Track
    let tint: Color
    var height: CGFloat = 6

    /// How much of the bar is filled at `date`, 0...1: it fills from the range's start, as `ProgressView(timerInterval:, countsDown: false)`.
    /// LUL-54: a zero-length range (bad data) is empty, never full.
    nonisolated static func filled(_ range: ClosedRange<Date>, at date: Date) -> Double {
        let span = range.upperBound.timeIntervalSince(range.lowerBound)
        return span > 0 ? min(1, max(0, date.timeIntervalSince(range.lowerBound) / span)) : 0
    }

    var body: some View {
        #if os(watchOS)
        // watchOS draws a linear ProgressView at its own ~7 pt and ignores the height: both tracks are drawn here, at exactly `height`.
        switch track {
        case .progress(let range):
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                let done = Self.filled(range, at: ctx.date)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [tint.opacity(0.12), tint.opacity(0.38)], startPoint: .leading, endPoint: .trailing))
                        Capsule().fill(tint).frame(width: max(height, g.size.width * done))
                    }
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
        case .solid:
            EmptyView()
        }
        #else
        switch track {
        case .progress(let range):
            ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .progressViewStyle(.linear)
                .tint(tint)
                .background(Capsule().fill(LinearGradient(colors: [tint.opacity(0.12), tint.opacity(0.38)], startPoint: .leading, endPoint: .trailing)))
                .accessibilityHidden(true)
        case .solid:
            EmptyView()
        }
        #endif
    }
}

/// The baby's colour dot.
struct LullBabyDot: View {
    let index: Int
    var size: CGFloat = 8
    var body: some View { Circle().fill(LullBabyColours.colour(index)).frame(width: size, height: size).accessibilityHidden(true) }
}

#if os(iOS)
/// One of the card's buttons: a dark secondary pill or a filled primary one, equal widths.
struct LullActivityPillButton: View {
    let pill: LullActivityPresentation.Pill

    var body: some View {
        Group {
            if let link = pill.link {
                Link(destination: link) { label }
            } else {
                Button(intent: LullActivityIntent(pill.request)) { label }.buttonStyle(.plain)
            }
        }
        .accessibilityLabel(pill.accessibilityLabel)
    }

    private var label: some View {
        Text(pill.title)
            .font(LullActivityFont.ui(15, .semibold, relativeTo: .subheadline))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(pill.prominent ? LullPalette.onAccent : LullPalette.text)
            .frame(maxWidth: .infinity, minHeight: 38)
            .padding(.horizontal, 8)
            .background(Capsule().fill(pill.prominent ? pill.tint.color : LullPalette.pill))
            .contentShape(Capsule())
    }
}

/// The Lock Screen card (also StandBy and the expanded Island's lower half): phase and timer, the zone bar with one target, two buttons.
struct LullLockScreenCard: View {
    /// The baby and phase are centred on the 28 pt timer: on its baseline they were pushed down under a tall empty margin.
    static let headerAlignment: VerticalAlignment = .center
    /// LUL-116: Lock Screen subline font size and 90% minimum scale before dropping `"Awake …"` / `"Asleep …"`.
    nonisolated static let sublineFontSize: CGFloat = 13
    nonisolated static let sublineMinScaleBeforeCompaction: CGFloat = 0.9
    nonisolated static let sublineFallbackMinScale: CGFloat = 0.8

    /// LUL-116: true when `fullWidth` would need `< 90%` scale to fit `availableWidth`, so `"Awake …"` drops first.
    nonisolated static func shouldDropElapsed(fullWidth: CGFloat, availableWidth: CGFloat) -> Bool {
        fullWidth * sublineMinScaleBeforeCompaction > availableWidth
    }

    let p: LullActivityPresentation
    var isStale = false
    /// The header row's alignment (`headerAlignment`; tests compare the old baseline alignment).
    var headerAlignment: VerticalAlignment = Self.headerAlignment
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let undo = p.undo {
                // the hold: what was just logged, and Undo; nothing ticks
                VStack(alignment: .leading, spacing: 2) {
                    babyRow
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 14, weight: .semibold)).accessibilityHidden(true)
                        Text(undo.label).font(LullActivityFont.ui(15, .semibold)).lineLimit(2)
                    }
                    .foregroundStyle(p.tint.color)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(p.accessibilityLabel)
            } else {
                header
                VStack(alignment: .leading, spacing: 6) {
                    // LUL-79: no end, no bar: the target line ("Started 4:40") takes its place
                    if p.track.showsBar { LullZoneBar(track: p.track, tint: p.tint.color) }
                    targetRow
                }
            }
            if !p.pills.isEmpty {
                let pills = HStack(spacing: 8) { ForEach(Array(p.pills.enumerated()), id: \.offset) { LullActivityPillButton(pill: $0.element) } }
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 6) { ForEach(Array(p.pills.enumerated()), id: \.offset) { LullActivityPillButton(pill: $0.element) } }
                } else { pills }
            }
        }
        .padding(16)
        .accessibilityElement(children: .contain)
    }

    /// The phase and the timer side by side; at the accessibility sizes the timer goes under the phase, so neither is cut short.
    @ViewBuilder private var header: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                title
                clock(alignment: .leading)
            }
        } else {
            HStack(alignment: headerAlignment, spacing: 8) {
                title
                Spacer(minLength: 8)
                clock(alignment: .trailing)
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            babyRow
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: p.symbol).font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                if typeSize.isAccessibilitySize {
                    Text(p.phaseLabel).font(LullActivityFont.ui(15, .semibold)).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(p.phaseLabel).font(LullActivityFont.ui(15, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(p.tint.color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private func clock(alignment: Alignment) -> some View {
        // the small "Paused" pill centred beside the timer
        HStack(alignment: .center, spacing: 6) {
            if let badge = p.badge {
                Text(badge).font(LullActivityFont.ui(11, .semibold)).foregroundStyle(LullPalette.onAccent)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(p.tint.color))
            }
            LullActivityClockText(
                clock: p.clock,
                countdownFrom: p.track.lowerBound,
                suffix: p.clockSuffix,
                suffixFont: LullActivityFont.ui(15, .semibold, relativeTo: .subheadline),
                countUpStyle: .minutesOnly
            )
                .font(LullActivityFont.display(28, .semibold, relativeTo: .title))
                .foregroundStyle(p.clockColor)
                .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: alignment == .leading ? .infinity : ((p.clockSuffix != nil || p.usesMinutesOnlyClock) ? 175 : 140), alignment: alignment)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var babyRow: some View {
        if let name = p.babyName {
            HStack(spacing: 6) {
                LullBabyDot(index: p.babyColorIndex)
                Text(name).font(LullActivityFont.ui(13, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
            }
        }
    }

    private var targetRow: some View {
        HStack(spacing: 0) {
            if isStale {
                Text(p.staleLine)
            } else if let t = p.targetLabel, t.hasPrefix("Next feed ~") {
                Text(t)
            } else if let since = p.asleepSince {
                Text("Asleep · ") + Fmt.elapsedMinutesText(since: since)
            } else if !p.lockScreenTargetCandidates.isEmpty {
                // LUL-116 / LUL-136 / LUL-137: test each non-final candidate at 100% and 90% scale via ViewThatFits;
                // if a line would need < 90% scale, advance to the next candidate (dropping "Awake …" before shrinking tiny),
                // allowing only the final candidate to scale down to 0.8x so the item and due time never drop.
                let scaledCandidates: [(candidate: LullActivityPresentation.LockScreenTargetCandidate, scale: CGFloat)] =
                    p.lockScreenTargetCandidates.dropLast().flatMap { c in
                        [(c, 1.0), (c, Self.sublineMinScaleBeforeCompaction)]
                    }
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(scaledCandidates.enumerated()), id: \.offset) { _, entry in
                        candidateText(entry.candidate)
                            .font(LullActivityFont.ui(Self.sublineFontSize * entry.scale, .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let last = p.lockScreenTargetCandidates.last {
                        candidateText(last)
                            .font(LullActivityFont.ui(Self.sublineFontSize, .medium))
                            .minimumScaleFactor(Self.sublineFallbackMinScale)
                    }
                }
            } else if let fallback = p.targetLabelFallback, let full = p.targetLabel {
                // LUL-116 / LUL-136 / LUL-137: try full line at >= 90%, drop "Awake …" first (keeping item + due time + amount), then drop amount/side
                ViewThatFits(in: .horizontal) {
                    targetLineText(full).font(LullActivityFont.ui(Self.sublineFontSize, .medium)).fixedSize(horizontal: true, vertical: false)
                    targetLineText(full).font(LullActivityFont.ui(Self.sublineFontSize * Self.sublineMinScaleBeforeCompaction, .medium)).fixedSize(horizontal: true, vertical: false)
                    if p.elapsed != nil {
                        Text(full).font(LullActivityFont.ui(Self.sublineFontSize, .medium)).fixedSize(horizontal: true, vertical: false)
                    }
                    if p.elapsed != nil {
                        Text(full).font(LullActivityFont.ui(Self.sublineFontSize * Self.sublineMinScaleBeforeCompaction, .medium)).fixedSize(horizontal: true, vertical: false)
                    }
                    Text(fallback).font(LullActivityFont.ui(Self.sublineFontSize, .medium)).minimumScaleFactor(Self.sublineFallbackMinScale)
                }
            } else if let e = p.elapsed {
                // LUL-70 / LUL-116: "Awake 2 hr, 5 min · Ideal 3:35 PM"; if it needs < 90% scale, drop "Awake …" first and keep the target/due time
                let full = LullElapsedText.text(e) + Text(p.targetLabel.map { " · " + $0 } ?? "")
                if let t = p.targetLabel {
                    ViewThatFits(in: .horizontal) {
                        full.font(LullActivityFont.ui(Self.sublineFontSize, .medium)).fixedSize(horizontal: true, vertical: false)
                        full.font(LullActivityFont.ui(Self.sublineFontSize * Self.sublineMinScaleBeforeCompaction, .medium)).fixedSize(horizontal: true, vertical: false)
                        Text(t).font(LullActivityFont.ui(Self.sublineFontSize, .medium)).minimumScaleFactor(Self.sublineFallbackMinScale)
                    }
                } else {
                    full
                }
            } else if let t = p.targetLabel {
                Text(t)
            }
            Spacer(minLength: 0)
        }
        .font(LullActivityFont.ui(Self.sublineFontSize, .medium))
        .foregroundStyle(LullPalette.dim)
        .lineLimit(1).minimumScaleFactor(Self.sublineFallbackMinScale)
        .monospacedDigit()
        .accessibilityHidden(true)
    }

    private func candidateText(_ candidate: LullActivityPresentation.LockScreenTargetCandidate) -> Text {
        if candidate.includeElapsed, let e = p.elapsed {
            return candidate.label.isEmpty
                ? LullElapsedText.text(e)
                : Text("\(LullElapsedText.text(e)) · \(candidate.label)")
        }
        return Text(candidate.label)
    }

    private func targetLineText(_ label: String) -> Text {
        if let e = p.elapsed {
            return LullElapsedText.text(e) + Text(" · " + label)
        }
        return Text(label)
    }
}

#endif

/// LUL-70 / LUL-194: "Awake 2 hr, 5 min" / "Fed 3 hr, 40 min ago": the word, then the system's self-updating elapsed time (`Fmt.elapsedText`),
/// plus any trailing suffix (`" ago"`).
nonisolated enum LullElapsedText {
    static func text(_ e: LullActivityPresentation.Elapsed, word: String? = nil) -> Text {
        let label = word ?? e.word
        let elapsed = Fmt.elapsedText(since: e.since)
        guard let suffix = e.suffix, !suffix.isEmpty else {
            return Text("\(label) \(elapsed)")
        }
        return Text("\(label) \(elapsed)\(suffix)")
    }
    /// "Awake 2:05:13" / "Fed 3:40:00 ago": for a line too narrow for the words (Watch Now, the Smart Stack).
    static func digital(_ e: LullActivityPresentation.Elapsed) -> Text {
        let span = e.suffix != nil ? Fmt.asleepMax : Fmt.elapsedMax
        let timer = Text(timerInterval: e.since...e.since.addingTimeInterval(span), countsDown: false).monospacedDigit()
        guard let suffix = e.suffix, !suffix.isEmpty else {
            return Text("\(e.word) \(timer)")
        }
        return Text("\(e.word) \(timer)\(suffix)")
    }
    /// LUL-194: "Fed 3h 40m ago": compact narrow minutes-only form for the Apple Watch Smart Stack.
    static func compact(_ e: LullActivityPresentation.Elapsed, word: String? = nil) -> Text {
        let label = word ?? e.word
        let elapsed = Fmt.compactElapsedMinutesText(since: e.since).monospacedDigit()
        guard let suffix = e.suffix, !suffix.isEmpty else {
            return Text("\(label) \(elapsed)")
        }
        return Text("\(label) \(elapsed)\(suffix)")
    }
}

#if os(iOS)
/// LUL-194: Expanded Dynamic Island bottom status line. For `feed_overdue` with a `"Fed"` elapsed, renders
/// `"Fed 3 hr, 40 min ago · Bottle · was due 11:05 AM"` (dropping volume, method, and due time before `"Fed …"` when tight);
/// all other phases keep today's plain `islandTargetLabel`.
struct LullIslandExpandedBottomLine: View {
    let p: LullActivityPresentation
    var isStale: Bool = false

    private static let fontSize: CGFloat = 13
    private static let minScaleBeforeDrop: CGFloat = 0.9

    var body: some View {
        Group {
            if isStale {
                Text(p.staleLine)
            } else if let e = p.elapsed, e.word == "Fed" {
                let scaledTargets: [(target: String, scale: CGFloat)] = Self.orderedTargets(for: p).flatMap { target in
                    [(target, CGFloat(1.0)), (target, Self.minScaleBeforeDrop)]
                }
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(scaledTargets.enumerated()), id: \.offset) { _, entry in
                        Text("\(LullElapsedText.text(e)) · \(entry.target)")
                            .font(LullActivityFont.ui(Self.fontSize * entry.scale, .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    LullElapsedText.text(e)
                        .font(LullActivityFont.ui(Self.fontSize, .medium))
                        .minimumScaleFactor(0.8)
                }
            } else {
                Text(p.islandTargetLabel ?? "")
            }
        }
        .font(LullActivityFont.ui(Self.fontSize, .medium))
        .foregroundStyle(LullPalette.dim)
        .lineLimit(1)
        .monospacedDigit()
    }

    /// Ordered target suffixes tried beside `"Fed … ago · "` from richest to shortest before falling back to `"Fed … ago"` alone.
    nonisolated static func orderedTargets(for p: LullActivityPresentation) -> [String] {
        var out: [String] = []
        for candidate in [p.islandTargetLabel, p.islandTargetLabelFallback, p.islandWasDueLabel] {
            if let candidate, !candidate.isEmpty, !out.contains(candidate) {
                out.append(candidate)
            }
        }
        return out
    }
}
#endif

#if os(iOS)
extension LullActivityPresentation.TimeStyle {
    /// LUL-100 r4: the time style a Live Activity family draws in. The Smart Stack (`.small`) is the Watch's card: its own compact clock
    /// ("3:00p"). Every other family (the Lock Screen card, the Island) is the phone's full style ("3:00 PM").
    static func forFamily(_ family: ActivityFamily) -> Self { family == .small ? .compact : .full }
}
#endif

/// The Apple Watch Smart Stack (`.small`): the baby, the phase and "Paused" or the one target on the left, a bold timer on the right half; no
/// buttons.
struct LullWatchCard: View {
    /// The timer: Fraunces bold at 26 pt, the card's hero.
    static let timerSize: CGFloat = 26
    static let timerWeight: Font.Weight = .bold
    /// The Smart Stack's widths: 41 mm, 45/46 mm and the 49 mm Ultra.
    static let smartStackWidths: [CGFloat] = [152, 170, 188]
    /// The left column's third line: "Paused" while a feed is paused, else the one target, without the feed's name when the phase already
    /// says it ("Bottle ~10:30p · ~115 ml" → "~10:30p · ~115 ml", "Bottle · was due 12:57p · ~120 ml" → "was due 12:57p · ~120 ml").
    static func subline(_ p: LullActivityPresentation) -> String? {
        if let badge = p.badge { return badge }
        guard let t = p.targetLabel else { return nil }
        for prefix in ["Bottle · ", "Dream feed · ", "Feed · "] where t.hasPrefix(prefix) {
            return String(t.dropFirst(prefix.count))
        }
        guard t.contains(" · "), let tilde = t.firstIndex(of: "~") else { return t }
        return String(t[tilde...])
    }
    /// LUL-70: the third line as "Awake 2 hr, 5 min" in place of the target (as the Watch's Now), never over "Paused".
    static func elapsedLine(_ p: LullActivityPresentation) -> LullActivityPresentation.Elapsed? { p.badge == nil ? p.elapsed : nil }
    static let padding: CGFloat = 10
    static let columnSpacing: CGFloat = 6
    /// Each half of the card (the context and the timer).
    static func columnWidth(cardWidth w: CGFloat) -> CGFloat { (w - 2 * padding - columnSpacing) / 2 }
    /// The phase: 13 pt semibold, on up to two lines (broken at a space) and down to 70%, so "Dream feed overdue" fits half a 41 mm card
    /// with no ellipsis. No icon on the Watch: the baby's dot and the tinted label carry the state.
    static let phaseFont = LullActivityFont.ui(13, .semibold)
    static let phaseMinScale: CGFloat = 0.7
    static let phaseLineLimit = 2
    static let showsPhaseIcon = false
    static let phaseIconAllowance: CGFloat = 15
    /// The phase as set on the Watch: a "·" stays with the word before it, so "Feeding · Left" breaks as "Feeding ·" / "Left".
    static func phaseText(_ label: String) -> String { label.replacingOccurrences(of: " · ", with: "\u{00A0}· ") }
    /// The third line ("Paused", "Ideal 2:30p", "~120 ml · was due 2:40p"): 10.5 pt on up to two lines, down to 60% as last resort.
    nonisolated static let sublineFontSize: CGFloat = 10.5
    static let sublineFont = LullActivityFont.ui(sublineFontSize, .medium)
    static let sublineMinScale: CGFloat = 0.6
    static let sublineLineLimit = 2
    /// LUL-116: minimum legible scale (85%) on the Smart Stack subline before wrapping onto 2 lines or dropping the amount (`"~120 ml"`).
    nonisolated static let sublineLegibleMinScale: CGFloat = 0.85
    nonisolated static let sublineLegibleScales: [CGFloat] = [1.0, 0.9, 0.85]
    let p: LullActivityPresentation

    var body: some View {
        Group {
            if let undo = p.undo {
                // the hold: the baby and what was just logged, as on the Lock Screen and in the Island
                VStack(alignment: .leading, spacing: 3) {
                    if let name = p.babyName {
                        HStack(spacing: 5) { LullBabyDot(index: p.babyColorIndex, size: 6); Text(name).lineLimit(1) }
                            .font(LullActivityFont.ui(12, .semibold)).foregroundStyle(LullPalette.text)
                    }
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 12, weight: .semibold))
                        Text(undo.label).font(LullActivityFont.ui(13, .semibold)).lineLimit(2)
                    }
                    .foregroundStyle(p.tint.color)
                }
            } else {
                running
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Self.padding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private var running: some View {
        // two equal halves, so the greedy live timer never starves the context beside it
        HStack(alignment: .center, spacing: Self.columnSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                if let name = p.babyName {
                    HStack(spacing: 4) {
                        LullBabyDot(index: p.babyColorIndex, size: 6)
                        Text(name).font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                    }
                }
                LullWatchFitText(text: Self.phaseText(p.phaseLabel), size: 13, weight: .semibold, minScale: Self.phaseMinScale)
                    .foregroundStyle(p.tint.color)
                if let e = Self.elapsedLine(p) {
                    if e.suffix != nil {
                        LullElapsedText.compact(e).font(Self.sublineFont).foregroundStyle(LullPalette.dim)
                            .lineLimit(1).minimumScaleFactor(Self.sublineMinScale)
                    } else {
                        LullElapsedText.digital(e).font(Self.sublineFont).foregroundStyle(LullPalette.dim)
                            .lineLimit(1).minimumScaleFactor(Self.sublineMinScale)
                    }
                } else if let sub = Self.subline(p) {
                    LullWatchSublineFitText(
                        text: sub,
                        fallback: Self.sublineFallback(p),
                        size: Self.sublineFontSize,
                        weight: .medium,
                        minScale: Self.sublineMinScale
                    )
                    .foregroundStyle(p.badge != nil ? p.tint.color : LullPalette.dim)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if p.clock != .none {
                clockView
            }
        }
    }

    @ViewBuilder
    private var clockView: some View {
        if let suffix = Self.clockSuffix(for: p), case .countUp(let from) = p.clock {
            VStack(alignment: .trailing, spacing: 1) {
                Fmt.digitalElapsedText(since: from)
                    .font(LullActivityFont.display(Self.timerSize, Self.timerWeight, relativeTo: .title2))
                    .monospacedDigit()
                    .foregroundStyle(p.clockColor)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(Self.timerMinScale)
                Text(suffix)
                    .font(Self.sublineFont)
                    .foregroundStyle(p.clockColor)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        } else {
            LullActivityClockText(
                clock: p.clock,
                countdownFrom: p.track.lowerBound,
                countUpStyle: Self.clockCountUpStyle(for: p)
            )
            .font(LullActivityFont.display(Self.timerSize, Self.timerWeight, relativeTo: .title2))
            .foregroundStyle(p.clockColor)
            .multilineTextAlignment(.trailing)
            .lineLimit(1).minimumScaleFactor(Self.timerMinScale)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }
    }
}

extension LullWatchCard {
    /// LUL-116: Smart Stack count-up elapsed/overdue and paused timers render in compact narrow minutes-only
    /// (`"0m"`, `"47m"`, `"1h 5m"`) so `>= 1 hr` fits cleanly in a 152 pt card without truncation;
    /// `LUL-138` past-must-wake (`clockSuffix == "late"`) and countdowns stay digital `m:ss`.
    nonisolated static func clockCountUpStyle(for p: LullActivityPresentation) -> LullActivityClockText.CountUpStyle {
        p.usesMinutesOnlyClock ? .compactMinutesOnly : .digital
    }

    /// LUL-168: bounded minimum scale for Smart Stack timers so `h:mm:ss` rollovers scale cleanly inside the right half without ellipsis or left bleed.
    nonisolated static let timerMinScale: CGFloat = 0.6

    /// LUL-168: Smart Stack late suffix, matching LUL-138 (`LullActivityPresentation.clockSuffix`) for live count-up timers past must-wake.
    nonisolated static func clockSuffix(for p: LullActivityPresentation) -> String? {
        guard case .countUp = p.clock else { return nil }
        return p.clockSuffix
    }

    /// LUL-116: drops a bottle/dream-feed amount segment (`"~120 ml"`, `"~4 oz"`) from a Smart Stack subline while preserving
    /// the due time (`"was due 1:29a · ~120 ml"` / `"~120 ml · was due 1:29a"` → `"was due 1:29a"`). Nil when no amount can be dropped.
    nonisolated static func sublineWithoutAmount(_ subline: String) -> String? {
        let parts = subline.components(separatedBy: " · ")
        guard parts.count >= 2 else { return nil }
        let kept = parts.filter { !isAmountSegment($0) }
        guard kept.count < parts.count, !kept.isEmpty else { return nil }
        return kept.joined(separator: " · ")
    }

    static func sublineFallback(_ p: LullActivityPresentation) -> String? {
        guard let sub = subline(p) else { return nil }
        return sublineWithoutAmount(sub)
    }

    nonisolated private static func isAmountSegment(_ part: String) -> Bool {
        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: #"^~?\d+(?:\.\d+)?\s*(?:ml|oz)$"#, options: .regularExpression) != nil
    }

    /// LUL-116: splits a Smart Stack subline cleanly onto two explicit lines for `ViewThatFits(in: .horizontal)`:
    /// breaks at `" · "` when present (dropping the separator across the line break), else at the most balanced word boundary.
    nonisolated static func wrappedSubline(_ subline: String) -> String? {
        let dotParts = subline.components(separatedBy: " · ")
        if dotParts.count >= 2 {
            let first = dotParts[0]
            let rest = dotParts.dropFirst().joined(separator: " · ")
            return "\(first)\n\(rest)"
        }
        let words = subline.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }
        var bestSplit = 1
        var bestMax = Int.max
        for k in 1..<words.count {
            let a = words[..<k].joined(separator: " ").count
            let b = words[k...].joined(separator: " ").count
            let m = max(a, b)
            if m < bestMax { bestMax = m; bestSplit = k }
        }
        return "\(words[..<bestSplit].joined(separator: " "))\n\(words[bestSplit...].joined(separator: " "))"
    }
}

/// A Watch label that never ends in an ellipsis: one line at full size, else one line a step smaller (down to `minScale`), else two lines
/// (broken at a space) that may shrink to `minScale`.
struct LullWatchFitText: View {
    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let minScale: CGFloat

    /// 100%, 90%, 80%… then `to` itself.
    static func scales(down to: CGFloat) -> [CGFloat] { stride(from: 1.0, to: Double(to) + 0.05, by: -0.1).map { CGFloat($0) } + [to] }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Self.scales(down: minScale), id: \.self) { k in
                Text(text).font(LullActivityFont.ui(size * k, weight)).lineLimit(1).fixedSize()
            }
            Text(text).font(LullActivityFont.ui(size, weight)).lineLimit(2).minimumScaleFactor(minScale)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// LUL-116: Smart Stack subline that wraps cleanly onto two lines or drops the amount (`"~120 ml"`) rather than shrinking below
/// `LullWatchCard.sublineLegibleMinScale` (85%).
struct LullWatchSublineFitText: View {
    let text: String
    let fallback: String?
    let size: CGFloat
    let weight: Font.Weight
    let minScale: CGFloat

    var body: some View {
        let oneLine = LullWatchCard.phaseText(text)
        let twoLine = LullWatchCard.wrappedSubline(text)
        let fallbackOneLine = fallback.map(LullWatchCard.phaseText)
        let fallbackTwoLine = fallback.flatMap(LullWatchCard.wrappedSubline)
        var options: [(text: String, lines: Int, scale: CGFloat)] = []
        for k in LullWatchCard.sublineLegibleScales { options.append((oneLine, 1, k)) }
        if let twoLine {
            for k in LullWatchCard.sublineLegibleScales { options.append((twoLine, 2, k)) }
        }
        if let fallbackOneLine {
            for k in LullWatchCard.sublineLegibleScales { options.append((fallbackOneLine, 1, k)) }
        }
        if let fallbackTwoLine {
            for k in LullWatchCard.sublineLegibleScales { options.append((fallbackTwoLine, 2, k)) }
        }
        return ViewThatFits(in: .horizontal) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                Text(opt.text)
                    .font(LullActivityFont.ui(size * opt.scale, weight))
                    .lineLimit(opt.lines)
                    .multilineTextAlignment(.leading)
                    .fixedSize()
            }
            Text(fallbackOneLine ?? oneLine)
                .font(LullActivityFont.ui(size, weight))
                .lineLimit(2)
                .minimumScaleFactor(minScale)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Dynamic Island

/// LUL-57: the Island's sizes.
nonisolated enum LullIsland {
    /// The mini ring (and the Undo check in its place).
    static let ringSize: CGFloat = 22
}

/// LUL-57: the Island's mini ring, about 22 pt: a circular native progress over the bar's range, or a still halo when the phase has no
/// bounded end. It never ticks a model of its own.
struct LullIslandRing<Content: View>: View {
    let p: LullActivityPresentation
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            switch p.islandTrack {
            case .progress(let range, let countsDown):
                ProgressView(timerInterval: range, countsDown: countsDown) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular)
                    .tint(p.tint.color)
            case .halo:
                Circle().stroke(p.tint.color.opacity(0.35), lineWidth: 2)
            }
            content
        }
        .frame(width: LullIsland.ringSize, height: LullIsland.ringSize)
    }
}

/// Compact leading: the phase icon in its mini ring; a check during the Undo hold (no ring). With two babies or more, the baby's 5 pt dot
/// sits on the ring's lower right, over it, so it adds no width (LUL-57).
struct LullIslandCompactLeading: View {
    let p: LullActivityPresentation
    var body: some View {
        Group {
            if p.undo != nil {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.tint.color)
                    .frame(width: LullIsland.ringSize, height: LullIsland.ringSize)
            } else {
                LullIslandRing(p: p) {
                    Image(systemName: p.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(p.tint.color)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if p.isMultiBaby { LullBabyDot(index: p.babyColorIndex, size: 5) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }
}

/// LUL-57 / LUL-152: the Island's timer, by the timer's own rule: "45:12" under an hour, "2:14:05" over. Its hidden placeholder is sized
/// by digit class ("00:00" under an hour, "0:00:00" at 1 h+), and the live text is centered inside the slot (`ZStack(alignment: .center)`
/// plus `.multilineTextAlignment(.center)`) so short timers never drift right or left in the vertical pill or compact trailing slot.
/// Both directions are native timer text: count-ups over a range just under ten hours (not the Lock Screen's 18, which reserves
/// "18:00:00"); countdowns stop at 0:00, where the card hands over to its due or overdue state, never a minus. Paused, the still feeding time.
struct LullIslandTimerText: View {
    let timer: LullActivityPresentation.IslandTimer
    var now: Date = Date()
    /// LUL-138: optional qualifier drawn inline beside a count-up timer (e.g. `"late"` past must-wake).
    var suffix: String? = nil
    static let font = Font.system(size: 13, weight: .semibold, design: .rounded)
    static let suffixFont = Font.system(size: 10, weight: .semibold, design: .rounded)
    /// The widest the timer reads (under ten hours): the slot's width at 1 h+.
    nonisolated static let widest = "0:00:00"
    /// The widest the timer reads under an hour: the slot's width for mm:ss.
    nonisolated static let shortPlaceholder = "00:00"
    /// How long a count-up runs: just under ten hours, so its reserved width is "0:00:00" (never "10:00:00"); a card goes stale well before.
    nonisolated static let countUpSpan: TimeInterval = 10 * 3600 - 1

    var body: some View {
        ZStack(alignment: .center) {
            let basePlaceholder = Text(Self.placeholder(for: timer, now: now))
            if let suffix, case .countUp = timer {
                (basePlaceholder + Text(" " + suffix).font(Self.suffixFont)).hidden()
            } else {
                basePlaceholder.hidden()
            }
            switch timer {
            case .countUp(let from):
                if let suffix {
                    Text(timerInterval: from...from.addingTimeInterval(Self.countUpSpan), countsDown: false)
                        + Text(" " + suffix).font(Self.suffixFont)
                } else {
                    Text(timerInterval: from...from.addingTimeInterval(Self.countUpSpan), countsDown: false)
                }
            case .countDown(let to):
                Text(timerInterval: Self.countdownRange(to: to, now: now), countsDown: true)
            case .paused(let seconds):
                Text(Self.label(seconds: seconds))
            case .none:
                EmptyView()
            }
        }
        .font(Self.font)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(suffix == nil ? 0.75 : 0.65)
        .multilineTextAlignment(.center)
    }

    /// LUL-152: digit-class placeholder — "00:00" when under an hour (`< 3600` s) or `.none`, "0:00:00" at 1 h+.
    nonisolated static func placeholder(for timer: LullActivityPresentation.IslandTimer, now: Date = Date()) -> String {
        switch timer {
        case .countUp(let from):
            return max(0, now.timeIntervalSince(from)) < 3600 ? shortPlaceholder : widest
        case .countDown(let to):
            return max(0, to.timeIntervalSince(now)) < 3600 ? shortPlaceholder : widest
        case .paused(let seconds):
            return seconds < 3600 ? shortPlaceholder : widest
        case .none:
            return shortPlaceholder
        }
    }

    /// `now...to`, or an empty range at `to` once it has passed: never reversed (a reversed range traps), so the countdown rests at 0:00.
    nonisolated static func countdownRange(to: Date, now: Date) -> ClosedRange<Date> { min(now, to)...to }

    /// A still time as the timer reads it: "12:34", "2:14:05"; never negative.
    nonisolated static func label(seconds: Int) -> String { Fmt.timer(TimeInterval(max(0, seconds))) }
}

/// Compact trailing: the hours-and-minutes timer; "Undo" during the hold (nothing ticks then).
struct LullIslandCompactTrailing: View {
    let p: LullActivityPresentation
    var body: some View {
        Group {
            if p.undo != nil {
                Text("Undo").font(LullIslandTimerText.font).lineLimit(1).minimumScaleFactor(0.75)
            } else {
                LullIslandTimerText(timer: p.islandTimer, suffix: p.clockSuffix)
            }
        }
        .foregroundStyle(p.tint.color)
        .accessibilityHidden(true)
    }
}

/// Minimal: the mini ring with, for two babies or more, the baby's initial on its colour inside it (two cards side by side tell the babies
/// apart); otherwise the phase icon; a check during the hold.
struct LullIslandMinimal: View {
    let p: LullActivityPresentation
    var body: some View {
        Group {
            if p.undo != nil {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.tint.color)
                    .frame(width: LullIsland.ringSize, height: LullIsland.ringSize)
            } else {
                LullIslandRing(p: p) {
                    if p.isMultiBaby {
                        ZStack {
                            Circle().fill(LullBabyColours.colour(p.babyColorIndex))
                            Text(p.babyInitial).font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(LullPalette.onAccent)
                        }
                        .frame(width: 15, height: 15)
                    } else {
                        Image(systemName: p.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(p.tint.color)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }
}

extension LullActivityPresentation {
    /// The timer's colour: the warm amber overdue accent when it is overdue or a must-wake (counting how late it is), else the text colour.
    var clockColor: Color { tint == .overdue ? tint.color : LullPalette.text }
}

extension LullActivityPresentation.Track {
    var lowerBound: Date? { if case .progress(let r) = self { return r.lowerBound }; return nil }
}
