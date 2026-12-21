import SwiftUI
import WatchKit

/// Screen 1: Now and Quick-Log. The state, one big pill (Asleep / Woke up) and the tiles: Bottle | Breast, then Diaper (awake) or Stir | Diaper
/// (asleep). Bottle, Breast and Diaper open a quick-pick card.
struct NowView: View {
    let store: WatchStore
    @Environment(\.isLuminanceReduced) private var systemDimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheet: WatchSheetKind?
    @State private var showBabies = false

    /// Wrist down (Always-On): the ring (LUL-53) in place of the whole screen. A Debug demo can ask for the look.
    private var dimmed: Bool {
        #if DEBUG
        if WatchDemo.forcesAOD { return true }
        #endif
        return systemDimmed
    }

    private var compact: Bool { WKInterfaceDevice.current().screenBounds.height <= 225 }

    var body: some View {
        ZStack {
            if dimmed {
                // LUL-53: one redraw a minute wrist down (no live seconds); the tiles and the pill leave the hierarchy
                TimelineView(.everyMinute) { context in WatchAODScreen(store: store, date: context.date) }
                    .transition(.opacity)
            } else {
                wristUp.transition(.opacity)
            }
        }
        // a short cross-fade on the wrist raise; none under Reduce Motion
        .animation(reduceMotion ? nil : .easeInOut(duration: WatchAODRing.crossFade), value: dimmed)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .onAppear {
            #if DEBUG
            switch WatchDemo.scenario {
            case "diaper": sheet = .diaper
            case "bottle": sheet = .bottle
            case "breast", "breastrun", "breastrunright": sheet = .breast
            default: break
            }
            if WatchDemo.scenario == "babies" { showBabies = true }
            #endif
        }
        .sheet(item: $sheet) { kind in
            switch kind {
            case .diaper: DiaperSheet(store: store) { sheet = nil }
            case .bottle: BottleSheet(store: store) { sheet = nil }
            case .breast: BreastSheet(store: store) { sheet = nil }
            }
        }
        .sheet(isPresented: Binding(get: { store.alreadyAsleepNotice != nil }, set: { if !$0 { store.alreadyAsleepNotice = nil } })) {
            VStack(spacing: 10) {
                Text("Already asleep").font(.headline).multilineTextAlignment(.center).accessibilityIdentifier("alreadyAsleep")
                if let since = store.alreadyAsleepNotice, since != "Already asleep" { Text(since).font(.footnote).multilineTextAlignment(.center) }
                Button("Done") { store.alreadyAsleepNotice = nil }.accessibilityIdentifier("alreadyAsleep.done")
            }
        }
        .sheet(isPresented: $showBabies) { BabySwitcherSheet(store: store) { showBabies = false } }
    }

