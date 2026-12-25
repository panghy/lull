import SwiftUI
import WatchKit

/// LUL-53 (TF43): the Always-On ring, full screen on OLED black (board option B). One centred ring with the phase label, the minute-cadence
/// timer and the subline inside it. It draws only its model's fixed strings and times (CISO: no baby, no name, no store).
struct WatchAODRingView: View {
    let model: WatchAODRing.Model
    var compact = false

    /// The ring's stroke: the progress arc, its track and the halo share it.
    static func lineWidth(compact: Bool) -> CGFloat { compact ? 7 : 8 }
    /// The text block inside the ring: the square inscribed in the ring's inner circle, a little smaller.
    static let textInset: CGFloat = 0.68
    /// The side of that text block for a ring `d` across.
    static func textBlockSide(diameter d: CGFloat, compact: Bool) -> CGFloat { (d - 2 * lineWidth(compact: compact)) * textInset }
    /// How far the label, the timer and the subline may shrink before anything truncates.
    static let minimumTextScale: CGFloat = 0.5
    /// LUL-134: timer numeral size on AOD (slightly tighter when paired with `"since feed"` / `"awake"` under it).
    static func timerFontSize(compact: Bool, hasTimerLabel: Bool = false) -> CGFloat {
        hasTimerLabel ? (compact ? 25 : 29) : (compact ? 30 : 34)
    }
    /// LUL-134: small label size directly under the AOD timer (`"since feed"` / `"awake"`).
    static func timerLabelFontSize(compact: Bool) -> CGFloat { compact ? 10.5 : 11.5 }

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            let w = Self.lineWidth(compact: compact)
            ZStack {
                ring(diameter: d, width: w)
                VStack(spacing: 1) {
                    WatchAODRingLabel(label: model.label, compact: compact)
                        .foregroundStyle(model.tint.color)
                        // TF45: at the largest text sizes the label keeps its lines; the subline gives way first
                        .layoutPriority(1)
                    Text(model.timer)
                        .font(.system(size: Self.timerFontSize(compact: compact, hasTimerLabel: model.timerLabel != nil), weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(model.overdue ? LullPalette.overdue : LullPalette.text)
                        .lineLimit(1).minimumScaleFactor(Self.minimumTextScale)
                    if let timerLabel = model.timerLabel {
                        Text(timerLabel)
                            .font(LullActivityFont.ui(Self.timerLabelFontSize(compact: compact), .medium, relativeTo: .caption2))
                            .foregroundStyle(LullPalette.dim)
                            .lineLimit(1).minimumScaleFactor(Self.minimumTextScale)
                    }
                    if let sub = model.subline {
                        Text(sub)
                            .font(LullActivityFont.ui(compact ? 12 : 13, .medium)).foregroundStyle(LullPalette.dim)
                            .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(Self.minimumTextScale)
                    }
                }
                .frame(width: Self.textBlockSide(diameter: d, compact: compact), height: Self.textBlockSide(diameter: d, compact: compact))
            }
            .frame(width: d, height: d)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spoken)
        .accessibilityIdentifier("aodRing")
    }

