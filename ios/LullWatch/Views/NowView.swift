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
                Text(store.alreadyAsleepNotice ?? "Already asleep").font(.headline).multilineTextAlignment(.center).accessibilityIdentifier("alreadyAsleep")
                Button("Done") { store.alreadyAsleepNotice = nil }.accessibilityIdentifier("alreadyAsleep.done")
            }
        }
        .sheet(isPresented: $showBabies) { BabySwitcherSheet(store: store) { showBabies = false } }
    }

    /// Wrist up: the state, the pill and the tiles, on the 20 s timeline.
    private var wristUp: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let state = store.nowState(at: context.date)
            let gap = NowLayout.sectionSpacing(compact: compact)
            GeometryReader { _ in
                ZStack(alignment: .top) {
                    WatchBackground(tint: state.tint, dimmed: dimmed)
                    VStack(spacing: gap) {
                        // LUL-149: baby-name row sits directly above WatchHero on its exact leading edge, clear of the system clock row.
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(alignment: .bottom, spacing: 5) {
                                BabyHeader(
                                    store: store,
                                    tapTargetHeight: NowLayout.babyTapTargetHeight(compact: compact),
                                    bottomInset: NowLayout.babyToHeroSpacing
                                ) { showBabies = true }
                                if store.pendingCount > 0 {
                                    offlineIndicator
                                        .padding(.bottom, NowLayout.babyToHeroSpacing)
                                        .layoutPriority(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(height: NowLayout.heroTop(compact: compact), alignment: .bottomLeading)
                            .padding(.leading, NowLayout.heroInnerLeading)
                            .padding(.trailing, NowLayout.heroInnerTrailing)
                            WatchHero(state: state, dimmed: dimmed, compact: compact, now: context.date)
                        }
                        primary(state)
                        tiles(state, now: context.date)
                    }
                    .padding(.horizontal, NowLayout.horizontalPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(edges: .top)
                    if let pill = store.undoPill, !dimmed {
                        VStack { Spacer(); UndoPillView(pill: pill) { store.undo() }.padding(.horizontal, NowLayout.horizontalPadding).padding(.bottom, 2).accessibilityIdentifier("undoPill") }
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
        let gap = NowLayout.sectionSpacing(compact: compact)
        return VStack(spacing: gap) {
            HStack(spacing: gap) { ForEach(Array(top.enumerated()), id: \.offset) { tile($0.element) } }
            HStack(spacing: gap) { ForEach(Array(bottom.enumerated()), id: \.offset) { tile($0.element, wide: bottom.count == 1) } }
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

    /// Offline queue marker inline after the baby's name: stays visible even when a long name truncates.
    private var offlineIndicator: some View {
        HStack(spacing: 3) {
            Circle().fill(LullPalette.overdue).frame(width: 6, height: 6)
            if !compact { Text("Offline").font(LullActivityFont.ui(10, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1) }
        }
        .frame(minHeight: NowLayout.babyRowHeight)
        .fixedSize()
        .layoutPriority(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Offline, \(store.pendingCount) queued — syncs when online")
    }
}

/// Pure vertical-fit and header-alignment math for the Now pane. It never scrolls, so the Digital Crown pages straight to History.
enum NowLayout {
    static let usesScrollView = false
    /// Outer VStack horizontal inset from the screen edge.
    static let horizontalPadding: CGFloat = 4
    /// `WatchHero`'s own horizontal padding inside the outer VStack (leading 4 -> 8 pt from screen edge; trailing 10 -> 14 pt).
    static let heroInnerLeading: CGFloat = 4
    static let heroInnerTrailing: CGFloat = 10
    /// Leading and trailing screen-edge insets shared by `WatchHero` and the baby-name row (both wrist-up and AOD).
    static let heroLeading: CGFloat = horizontalPadding + heroInnerLeading
    static let heroTrailing: CGFloat = horizontalPadding + heroInnerTrailing

    /// The baby-name row sits in its own row directly above `WatchHero` (LUL-149), clear of the top-right system clock.
    static let babyRowHeight: CGFloat = 16
    /// Vertical gap between the baby-name row and `WatchHero` (approved spec: 2–4 pt, use 3 pt).
    static let babyToHeroSpacing: CGFloat = 3
    static func babyRowTop(compact: Bool) -> CGFloat { compact ? 25 : 28 }
    /// Where `WatchHero` (wrist-up) and `WatchAODRingView` (wrist-down) start from the top screen edge.
    static func heroTop(compact: Bool) -> CGFloat { babyRowTop(compact: compact) + babyRowHeight + babyToHeroSpacing }
    /// Non-overlapping tap target height for the multi-baby switcher (`>= 44 pt` on every watch size, reclaiming the empty top-left space).
    static func babyTapTargetHeight(compact: Bool) -> CGFloat { heroTop(compact: compact) }
    /// Bottom padding for `WatchAODRingView`. On compact (42 mm, 223 pt), `WatchAODScreen` ignores the bottom safe area and uses 26 pt
    /// so the ring keeps its full 153 pt diameter (`223 - 44 - 26 = 153`) with zero fit-budget shrinkage.
    static func aodRingBottomPadding(compact: Bool) -> CGFloat { compact ? 26 : 2 }

    /// Screen-edge coordinates of the baby header row.
    static func headerLeading(compact: Bool) -> CGFloat { heroLeading }
    static func headerTop(compact: Bool) -> CGFloat { babyRowTop(compact: compact) }

    /// Vertical gap between hero ↔ primary, primary ↔ tiles, and the two tile rows (tightened on compact 41/42 mm so `WatchHero` never shrinks).
    static func sectionSpacing(compact: Bool) -> CGFloat { compact ? 4 : 5 }
    static func primaryHeight(compact: Bool) -> CGFloat { compact ? 38 : 42 }
    static func tileHeight(compact: Bool) -> CGFloat { compact ? 36 : 42 }

    /// Total height of the stacked content: header slot (`heroTop`), hero (header [+ full-width feed subline] + 4 + bar),
    /// primary pill, two tile rows, and 3 section gaps.
    static func totalHeight(screenHeight: CGFloat, compact: Bool, fullWidthSubline: Bool = false, hasClockLabel: Bool = false) -> CGFloat {
        let hero = WatchHero.heroHeight(compact: compact, fullWidthSubline: fullWidthSubline, hasClockLabel: hasClockLabel)
        let gap = sectionSpacing(compact: compact)
        return heroTop(compact: compact) + hero + primaryHeight(compact: compact) + tileHeight(compact: compact) * 2 + gap * 3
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
    var now: Date = Date()

    static func headerRowHeight(compact: Bool) -> CGFloat { compact ? 34 : 38 }
    /// LUL-134: taller header row when the big number has a small label directly under it (`"since feed"` / `"awake"`).
    static func labeledHeaderRowHeight(compact: Bool) -> CGFloat { compact ? 42 : 47 }
    /// Compact `phase + clock` row height when a full-width feed subline row sits underneath it (LUL-136 / LUL-137).
    static func fullWidthHeaderRowHeight(compact: Bool) -> CGFloat { compact ? 26 : 30 }
    static let fullWidthSublineHeight: CGFloat = 13
    static let fullWidthSublineSpacing: CGFloat = 2
    static func clockSize(compact: Bool) -> CGFloat { compact ? 22 : 26 }
    /// LUL-134: small label size directly under the big number (`"since feed"` / `"awake"`).
    static func clockLabelSize(compact: Bool) -> CGFloat { compact ? 10 : 11 }
    static func clockHeight(compact: Bool) -> CGFloat { compact ? 30 : 34 }
    /// The timer column's constant width: tabular SF Rounded digits, wide enough for "1:00:00" at the clock size.
    static func clockWidth(compact: Bool) -> CGFloat { compact ? 76 : 98 }
    static let barHeight: CGFloat = 3
    static let barSpacing: CGFloat = 4

    /// True when the subline carries a start side or bottle volume (`sublineFallback != nil`) and needs the full hero width under `phase + clock`.
    static func usesFullWidthSubline(_ state: WatchNowState) -> Bool {
        state.subline != nil && state.sublineFallback != nil
    }

    static func heroHeight(compact: Bool, fullWidthSubline: Bool = false, hasClockLabel: Bool = false) -> CGFloat {
        if fullWidthSubline {
            return fullWidthHeaderRowHeight(compact: compact) + fullWidthSublineSpacing + fullWidthSublineHeight + barSpacing + barHeight
        }
        let header = hasClockLabel ? labeledHeaderRowHeight(compact: compact) : headerRowHeight(compact: compact)
        return header + barSpacing + barHeight
    }

    var body: some View {
        let fullWidth = Self.usesFullWidthSubline(state)
        let hasClockLabel = state.clockLabel != nil && state.clock != .none
        let rowHeight = fullWidth
            ? Self.fullWidthHeaderRowHeight(compact: compact)
            : (hasClockLabel ? Self.labeledHeaderRowHeight(compact: compact) : Self.headerRowHeight(compact: compact))
        VStack(alignment: .leading, spacing: Self.barSpacing) {
            VStack(alignment: .leading, spacing: fullWidth ? Self.fullWidthSublineSpacing : 0) {
                HStack(alignment: .center, spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Image(systemName: state.symbol).font(.system(size: 12, weight: .semibold))
                            Text(state.phaseLabel).font(LullActivityFont.ui(compact ? 13 : 14, .semibold)).lineLimit(1).minimumScaleFactor(0.5)
                        }
                        .foregroundStyle(state.tint.color)
                        // LUL-53 (CISO): the elapsed line and the subline are fixed strings and times, so they are not private; the name is
                        if !fullWidth {
                            if state.isFeedPhase, let sub = state.subline {
                                WatchFeedSubline(primary: WatchAODRing.sentenceCase(sub), fallback: state.sublineFallback.map(WatchAODRing.sentenceCase))
                            } else if let since = state.elapsedSince, let word = state.elapsedWord {
                                // LUL-70: "Awake 2 hr, 5 min" in place of the subline, ticked by the system
                                // digital ("Awake 2:05:13"): the words would not fit beside the clock column on one line
                                LullElapsedText.digital(LullActivityPresentation.Elapsed(word: word, since: since))
                                    .font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1).minimumScaleFactor(0.62)
                            } else if let sub = state.subline {
                                WatchFeedSubline(primary: WatchAODRing.sentenceCase(sub), fallback: state.sublineFallback.map(WatchAODRing.sentenceCase))
                            }
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    if state.clock != .none {
                        if !fullWidth, let clockLabel = state.clockLabel {
                            VStack(alignment: .trailing, spacing: 0) {
                                LullActivityClockText(clock: state.clock, countdownFrom: state.track.lowerBound)
                                    .font(.system(size: Self.clockSize(compact: compact), weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(state.isOverdue ? LullPalette.overdue : LullPalette.text)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                                Text(clockLabel)
                                    .font(LullActivityFont.ui(Self.clockLabelSize(compact: compact), .medium, relativeTo: .caption2))
                                    .foregroundStyle(LullPalette.dim)
                                    .lineLimit(1).minimumScaleFactor(0.55)
                            }
                            .frame(width: Self.clockWidth(compact: compact),
                                   height: rowHeight,
                                   alignment: .trailing)
                        } else {
                            LullActivityClockText(clock: state.clock, countdownFrom: state.track.lowerBound)
                                .font(.system(size: Self.clockSize(compact: compact), weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(state.isOverdue ? LullPalette.overdue : LullPalette.text)
                                .lineLimit(1).minimumScaleFactor(0.68)
                                // a reserved column (room for "1:00:00"): the phase label beside it is laid out against a constant width, so it
                                // never regrows or shifts on a tick, or when 59:59 becomes 1:00:00
                                .frame(width: Self.clockWidth(compact: compact),
                                       height: fullWidth ? Self.fullWidthHeaderRowHeight(compact: compact) : Self.clockHeight(compact: compact),
                                       alignment: .trailing)
                        }
                    }
                }
                .frame(height: rowHeight)
                if fullWidth, let sub = state.subline {
                    if let clockLabel = state.clockLabel, state.clock != .none {
                        // LUL-134: keep Row 1 clock at full clockSize(compact:) and place clockLabel right-aligned on Row 2 beside the feed subline
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            WatchFeedSubline(primary: WatchAODRing.sentenceCase(sub), fallback: state.sublineFallback.map(WatchAODRing.sentenceCase))
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            Text(clockLabel)
                                .font(LullActivityFont.ui(Self.clockLabelSize(compact: compact), .medium, relativeTo: .caption2))
                                .foregroundStyle(LullPalette.dim)
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .layoutPriority(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: Self.fullWidthSublineHeight, maxHeight: Self.fullWidthSublineHeight, alignment: .leading)
                    } else {
                        WatchFeedSubline(primary: WatchAODRing.sentenceCase(sub), fallback: state.sublineFallback.map(WatchAODRing.sentenceCase))
                            .frame(maxWidth: .infinity, minHeight: Self.fullWidthSublineHeight, maxHeight: Self.fullWidthSublineHeight, alignment: .leading)
                    }
                }
            }
            // LUL-79: no end, no bar; the pane never scrolls, so the slot stays (clear) and the pill and tiles never jump
            if state.track.showsBar {
                LullZoneBar(track: state.track, tint: state.tint.color, height: Self.barHeight)
                    .frame(height: Self.barHeight)
                    .opacity(dimmed ? 0.6 : 1)
            } else {
                Color.clear.frame(height: Self.barHeight)
            }
        }
        .padding(.leading, NowLayout.heroInnerLeading).padding(.trailing, NowLayout.heroInnerTrailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.heroAccessibilityLabel(at: now))
    }
}

/// LUL-136 / LUL-137: shows the full feed subline (`"Feed 10:30a · start R"`, `"Feed 10:30a · ~115 ml"`) when it fits on one line;
/// on narrow/compact wrists (41/42 mm), drops the side or volume to the time-only fallback so the time is never truncated.
struct WatchFeedSubline: View {
    let primary: String
    let fallback: String?

    var body: some View {
        if let fallback {
            ViewThatFits(in: .horizontal) {
                Text(primary)
                    .font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                Text(fallback)
                    .font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim)
                    .lineLimit(1).minimumScaleFactor(0.62)
            }
        } else {
            Text(primary)
                .font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim)
                .lineLimit(1).minimumScaleFactor(0.62)
        }
    }
}

/// The baby on screen: a tappable pill with a switcher when the family has more than one baby, a quiet label with one. Always redacted
/// when the wrist is down.
struct BabyHeader: View {
    let store: WatchStore
    /// False wrist down (LUL-53): the label only, never a button.
    var interactive = true
    /// Full height of the top header slot (`>= 44 pt` wrist up), reclaiming empty space above the name row for the switcher tap target.
    var tapTargetHeight: CGFloat? = nil
    /// Gap kept between the name row and `WatchHero` below it when `tapTargetHeight` is set.
    var bottomInset: CGFloat = 0
    var open: () -> Void = {}

    var body: some View {
        if let baby = store.snapshot.activeBaby {
            let name = (baby.name?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "Baby"
            let pill = HStack(spacing: 4) {
                LullBabyDot(index: baby.colorIndex ?? 0, size: 7)
                Text(name)
                    .font(LullActivityFont.ui(13, .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if store.hasSeveralBabies && interactive { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .foregroundStyle(LullPalette.text)
            .frame(minHeight: NowLayout.babyRowHeight, alignment: .leading)
            .privacySensitive()
            if store.hasSeveralBabies && interactive {
                Button(action: open) {
                    if let height = tapTargetHeight {
                        pill
                            .padding(.bottom, bottomInset)
                            .frame(minWidth: 44, minHeight: height, maxHeight: height, alignment: .bottomLeading)
                            .contentShape(Rectangle())
                    } else {
                        pill.contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch baby")
            } else if let height = tapTargetHeight {
                pill
                    .padding(.bottom, bottomInset)
                    .frame(height: height, alignment: .bottomLeading)
            } else {
                pill
            }
        }
    }
}