    /// Wrist up: the state, the pill and the tiles, on the 20 s timeline.
    private var wristUp: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let state = store.nowState(at: context.date)
            GeometryReader { _ in
                // the baby's pill shares the row of the system clock; the content starts right under it
                let screenHeight = WKInterfaceDevice.current().screenBounds.height
                let top = screenHeight * 0.165
                ZStack(alignment: .top) {
                    WatchBackground(tint: state.tint, dimmed: dimmed)
                    VStack(spacing: NowLayout.spacing) {
                        Color.clear.frame(height: NowLayout.topSpacer(screenHeight: screenHeight))
                        WatchHero(state: state, dimmed: dimmed, compact: compact)
                        primary(state)
                        tiles(state, now: context.date)
                    }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(edges: .top)
                    HStack(spacing: 5) {
                        BabyHeader(store: store) { showBabies = true }
                        if store.pendingCount > 0 { offlineIndicator }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, NowLayout.headerLeading(compact: compact))
                    .padding(.trailing, NowLayout.clockClearance(compact: compact))
                    .padding(.top, NowLayout.headerTop(compact: compact))
                    .frame(height: top * 1.2, alignment: .top)
                    if let pill = store.undoPill, !dimmed {
                        VStack { Spacer(); UndoPillView(pill: pill) { store.undo() }.padding(.horizontal, 4).padding(.bottom, 2).accessibilityIdentifier("undoPill") }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .ignoresSafeArea(edges: .top)
            .animation(.easeOut(duration: 0.2), value: store.undoPill)
        }
    }

    /// Press and hold for 2 seconds (see `HoldToConfirmButton`); the tiles below stay single-tap.
    private func primary(_ state: WatchNowState) -> some View {
        let action = WatchQuickLog.primary(for: state)
        let fill = state.isAsleep ? LullPalette.lavender : (state.isOverdue ? LullPalette.overdue : LullPalette.sun)
        return HoldToConfirmButton(title: WatchQuickLog.title(of: action, snapshot: store.snapshot), symbol: WatchQuickLog.symbol(of: action), fill: fill,
                                   height: NowLayout.primaryHeight(compact: compact)) { store.perform(action) }
            .accessibilityIdentifier("primaryPill")
    }

    /// Row 1 is always `[Bottle | Breast]`. Row 2 is a full-width Diaper while awake and `[Stir | Diaper]` asleep, the same height either way.
    private func tiles(_ state: WatchNowState, now: Date) -> some View {
        let slots = WatchQuickLog.slots(for: state, snapshot: store.snapshot, now: now)
        let top = Array(slots.prefix(2)), bottom = Array(slots.dropFirst(2))
        return VStack(spacing: NowLayout.spacing) {
            HStack(spacing: NowLayout.spacing) { ForEach(Array(top.enumerated()), id: \.offset) { tile($0.element) } }
            HStack(spacing: NowLayout.spacing) { ForEach(Array(bottom.enumerated()), id: \.offset) { tile($0.element, wide: bottom.count == 1) } }
        }
        .opacity(dimmed ? 0.18 : (store.undoPill == nil ? 1 : 0.35))
    }

    private func tile(_ slot: WatchGridSlot, wide: Bool = false) -> some View {
        Button {
            switch slot.kind {
            case .action(let a): store.perform(a)
            case .sheet(let k): sheet = k
            }
        } label: {
            Group {
                if wide {
                    HStack(spacing: 6) {
                        Image(systemName: slot.symbol).font(.system(size: 12, weight: .semibold))
                        Text(slot.title).font(LullActivityFont.ui(14, .semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(slot.subtitle).font(LullActivityFont.ui(10.5, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1).minimumScaleFactor(0.6)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Image(systemName: slot.symbol).font(.system(size: 12, weight: .semibold))
                            Text(slot.title).font(LullActivityFont.ui(14, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Text(slot.subtitle).font(LullActivityFont.ui(10.5, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1).minimumScaleFactor(0.55)
                    }
                }
            }
            .foregroundStyle(LullPalette.text)
            .frame(maxWidth: .infinity, minHeight: NowLayout.tileHeight(compact: compact), alignment: .leading)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.10)))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(slot.title), \(slot.subtitle)")
        .accessibilityIdentifier("watchTile")
    }

    /// Offline queue marker in the top row beside the baby: no vertical cost, never clipped, visible under the undo pill.
    private var offlineIndicator: some View {
        HStack(spacing: 3) {
            Circle().fill(LullPalette.overdue).frame(width: 6, height: 6)
            if !compact { Text("Offline").font(LullActivityFont.ui(10, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1) }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Offline, \(store.pendingCount) queued — syncs when online")
    }
}

/// Pure vertical-fit math for the Now pane. It never scrolls, so the Digital Crown pages straight to History.
enum NowLayout {
    static let usesScrollView = false
    static let spacing: CGFloat = 5

    static func primaryHeight(compact: Bool) -> CGFloat { compact ? 38 : 42 }
    static func tileHeight(compact: Bool) -> CGFloat { compact ? 36 : 42 }
    /// Room kept free at the top-right for the system clock, so the baby and offline marker never run into it.
    static func clockClearance(compact: Bool) -> CGFloat { compact ? 56 : 64 }
    /// The baby marker sits clear of the curved top-left bezel: inset from the left edge and down from the top.
    static func headerLeading(compact: Bool) -> CGFloat { compact ? 16 : 18 }
    static func headerTop(compact: Bool) -> CGFloat { compact ? 8 : 10 }

    static func topSpacer(screenHeight: CGFloat) -> CGFloat { max(0, screenHeight * 0.165 - 2) }

    /// Total height of the stacked content: spacer, hero (header + 4 + bar), primary pill, two tile rows, and 3 gaps between 4 children.
    static func totalHeight(screenHeight: CGFloat, compact: Bool) -> CGFloat {
        let hero = WatchHero.headerRowHeight(compact: compact) + WatchHero.barSpacing + WatchHero.barHeight
        return topSpacer(screenHeight: screenHeight) + hero + primaryHeight(compact: compact) + tileHeight(compact: compact) * 2 + spacing + spacing * 3
    }
}

/// The soft state tint over true black: warm while awake, twilight indigo asleep, calm orange overdue. Nothing lights the whole wrist.
struct WatchBackground: View {
    let tint: LullActivityPresentation.Tint
    let dimmed: Bool
    var body: some View {
        LinearGradient(colors: [tint.color.opacity(dimmed ? 0 : 0.22), .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.55))
            .ignoresSafeArea()
    }
}

/// The phase, its one target and the timer, with the zone bar under them. The header row has one constant height and the timer one constant
/// frame, so a tick never moves the bar, the pill or the tiles.
struct WatchHero: View {
    let state: WatchNowState
    let dimmed: Bool
    var compact = false

    static func headerRowHeight(compact: Bool) -> CGFloat { compact ? 34 : 38 }
    static func clockSize(compact: Bool) -> CGFloat { compact ? 22 : 26 }
    static func clockHeight(compact: Bool) -> CGFloat { compact ? 30 : 34 }
    /// The timer column's constant width: tabular SF Rounded digits, wide enough for "1:00:00" at the clock size.
    static func clockWidth(compact: Bool) -> CGFloat { compact ? 76 : 98 }
    static let barHeight: CGFloat = 3
    static let barSpacing: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: Self.barSpacing) {
            HStack(alignment: .center, spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3) {
                        Image(systemName: state.symbol).font(.system(size: 12, weight: .semibold))
                        Text(state.phaseLabel).font(LullActivityFont.ui(compact ? 13 : 14, .semibold)).lineLimit(1).minimumScaleFactor(0.5)
                    }
                    .foregroundStyle(state.tint.color)
                    // LUL-53 (CISO): the elapsed line and the subline are fixed strings and times, so they are not private; the name is
                    if let since = state.elapsedSince, let word = state.elapsedWord {
                        // LUL-70: "Awake 2 hr, 5 min" in place of the subline, ticked by the system
                        // digital ("Awake 2:05:13"): the words would not fit beside the clock column on one line
                        LullElapsedText.digital(LullActivityPresentation.Elapsed(word: word, since: since))
                            .font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1).minimumScaleFactor(0.62)
                    } else if let sub = state.subline {
                        Text(WatchAODRing.sentenceCase(sub)).font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1).minimumScaleFactor(0.62)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if state.clock != .none {
                    LullActivityClockText(clock: state.clock, countdownFrom: state.track.lowerBound)
                        .font(.system(size: Self.clockSize(compact: compact), weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(state.isOverdue ? LullPalette.overdue : LullPalette.text)
                        .lineLimit(1).minimumScaleFactor(0.68)
                        // a reserved column (room for "1:00:00"): the phase label beside it is laid out against a constant width, so it
                        // never regrows or shifts on a tick, or when 59:59 becomes 1:00:00
                        .frame(width: Self.clockWidth(compact: compact), height: Self.clockHeight(compact: compact), alignment: .trailing)
                }
            }
            .frame(height: Self.headerRowHeight(compact: compact))
            // LUL-79: no end, no bar; the pane never scrolls, so the slot stays (clear) and the pill and tiles never jump
            if state.track.showsBar {
                LullZoneBar(track: state.track, tint: state.tint.color, height: Self.barHeight)
                    .frame(height: Self.barHeight)
                    .opacity(dimmed ? 0.6 : 1)
            } else {
                Color.clear.frame(height: Self.barHeight)
            }
        }
        .padding(.leading, 4).padding(.trailing, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(state.phaseLabel)\(state.subline.map { ", \(WatchAODRing.sentenceCase($0))" } ?? "")")
    }
}

/// The baby on screen: a tappable pill with a switcher when the family has more than one baby, a quiet label with one. Always redacted
/// when the wrist is down.
struct BabyHeader: View {
    let store: WatchStore
    var open: () -> Void = {}
    /// False wrist down (LUL-53): the label only, never a button.
    var interactive = true

    var body: some View {
        if let baby = store.snapshot.activeBaby {
            let name = (baby.name?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "Baby"
            let label = HStack(spacing: 4) {
                LullBabyDot(index: baby.colorIndex ?? 0, size: 7)
                Text(name).font(LullActivityFont.ui(13, .semibold)).lineLimit(1)
                if store.hasSeveralBabies && interactive { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .foregroundStyle(LullPalette.text)
            .privacySensitive()
            if store.hasSeveralBabies && interactive {
                Button(action: open) { label.contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Switch baby")
            } else {
                label
            }
        }
    }
}