    @ViewBuilder private func ring(diameter d: CGFloat, width w: CGFloat) -> some View {
        let tint = model.tint.color
        switch model.arc {
        case .halo:
            // no bounded end: still, faint, no pip and no grey track (P&D: it never reads as a full arc)
            Circle().inset(by: w / 2).stroke(tint.opacity(WatchAODRing.haloOpacity), lineWidth: w)
        case .progress(let fraction):
            let f = min(1, max(0, fraction))
            ZStack {
                Circle().inset(by: w / 2).stroke(LullPalette.track, lineWidth: w)
                Circle().inset(by: w / 2).trim(from: 0, to: f)
                    .stroke(tint, style: StrokeStyle(lineWidth: w, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                pip(fraction: f, diameter: d, width: w, tint: tint)
            }
        case .segmentedNight(let band):
            // LUL-111 / LUL-164: faint bedtime-to-morning night band with real logged sleep stretches, hollow planned feed markers,
            // filled logged markers, and thin sand outer rings on feed badges that absorbed a nearby wake.
            let wakeMerge = WatchAODRing.resolveSegmentedNightWakes(band: band, diameter: Double(d), lineWidth: Double(w))
            ZStack {
                Circle().inset(by: w / 2).stroke(LullPalette.lavender.opacity(0.18), lineWidth: w)
                ForEach(Array(band.sleepStretches.enumerated()), id: \.offset) { _, stretch in
                    Circle().inset(by: w / 2)
                        .trim(from: stretch.lowerBound, to: min(1, max(stretch.lowerBound + 0.01, stretch.upperBound)))
                        .stroke(LullPalette.lavender, style: StrokeStyle(lineWidth: w * 0.72, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                ForEach(Array(band.plannedFeeds.enumerated()), id: \.offset) { idx, f in
                    bandMarker(fraction: f, diameter: d, width: w, size: w * CGFloat(WatchAODRing.feedBadgeScale),
                               fill: .black, stroke: LullPalette.mint, strokeWidth: 1.5,
                               insetStrokeWhenMerged: true, hasMergedWake: wakeMerge.mergedPlannedFeedIndices.contains(idx))
                }
                ForEach(Array(band.loggedFeeds.enumerated()), id: \.offset) { idx, f in
                    bandMarker(fraction: f, diameter: d, width: w, size: w * CGFloat(WatchAODRing.feedBadgeScale),
                               fill: LullPalette.mint, stroke: .black, strokeWidth: 1,
                               insetStrokeWhenMerged: false, hasMergedWake: wakeMerge.mergedLoggedFeedIndices.contains(idx))
                }
                ForEach(Array(wakeMerge.standaloneWakeFractions.enumerated()), id: \.offset) { _, f in
                    bandMarker(fraction: f, diameter: d, width: w, size: w * CGFloat(WatchAODRing.wakeDotScale),
                               fill: LullPalette.sand, stroke: .black, strokeWidth: 1)
                }
            }
        }
    }

    @ViewBuilder
    private func bandMarker(fraction f: Double, diameter d: CGFloat, width w: CGFloat, size: CGFloat,
                            fill: Color, stroke: Color, strokeWidth: CGFloat,
                            insetStrokeWhenMerged: Bool = false, hasMergedWake: Bool = false) -> some View {
        let r = d / 2 - w / 2
        let angle = 2 * Double.pi * min(1, max(0, f)) - Double.pi / 2
        let point = CGPoint(x: d / 2 + r * CGFloat(cos(angle)), y: d / 2 + r * CGFloat(sin(angle)))
        if hasMergedWake {
            let wakeRingWidth = CGFloat(WatchAODRing.mergedWakeRingLineWidth)
            let wakeGap = CGFloat(WatchAODRing.mergedWakeGap)
            let backingDiameter = size + 2 * wakeGap
            let outerRingDiameter = size + 2 * wakeGap + wakeRingWidth
            ZStack {
                Circle().fill(Color.black)
                    .frame(width: backingDiameter, height: backingDiameter)
                Circle().stroke(LullPalette.sand, lineWidth: wakeRingWidth)
                    .frame(width: outerRingDiameter, height: outerRingDiameter)
                Circle().fill(fill)
                    .overlay {
                        if insetStrokeWhenMerged {
                            Circle().strokeBorder(stroke, lineWidth: strokeWidth)
                        } else {
                            Circle().stroke(stroke, lineWidth: strokeWidth)
                        }
                    }
                    .frame(width: size, height: size)
            }
            .position(point)
        } else {
            Circle().fill(fill).overlay(Circle().stroke(stroke, lineWidth: strokeWidth))
                .frame(width: size, height: size)
                .position(point)
        }
    }

    /// The arc's end: a dot in the tint with a black ring, so it stands off the arc.
    private func pip(fraction f: CGFloat, diameter d: CGFloat, width w: CGFloat, tint: Color) -> some View {
        let r = d / 2 - w / 2
        let angle = 2 * Double.pi * Double(f) - Double.pi / 2
        return Circle().fill(tint).overlay(Circle().stroke(Color.black, lineWidth: 2))
            .frame(width: w * 1.7, height: w * 1.7)
            .position(x: d / 2 + r * CGFloat(cos(angle)), y: d / 2 + r * CGFloat(sin(angle)))
    }
}

/// TF45 (P&D): the ring's label. One line when it fits, shrunk by at most 10% (`oneLineMinimumScale`); otherwise "Feeding · Left" reads
/// "Feeding" / "Left", the dot dropped, at full size (it never shrinks); other labels wrap at a space and may shrink to `minimumTextScale`.
/// One view for Now and the breast sheet.
struct WatchAODRingLabel: View {
    let label: String
    var compact = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // ViewThatFits judges a child by its ideal width; ShrinkableLine offers 90% of its reference's ("Feeding · Right" for either
            // side), so a line that fits once shrunk is chosen, and the label is drawn at the reference's scale: Switch changes nothing
            ShrinkableLine(minimumScale: WatchAODRing.oneLineMinimumScale) {
                Text(WatchAODRing.fitReference(label)).lineLimit(1).hidden()
                Text(label).lineLimit(1).minimumScaleFactor(WatchAODRing.oneLineMinimumScale)
            }
            if let lines = WatchAODRing.wrappedLabel(label) {
                VStack(spacing: 0) {
                    ForEach(lines, id: \.self) { Text($0).lineLimit(1) }
                }
            } else {
                Text(label).lineLimit(2).minimumScaleFactor(WatchAODRingView.minimumTextScale)
            }
        }
        .font(LullActivityFont.ui(compact ? 14 : 15, .semibold))
        .multilineTextAlignment(.center)
    }
}

/// Two children: the hidden reference line, then the shown line. Its ideal width is `minimumScale` of the reference's, so ViewThatFits
/// takes it whenever the reference fits once shrunk; the shown line is then drawn at the reference's scale
/// (`WatchAODRing.sharedLineScale`), so two labels with one reference render the same. Its size is the reference's.
struct ShrinkableLine: Layout {
    let minimumScale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let reference = subviews.first else { return .zero }
        let ideal = reference.sizeThatFits(.unspecified)
        guard let width = proposal.width, width != .infinity else { return CGSize(width: ideal.width * minimumScale, height: ideal.height) }
        return CGSize(width: min(width, ideal.width), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let reference = subviews.first else { return }
        let ideal = reference.sizeThatFits(.unspecified)
        let scale = WatchAODRing.sharedLineScale(available: Double(bounds.width), referenceWidth: Double(ideal.width),
                                                 minimum: Double(minimumScale)) ?? Double(minimumScale)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        reference.place(at: center, anchor: .center, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
        for shown in subviews.dropFirst() {
            let own = shown.sizeThatFits(.unspecified)
            shown.place(at: center, anchor: .center, proposal: ProposedViewSize(width: own.width * CGFloat(scale), height: bounds.height))
        }
    }
}

/// LUL-53 / LUL-149: Now and the Breast card wrist down: pure #000, the baby aligned directly above the hero/ring slot at the exact same
/// `(x, y)` as `NowView.wristUp` (dimmed, its name still private, no hit target), the system clock top-right, and the ring. The tiles, the
/// pill and the undo pill are not in this hierarchy at all: nothing to tap, nothing for VoiceOver.
struct WatchAODScreen: View {
    let store: WatchStore
    /// The minute the screen is drawn for (`TimelineView(.everyMinute)`).
    let date: Date

    var body: some View {
        let state = store.nowState(at: date)
        let compact = WKInterfaceDevice.current().screenBounds.height <= 225
        GeometryReader { _ in
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()
                WatchAODRingView(model: .from(state: state, now: date), compact: compact)
                    .padding(.top, NowLayout.heroTop(compact: compact))
                    .padding(.horizontal, NowLayout.horizontalPadding)
                    .padding(.bottom, NowLayout.aodRingBottomPadding(compact: compact))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .bottom, spacing: 5) {
                        BabyHeader(store: store, interactive: false)
                        Spacer(minLength: 0)
                    }
                    .padding(.bottom, NowLayout.babyToHeroSpacing)
                    .frame(height: NowLayout.heroTop(compact: compact), alignment: .bottomLeading)
                    .padding(.leading, NowLayout.heroInnerLeading)
                    .padding(.trailing, NowLayout.heroInnerTrailing)
                }
                .padding(.horizontal, NowLayout.horizontalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
                .opacity(0.6)
            }
        }
        .ignoresSafeArea(edges: compact ? [.top, .bottom] : .top)
    }
}
