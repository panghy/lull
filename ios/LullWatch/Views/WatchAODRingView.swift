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

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            let w = Self.lineWidth(compact: compact)
            ZStack {
                ring(diameter: d, width: w)
                VStack(spacing: 1) {
                    // TF45 (P&D): "Feeding · Left" on one line when it fits; otherwise "Feeding" / "Left", the dot dropped. Other labels wrap at
                    // a space as before.
                    ViewThatFits(in: .horizontal) {
                        Text(model.label).lineLimit(1)
                        if let lines = WatchAODRing.wrappedLabel(model.label) {
                            VStack(spacing: 0) {
                                ForEach(lines, id: \.self) { Text($0).lineLimit(1).minimumScaleFactor(Self.minimumTextScale) }
                            }
                        } else {
                            Text(model.label).lineLimit(2).minimumScaleFactor(Self.minimumTextScale)
                        }
                    }
                    .font(LullActivityFont.ui(compact ? 14 : 15, .semibold)).foregroundStyle(model.tint.color)
                    .multilineTextAlignment(.center)
                    // TF45: at the largest text sizes the label keeps its lines; the subline gives way first
                    .layoutPriority(1)
                    Text(model.timer)
                        .font(.system(size: compact ? 30 : 34, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(model.overdue ? LullPalette.overdue : LullPalette.text)
                        .lineLimit(1).minimumScaleFactor(Self.minimumTextScale)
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

/// LUL-53: Now and the Breast card wrist down: pure #000, the baby top-left (its name still private, no hit target), the system clock
/// top-right, and the ring. The tiles, the pill and the undo pill are not in this hierarchy at all: nothing to tap, nothing for VoiceOver.
struct WatchAODScreen: View {
    let store: WatchStore
    /// The minute the screen is drawn for (`TimelineView(.everyMinute)`).
    let date: Date

    var body: some View {
        let state = store.nowState(at: date)
        let screen = WKInterfaceDevice.current().screenBounds
        let compact = screen.height <= 225
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            WatchAODRingView(model: .from(state: state, now: date), compact: compact)
                .padding(.top, screen.height * 0.165)
                .padding(.horizontal, 4).padding(.bottom, 2)
            HStack(spacing: 5) {
                BabyHeader(store: store, interactive: false)
                Spacer(minLength: 0)
            }
            .padding(.leading, NowLayout.headerLeading(compact: compact))
            .padding(.trailing, NowLayout.clockClearance(compact: compact))
            .padding(.top, NowLayout.headerTop(compact: compact))
        }
        .ignoresSafeArea(edges: .top)
    }
}
