import SwiftUI
import WatchKit

/// Screen 1: Now and Quick-Log. The state, one big pill (Asleep / Woke up) and the tiles: Bottle | Breast, then Diaper (awake) or Stir | Diaper
/// (asleep). Bottle, Breast and Diaper open a quick-pick card.
struct NowView: View {
    let store: WatchStore
    @Environment(\.isLuminanceReduced) private var systemDimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
    /// Non-accessibility sizes use the exact fixed-height layout (no ScrollView); accessibility sizes wrap in a vertical ScrollView
    /// so `WatchHero` keeps its natural height and never shrinks Line 1 or collides with `BabyHeader`.
    private var wristUp: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let state = store.nowState(at: context.date)
            let isAX = NowLayout.usesAccessibilityScroll(for: dynamicTypeSize)
            GeometryReader { _ in
                ZStack(alignment: .top) {
                    WatchBackground(tint: state.tint, dimmed: dimmed)
                    if isAX {
                        ScrollView(.vertical) {
                            nowColumn(state: state, now: context.date, accessibilityLayout: true)
                                .padding(.bottom, 8)
                        }
                        .ignoresSafeArea(edges: .top)
                    } else {
                        nowColumn(state: state, now: context.date, accessibilityLayout: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .ignoresSafeArea(edges: .top)
                    }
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

    private func nowColumn(state: WatchNowState, now: Date, accessibilityLayout isAX: Bool) -> some View {
        let hasHeroSubline = !isAX && state.isOverdue && state.isFeedPhase && state.lastFeedAt != nil
        let gap = NowLayout.sectionSpacing(compact: compact, hasHeroSubline: hasHeroSubline)
        return VStack(spacing: gap) {
            // LUL-149: baby-name row sits directly above WatchHero on its exact leading edge, clear of the system clock row.
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 5) {
                    BabyHeader(
                        store: store,
                        tapTargetHeight: isAX ? nil : NowLayout.babyTapTargetHeight(compact: compact),
                        bottomInset: isAX ? 0 : NowLayout.babyToHeroSpacing
                    ) { showBabies = true }
                    if store.pendingCount > 0 {
                        offlineIndicator
                            .padding(.bottom, isAX ? 0 : NowLayout.babyToHeroSpacing)
                            .layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, isAX ? NowLayout.babyRowTop(compact: compact) : 0)
                .padding(.bottom, isAX ? NowLayout.babyToHeroSpacing : 0)
                .frame(minHeight: NowLayout.heroTop(compact: compact),
                       maxHeight: isAX ? nil : NowLayout.heroTop(compact: compact),
                       alignment: .bottomLeading)
                .padding(.leading, NowLayout.heroInnerLeading)
                .padding(.trailing, NowLayout.heroInnerTrailing)
                WatchHero(state: state, dimmed: dimmed, compact: compact, now: now, calendar: store.snapshotCalendar)
            }
            primary(state)
            tiles(state, now: now)
        }
        .padding(.horizontal, NowLayout.horizontalPadding)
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
                        Text(slot.subtitle)
                            .font(LullActivityFont.ui(10.5, slot.subtitleAccent ? .semibold : .medium))
                            .foregroundStyle(slot.subtitleAccent ? LullPalette.sand : LullPalette.dim)
                            .lineLimit(1).minimumScaleFactor(slot.subtitleAccent ? 0.8 : 0.55)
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
        .accessibilityLabel("\(slot.title), \(slot.spokenSubtitle ?? slot.subtitle)")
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
    /// Accessibility text sizes allow vertical scrolling so `WatchHero` keeps its natural intrinsic height without squeezing Line 1 or overlapping `BabyHeader`.
    static func usesAccessibilityScroll(for size: DynamicTypeSize) -> Bool { size.isAccessibilitySize }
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
    /// LUL-194: tightens vertical section spacing by 1 pt on compact 41 mm screens when the 3rd-line overdue feed subline is shown so total height stays <= 215 pt.
    static func sectionSpacing(compact: Bool, hasHeroSubline: Bool) -> CGFloat { (compact && hasHeroSubline) ? 3 : sectionSpacing(compact: compact) }
    static func primaryHeight(compact: Bool) -> CGFloat { compact ? 38 : 42 }
    static func tileHeight(compact: Bool) -> CGFloat { compact ? 36 : 42 }

    /// Total height of the stacked content: header slot (`heroTop`), calm-stack hero (2 lines + 4 + bar),
    /// primary pill, two tile rows, and 3 section gaps.
    static func totalHeight(screenHeight: CGFloat, compact: Bool) -> CGFloat {
        let hero = WatchHero.heroHeight(compact: compact)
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

/// LUL-134 (Option A Calm Stack): left-aligned 2-line Watch `Now` hero with 2 sizes (no icon, no right-aligned split timer):
/// Line 1 = state title in state accent colour; Line 2 = white bold number + quiet grey context words.
/// Wraps cleanly onto a 3rd line at largest Watch text sizes without shrinking or clipping.
struct WatchHero: View {
    let state: WatchNowState
    let dimmed: Bool
    var compact = false
    var now: Date = Date()
    var calendar: Calendar = .current

    static func titleSize(compact: Bool) -> CGFloat { compact ? 17 : 19 }
    static func detailSize(compact: Bool) -> CGFloat { compact ? 13 : 14 }
    static func headerRowHeight(compact: Bool) -> CGFloat { compact ? 38 : 42 }
    static let titleMinimumScale: CGFloat = 0.6
    static let axTitleMinimumScale: CGFloat = 0.85
    static let minTitleOverDetailDelta: CGFloat = 3
    static let barHeight: CGFloat = 3
    static let barSpacing: CGFloat = 4

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var compactTitleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .headline) private var standardTitleSize: CGFloat = 19
    @ScaledMetric(relativeTo: .footnote) private var compactDetailSize: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) private var standardDetailSize: CGFloat = 14

    /// Guarantees Line 1 title stays strictly larger than Line 2 detail at every Dynamic Type size,
    /// even when `.footnote` scales faster than `.headline` at watchOS accessibility sizes.
    static func effectiveTitleSize(titleScaled: CGFloat, detailScaled: CGFloat) -> CGFloat {
        max(titleScaled, detailScaled + minTitleOverDetailDelta)
    }

    static func heroHeight(compact: Bool) -> CGFloat {
        headerRowHeight(compact: compact) + barSpacing + barHeight
    }

    var body: some View {
        let calm = WatchNowCalmStack.from(state: state, now: now, calendar: calendar)
        let isAX = dynamicTypeSize.isAccessibilitySize
        let detailPt = compact ? compactDetailSize : standardDetailSize
        let titlePt = Self.effectiveTitleSize(titleScaled: compact ? compactTitleSize : standardTitleSize, detailScaled: detailPt)
        VStack(alignment: .leading, spacing: (calm.subline != nil && !calm.showsBar) ? 0 : Self.barSpacing) {
            VStack(alignment: .leading, spacing: (calm.subline != nil && compact && !isAX) ? 0 : 1) {
                Text(calm.title)
                    .font(.custom("Inter", fixedSize: titlePt).weight(.semibold))
                    .foregroundStyle(calm.tint.color)
                    .lineLimit(isAX ? 2 : 1)
                    .minimumScaleFactor(isAX ? Self.axTitleMinimumScale : Self.titleMinimumScale)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                if calm.line2 != .none {
                    line2Text(calm.line2)
                        .monospacedDigit()
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let sub = calm.subline {
                    overdueFeedSubline(sub, fallback: calm.sublineFallback)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: Self.headerRowHeight(compact: compact), alignment: .leading)
            // LUL-79 + LUL-134: only bounded countdown phases draw the bar; the slot stays (clear) so pill and tiles never jump
            if calm.showsBar {
                LullZoneBar(track: state.track, tint: state.tint.color, height: Self.barHeight)
                    .frame(height: Self.barHeight)
                    .opacity(dimmed ? 0.6 : 1)
            } else if calm.subline == nil {
                Color.clear.frame(height: Self.barHeight)
            }
        }
        .padding(.leading, NowLayout.heroInnerLeading).padding(.trailing, NowLayout.heroInnerTrailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(calm.spoken)
    }

    /// LUL-194: single-line overdue feed subline ("fed 3h 40m ago · ~4 oz"), dropping volume before "fed …" when tight.
    @ViewBuilder private func overdueFeedSubline(_ full: String, fallback: String?) -> some View {
        let size: CGFloat = compact ? 10.5 : 12
        let font = LullActivityFont.ui(size, .medium, relativeTo: .caption2)
        Group {
            if let fallback {
                ViewThatFits(in: .horizontal) {
                    Text(full).fixedSize()
                    Text(fallback).lineLimit(1).minimumScaleFactor(0.8)
                }
            } else {
                Text(full).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .font(font)
        .monospacedDigit()
        .foregroundStyle(LullPalette.dim)
    }

    private func emphasis(_ text: Text) -> Text {
        text
            .font(.system(size: compact ? compactDetailSize : standardDetailSize, weight: .bold, design: .rounded))
            .foregroundStyle(LullPalette.text)
    }

    private func muted(_ text: String) -> Text {
        Text(text)
            .font(LullActivityFont.ui(Self.detailSize(compact: compact), .medium, relativeTo: .footnote))
            .foregroundStyle(LullPalette.dim)
    }

    private func line2Text(_ line2: WatchNowCalmStack.Line2) -> Text {
        switch line2 {
        case .emphasisThenMuted(let e, let m):
            return emphasis(Text(e)) + muted(m)
        case .mutedThenEmphasis(let m, let e):
            return muted(m) + emphasis(Text(e))
        case .mutedOnly(let m):
            return muted(m)
        case .liveTimer(let from, let m):
            let timer = Text(timerInterval: from...from.addingTimeInterval(LullActivityClockText.countUpSpan), countsDown: false)
            return emphasis(timer) + muted(m)
        case .liveLate(let from, let eSuffix, let m):
            let timer = Text(timerInterval: from...from.addingTimeInterval(LullActivityClockText.countUpSpan), countsDown: false)
            return emphasis(timer) + emphasis(Text(eSuffix)) + muted(m)
        case .none:
            return Text("")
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
