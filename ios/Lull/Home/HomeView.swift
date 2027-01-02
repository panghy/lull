import SwiftUI

struct HomeView: View {
    @Bindable var store: AppStore
    @Bindable private var family = AppEnvironment.shared.family
    @Bindable private var billing = AppEnvironment.shared.billing
    @State private var showPlanPicker = false
    var openFeed: () -> Void
    /// A predicted feed's Log it: the Feeding card, prefilled with it (nothing logged until it is saved).
    var openPredictedFeed: (FeedPrefill) -> Void = { _ in }
    var openAsleep: () -> Void
    var openAwake: () -> Void
    /// A decision button that needs the normal sheet (Putting down, Waking now, Feeding).
    var openDecision: (DecisionFollowUp) -> Void = { _ in }
    /// Opens Chat with a message to edit and send ("Ask about this nap").
    var openChat: (String) -> Void = { _ in }
    /// Manage babies, from the switcher: the Babies section of Settings.
    var openSettings: () -> Void = {}
    /// "Now showing Mia" with Undo, after a switch.
    @State private var babyToast: BabySwitcher.Toast?
    /// The Stirring card, for the sleep that was open when it opened.
    @State private var stirCard: StirCardItem?
    /// The status in full, opened from a cut status card.
    @State private var statusFull: StatusFull?
    /// LUL-81: the bottle whose Took less editor is open.
    @State private var tookLessFor: EventDTO?
    /// Back asleep (after a stir) or Up for the day (awake late at night), from the status card's line.
    @State private var nightCard: NightCardItem?
    enum NightCardItem: String, Identifiable { case backAsleep, upForTheDay; var id: String { rawValue } }
    struct StirCardItem: Identifiable { let id = UUID(); let sleepID: String? }
    /// Where an iPad/Duo ring card popover is anchored: the ring itself or a tapped Coming up timeline row (LUL-185).
    enum RingPopoverSource: Equatable { case ring, timeline }
    /// A sheet opened from the ring (or a Coming up timeline row): an entry's editor, the list behind a "…" marker, or a sleep/feed card.
    @State private var ringSheet: RingSheet?
    @State private var ringPopoverSource: RingPopoverSource = .ring
    /// Where the popover's arrow points (the tapped target, in the ring box's coordinates).
    @State private var ringAnchor: CGRect = .zero
    /// Where a timeline-row popover's arrow points (in HomeView's coordinates, relative to `pageFrame.origin`).
    @State private var timelineAnchor: CGRect = .zero
    /// The page's safe area and the ring's box, in the window: where a ring popup has room (RingPopover.placement).
    @State private var pageFrame: CGRect = .zero
    @State private var ringBoxFrame: CGRect = .zero
    /// Where the open ring popup goes (under, over or beside its target), or nil for the card: worked out when it is opened, with it (presentRing).
    @State private var ringPlacement: RingPopover.Placement?
    /// An entry of the Today timeline opened (a form sheet).
    @State private var timelineSheet: RingSheet?
    /// What to do once the ring's sheet has gone (another sheet, or Chat, cannot open over it).
    @State private var afterRingSheet: (() -> Void)?
    enum RingSheet: Identifiable {
        case edit(EventDTO)
        /// The feeds and diapers behind a "…" marker: a popover at the marker, on the iPhone too.
        case entries([String])
        case current(CurrentSleepCard)
        case planned(PlannedSleepCard)
        /// A past nap in full (the iPad; the iPhone opens the editor).
        case pastNap(PadNapDetail)
        /// A predicted feed's card (a popover at its ghost, on the iPhone too).
        case predicted(FeedPrediction)
        /// A stir's card (a popover at its badge, on the iPhone too).
        case stir(StirCard)
        case decision(EventDTO)
        /// LUL-186: the Woke up card, from the timeline's Woke up row (a form sheet everywhere, never a popover).
        case wakeUp(WakeUpTarget)
        var id: String {
            switch self {
            case .edit(let e): "edit-\(e.id)"
            case .entries(let ids): "entries-\(ids.joined(separator: ","))"
            case .current(let c): "current-\(c.sleepID)"
            case .planned(let c): "planned-\(c.rowID)"
            case .pastNap(let n): "nap-\(n.sleepID)"
            case .predicted(let p): "predicted-\(p.id)"
            case .stir(let c): "stir-\(c.stirID)"
            case .decision(let e): "decision-\(e.id)"
            case .wakeUp(let t): t.id
            }
        }
    }

    @Environment(\.layoutMode) private var mode
    @Environment(\.contentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The zone bar's height and the rest of the pinned section's (status or decision, buttons, feed bar), each measured on its own so
    /// where the bar goes does not change them: the ring is sized so its anchor times stay above the pinned section (see `HomeFit`).
    @State private var zoneBarHeight: Double = 0
    /// Beside the rail in one column: the scroll's visible height and the status card's (with the buttons), rounded to the point.
    @State private var railVisible: Double = 0
    @State private var railStatusHeight: Double = 0
    @State private var pinnedRestHeight: Double = 0
    @State private var latestPinnedRestHeight: Double = 0
    /// The ring page's scroll (how much, how much shows, how far), for the ring's centring and the "more below" hint.
    @State private var homeScroll = HomeScroll.Signal()
    @State private var homeScrollPosition = ScrollPosition(edge: .top)
    /// The one-column page beside the rail: Home tapped again scrolls it back to the ring.
    @State private var railScrollPosition = ScrollPosition(edge: .top)
    /// The "more below" chevron was dismissed by a scroll: for as long as Home stays in the view tree (a tab switch keeps it, a relaunch or
    /// a fold/unfold that rebuilds Home shows the hint again once).
    @State private var chevronDismissed = false

    /// Immutable action callbacks shared across HomeView's nominal layout subviews.
    private struct HomeActions {
        let openFeed: () -> Void
        let openPredictedFeed: (FeedPrefill) -> Void
        let openAsleep: () -> Void
        let openAwake: () -> Void
        let openDecision: (DecisionFollowUp) -> Void
        let openChat: (String) -> Void
        let openSettings: () -> Void
        let openTimeline: (TodayTimeline.Entry, CGRect) -> Void
        let openRing: (RingTarget.Action) -> Void
        let presentRing: (RingSheet) -> Void
        let closeRingSheet: (@escaping () -> Void) -> Void
        let resnapPager: (LayoutMode, CGFloat, CGFloat) -> Bool
    }

    private var homeActions: HomeActions {
        HomeActions(
            openFeed: openFeed,
            openPredictedFeed: openPredictedFeed,
            openAsleep: openAsleep,
            openAwake: openAwake,
            openDecision: openDecision,
            openChat: openChat,
            openSettings: openSettings,
            openTimeline: { entry, anchor in openTimeline(entry, anchor: anchor) },
            openRing: { openRing($0) },
            presentRing: { presentRing($0) },
            closeRingSheet: { closeRingSheet(then: $0) },
            resnapPager: { mode, width, offsetX in resnapPagerIfNeeded(mode: mode, width: width, offsetX: offsetX) }
        )
    }

    var body: some View {
        let actions = homeActions
        GeometryReader { geo in
            // Home shows no seconds: it is built once a minute, with its model built once per tick. Only the Undo line has a short timer.
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                let now = store.now
                let h = store.home
                let stale = store.planStaleShown
                switch mode {
                case .compact: phoneLayout(h, now: now, stale: stale, width: geo.size.width, height: geo.size.height)
                case .wide: wideLayout(h, now: now, stale: stale, size: geo.size, safeBottom: geo.safeAreaInsets.bottom)
                case .rail:
                    // beside the rail: two panes (the ring, and a 340 pt pane with the status, buttons and feed) when the content area has
                    // room, else one column that scrolls: the ring, the status and buttons, then the feed
                    if LayoutMode.homeHasSecondPane(.rail, contentWidth: contentWidth > 0 ? contentWidth : geo.size.width, isLandscape: geo.size.width > geo.size.height) {
                        wideLayout(h, now: now, stale: stale, size: geo.size, safeBottom: geo.safeAreaInsets.bottom, side: LayoutMode.secondaryPaneWidth)
                    } else {
                        railColumnLayout(h, now: now, stale: stale, size: geo.size, safeBottom: geo.safeAreaInsets.bottom)
                    }
                }
            }
        }
        .modifier(LifecycleModifier(
            homePage: $homePage,
            pagerPosition: $pagerPosition,
            homeScrollPosition: $homeScrollPosition,
            railScrollPosition: $railScrollPosition,
            handoff: $handoff,
            pagerShown: pagerShown,
            inBackground: $inBackground,
            pinnedRestHeight: $pinnedRestHeight,
            latestPinnedRestHeight: latestPinnedRestHeight,
            pageInsets: $pageInsets,
            latestPageInsets: latestPageInsets,
            hasPageInsets: hasPageInsets,
            pagerGeo: pagerGeo,
            babyToast: $babyToast,
            pageFrame: $pageFrame,
            resnapPager: actions.resnapPager
        ))
        .modifier(SheetPresentationsModifier(
            store: store,
            family: family,
            stirCard: $stirCard,
            statusFull: $statusFull,
            tookLessFor: $tookLessFor,
            nightCard: $nightCard,
            ringSheet: $ringSheet,
            ringPlacement: ringPlacement,
            afterRingSheet: $afterRingSheet,
            actions: actions
        ))
        .modifier(TimelinePresentationsModifier(
            store: store,
            billing: billing,
            ringSheet: $ringSheet,
            ringPopoverSource: ringPopoverSource,
            ringPlacement: ringPlacement,
            timelineAnchor: timelineAnchor,
            afterRingSheet: $afterRingSheet,
            timelineSheet: $timelineSheet,
            showPlanPicker: $showPlanPicker,
            nightCard: $nightCard,
            launchReadiness: $launchReadiness,
            homePresentationOpen: homePresentationOpen,
            actions: actions
        ))
    }

    private struct LifecycleModifier: ViewModifier {
        @Binding var homePage: Int?
        @Binding var pagerPosition: ScrollPosition
        @Binding var homeScrollPosition: ScrollPosition
        @Binding var railScrollPosition: ScrollPosition
        @Binding var handoff: StatsHandoff
        let pagerShown: Bool
        @Binding var inBackground: Bool
        @Binding var pinnedRestHeight: Double
        let latestPinnedRestHeight: Double
        @Binding var pageInsets: EdgeInsets
        let latestPageInsets: EdgeInsets
        let hasPageInsets: Bool
        let pagerGeo: PagerGeometry
        @Binding var babyToast: BabySwitcher.Toast?
        @Binding var pageFrame: CGRect
        let resnapPager: (LayoutMode, CGFloat, CGFloat) -> Bool

        #if DEBUG
        @Environment(\.layoutInitialBabyToast) private var layoutInitialBabyToast
        #endif
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.statsHandoff) private var statsHandoff
        @Environment(\.homeRetap) private var homeRetap
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.layoutMode) private var mode

        func body(content: Content) -> some View {
            content
                // Stats left the rail for Home (a narrowing window): the pager turns to its Stats page now if it shows, else on its next appearance
                // deferred, as on appearing: the pager's first scroll (its default anchor) cannot override it
                // Home's tab tapped again: back to the ring (the pager's ring page, the top of the page), animated unless Reduce Motion is on
                .onChange(of: homeRetap) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        let next = HomePages.afterRetap(homePage)
                        homePage = next
                        if let next { pagerPosition.scrollTo(id: next) }
                        homeScrollPosition.scrollTo(edge: .top)
                        railScrollPosition.scrollTo(edge: .top)
                    }
                }
                .onChange(of: statsHandoff) {
                    if handoff.handoff(pagerShown: pagerShown) == .turnNow {
                        Task { @MainActor in
                            var t = Transaction()
                            t.disablesAnimations = true
                            withTransaction(t) {
                                homePage = HomePages.stats
                                pagerPosition.scrollTo(id: HomePages.stats)
                            }
                        }
                    }
                }
                .onChange(of: mode) { _, m in if m.usesRail { handoff.railShown() } }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        inBackground = true
                    case .active:
                        inBackground = false
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            if latestPinnedRestHeight > 0, pinnedRestHeight != latestPinnedRestHeight {
                                pinnedRestHeight = latestPinnedRestHeight
                            }
                            if hasPageInsets, pageInsets != latestPageInsets {
                                pageInsets = latestPageInsets
                            }
                        }
                        if HomePages.usesPages(mode) {
                            if !resnapPager(mode, pagerGeo.width, pagerGeo.offsetX),
                               pagerPosition.viewID(type: Int.self) == nil {
                                var restore = Transaction()
                                restore.disablesAnimations = true
                                withTransaction(restore) {
                                    pagerPosition.scrollTo(id: homePage ?? HomePages.initial)
                                }
                            }
                        }
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
                #if DEBUG
                .onAppear { if babyToast == nil, let t = layoutInitialBabyToast { babyToast = t } }
                #endif
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
        }
    }

    private struct SheetPresentationsModifier: ViewModifier {
        @Bindable var store: AppStore
        @Bindable var family: FamilyModel
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode
        @Environment(\.headerTop) private var headerTop

        func body(content: Content) -> some View {
            content
                // Stirring opens the same modal as Feeding, Awake and Asleep (a form sheet on the iPad, never a popover that can be cropped)
                .sheet(item: $stirCard) { c in StirDetailsSheet(store: store, sleepID: c.sleepID).formSheet() }
                .sheet(item: $statusFull) { f in StatusFullCard(full: f, now: store.now, calendar: store.calendar).formSheet() }
                .sheet(item: $tookLessFor) { e in
                    TookLessSheet(event: e, unit: store.volumeUnit) { d in store.answerBottle(e, d.answer, offered: d.offered, took: d.took) }
                }
                .sheet(item: $nightCard) { c in
                    switch c {
                    case .backAsleep: BackAsleepSheet(store: store).formSheet()
                    case .upForTheDay: UpForTheDaySheet(store: store).formSheet()
                    }
                }
                // someone joined the family: a quiet one-time banner under the header
                .overlay(alignment: .top) {
                    if let n = family.joinNotice {
                        FamilyNoticeBanner(notice: n, initial: String(n.title.first ?? "?")) { withAnimation { family.dismissJoinNotice() } }
                            .padding(.horizontal, 20).padding(.top, 56 + headerTop).transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                // the card: the system's own sheet with the card's content and detents, on the iPhone and, where a popover does not fit, on the iPad
                .sheet(item: Binding(get: { ringSheet.flatMap { HomeView.asPopover($0, mode: mode, placement: ringPlacement) ? nil : $0 } },
                                     set: { if $0 == nil { if ringSheet.map({ !HomeView.asPopover($0, mode: mode, placement: ringPlacement) }) == true { ringSheet = nil } } else { ringSheet = $0 } }),
                       onDismiss: { let next = afterRingSheet; afterRingSheet = nil; next?() }) { s in
                    RingSheetContentView(store: store, sheet: s, inPopover: false, ringSheet: $ringSheet, nightCard: $nightCard, actions: actions)
                }
        }
    }

    private struct TimelinePresentationsModifier: ViewModifier {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        @Binding var ringSheet: RingSheet?
        let ringPopoverSource: RingPopoverSource
        let ringPlacement: RingPopover.Placement?
        let timelineAnchor: CGRect
        @Binding var afterRingSheet: (() -> Void)?
        @Binding var timelineSheet: RingSheet?
        @Binding var showPlanPicker: Bool
        @Binding var nightCard: NightCardItem?
        @Binding var launchReadiness: HomeLaunchReadiness
        let homePresentationOpen: Bool
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        func body(content: Content) -> some View {
            content
                // LUL-185: Coming up ring cards opened from the Today timeline anchor their iPad/Duo popover directly to the tapped row
                .popover(item: Binding(get: { ringPopoverSource == .timeline ? ringSheet.flatMap { HomeView.asPopover($0, mode: mode, placement: ringPlacement) ? $0 : nil } : nil },
                                       set: { if $0 == nil { if ringPopoverSource == .timeline { ringSheet = nil } } else { ringSheet = $0 } }),
                         attachmentAnchor: .rect(.rect(timelineAnchor)), arrowEdge: ringPlacement?.arrowEdge ?? .top) { s in
                    RingSheetContentView(store: store, sheet: s, inPopover: true, ringSheet: $ringSheet, nightCard: $nightCard, actions: actions)
                        .frame(width: HomeView.popoverWidth(s, textSize: dynamicTypeSize))
                        .frame(minHeight: HomeView.popoverMinHeight(s, textSize: dynamicTypeSize))
                        .presentationCompactAdaptation(.sheet)
                        .presentationBackground(PadPopover.background)
                        .onDisappear { let next = afterRingSheet; afterRingSheet = nil; next?() }
                }
                .sheet(item: $timelineSheet) { s in
                    if case .entries(let ids) = s {
                        // a timeline feed group: the same list, with its own editor (the ring's sheet state is not this one)
                        TimelineEntriesSheet(store: store, ids: ids, padDetail: RingPopover.usesPopover(mode)).formSheet()
                    } else {
                        RingSheetContentView(store: store, sheet: s, inPopover: false, ringSheet: $ringSheet, nightCard: $nightCard, actions: actions).formSheet()
                    }
                }
                .sheet(isPresented: $showPlanPicker) {
                    PlanPickerSheet(billing: billing, isOwner: store.isFamilyOwner, ownerName: store.familyOwnerName, source: .home, now: { store.now }, calendar: store.calendar) {
                        Task { await store.refresh(showPlanning: true) }
                    }
                }
                // a card or sheet opened from Home: not the calm moment the rating prompt waits for (LUL-8)
                .onChange(of: homePresentationOpen) { _, open in if open { store.ratingPrompt?.cancel() } }
                // LUL-148: bounded 300 ms fallback so compact Home never stays hidden if any measurement callback is skipped.
                .task(id: mode == .compact && launchReadiness.needsFallbackTimer) {
                    guard mode == .compact && launchReadiness.needsFallbackTimer else { return }
                    try? await Task.sleep(for: HomeLaunchReadiness.fallbackTimeout)
                    guard !Task.isCancelled, !launchReadiness.hasSettled else { return }
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { launchReadiness.markTimedOut() }
                }
        }
    }

    private var homePresentationOpen: Bool {
        stirCard != nil || statusFull != nil || nightCard != nil || ringSheet != nil || timelineSheet != nil || showPlanPicker
    }

    /// `inPopover`: shown in a popover on the iPad (a ring card then has its own width and height).
    private func ringSheetContent(_ s: RingSheet, inPopover: Bool = false) -> some View {
        RingSheetContentView(store: store, sheet: s, inPopover: inPopover, ringSheet: $ringSheet, nightCard: $nightCard, actions: homeActions)
    }

    private struct RingSheetContentView: View {
        @Bindable var store: AppStore
        let sheet: RingSheet
        let inPopover: Bool
        @Binding var ringSheet: RingSheet?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode

        var body: some View {
            switch sheet {
            case .edit(let e): EventEditor(store: store, event: e)
            case .entries(let ids):
                if RingPopover.usesPopover(mode) {
                    // the iPad: each entry in full, with an Edit button
                    let es = store.events.filter { ids.contains($0.id) && !$0.deleted }
                    PadEntryGroupPopover(group: PadEntryGroup(entries: es, events: store.events, isNight: store.home.isNight, calendar: store.calendar, plan: store.plan,
                                                              account: store.familyAccount(), unit: store.volumeUnit),
                                         palette: store.home.isNight ? .night : .day,
                                         onBackAsleep: HomeView.groupOffersBackAsleep(es, store: store) ? { actions.closeRingSheet { nightCard = .backAsleep } } : nil,
                                         onEdit: { id in if let e = store.events.first(where: { $0.id == id }) { actions.closeRingSheet { actions.presentRing(.edit(e)) } } },
                                         onClose: { ringSheet = nil })
                } else {
                    RingEntriesPopover(store: store, ids: ids, width: 320, palette: store.home.isNight ? .night : .day,
                                       onBackAsleep: { actions.closeRingSheet { nightCard = .backAsleep } }) { e in
                        actions.closeRingSheet { actions.presentRing(.edit(e)) }
                    }
                }
            case .predicted(let p):
                RingCardView(content: .predicted(PredictedFeedCard(prediction: p, now: store.now, suggestedSide: p.suggestedSide, calendar: store.calendar), onLog: {
                    // the Feeding card, prefilled: the bottle's amount and milk, or the breast feed's side; nothing is logged until it is saved
                    let milk = LogPrefs.openingMilk(last: store.prefs.savedLastMilk, feedingTypes: store.baby?.feedingTypes ?? [])
                    let f = FeedPrefill(prediction: p, now: store.now, lastMilk: milk, suggestedSide: p.suggestedSide)
                    actions.closeRingSheet { actions.openPredictedFeed(f) }
                }), inPopover: inPopover)
            case .pastNap(let n):
                PadNapPopover(nap: n,
                              onEdit: { if let e = store.events.first(where: { $0.id == n.sleepID }) { actions.closeRingSheet { actions.presentRing(.edit(e)) } } },
                              onAsk: { text in actions.closeRingSheet { actions.openChat(text) } },
                              onClose: { ringSheet = nil })
            case .decision(let e): DecisionDetailView(store: store, event: e)
            case .wakeUp(let t): WakeUpSheet(store: store, target: t)
            case .stir(let c):
                RingCardView(content: .stir(c, onEdit: { if let e = store.events.first(where: { $0.id == c.stirID }) { actions.closeRingSheet { actions.presentRing(.edit(e)) } } },
                                            onBackAsleep: { actions.closeRingSheet { nightCard = .backAsleep } }), inPopover: inPopover)
            case .current(let c):
                RingCardView(content: .current(c, locked: store.sleepControlsLocked(now: store.now, tick: store.lockTick),
                                               onWake: { actions.closeRingSheet(actions.openAwake) },
                                               onEditStart: { if let e = store.events.first(where: { $0.id == c.sleepID }) { actions.closeRingSheet { actions.presentRing(.edit(e)) } } },
                                               onAsk: { text in actions.closeRingSheet { actions.openChat(text) } }), inPopover: inPopover)
            case .planned(let c):
                RingCardView(content: .planned(c, onAsk: { text in actions.closeRingSheet { actions.openChat(text) } }), inPopover: inPopover)
            }
        }
    }

    /// A tap on a timeline entry: Coming up rows open their ring card (popover on iPad/Duo, bottom sheet on iPhone);
    /// logged rows and the Now row open their editor (or the decision / feeds list) in a form sheet (LUL-185).
    private func openTimeline(_ e: TodayTimeline.Entry, anchor rowFrame: CGRect = .zero) {
        if let target = e.tapTarget {
            switch target {
            case .planned(let rowID):
                if let row = store.plan?.rows.first(where: { $0.id == rowID }),
                   let c = PlannedSleepCard(row: row, calendar: store.calendar) {
                    presentRing(.planned(c), fromTimelineRow: rowFrame)
                }
            case .predicted(let id):
                if let p = store.feedPredictions.first(where: { $0.id == id }) {
                    presentRing(.predicted(p), fromTimelineRow: rowFrame)
                }
            case .wakeUp(let dayStartID, let sleepIDs, let at):
                // LUL-186: the same form sheet as the other logged rows, on the iPhone, the iPad and the unfolded Duo
                timelineSheet = .wakeUp(WakeUpTarget(dayStartID: dayStartID, sleepIDs: sleepIDs, at: at))
            }
            return
        }
        guard let first = e.eventIDs.first, let ev = store.events.first(where: { $0.id == first }) else { return }
        if e.kind == .feed && e.eventIDs.count > 1 { timelineSheet = .entries(e.eventIDs) }
        else if ev.type == EventKind.decision { timelineSheet = .decision(ev) }
        else { timelineSheet = .edit(ev) }
    }

    private func closeRingSheet(then next: @escaping () -> Void) { afterRingSheet = next; ringSheet = nil }

    /// Opens a ring popup: where it goes is worked out now, from its ideal size and the room around the tapped target, and kept with it
    /// (not in a view update, and measured afresh each time, so new content or a new text size is accounted for).
    private func presentRing(_ s: RingSheet, fromTimelineRow rowFrame: CGRect? = nil) {
        if let rowFrame {
            ringPopoverSource = .timeline
            ringPlacement = placement(s, fromTimelineRow: rowFrame)
            timelineAnchor = rowFrame.offsetBy(dx: -pageFrame.minX, dy: -pageFrame.minY)
        } else {
            ringPopoverSource = .ring
            ringPlacement = placement(s)
        }
        ringSheet = s
    }

    /// A group with a stir he can still settle from offers Back asleep.
    private static func groupOffersBackAsleep(_ es: [EventDTO], store: AppStore) -> Bool {
        es.contains { $0.type == EventKind.stir && (StirCard(stir: $0, events: store.events, now: store.now, calendar: store.calendar)?.offersBackAsleep ?? false) }
    }

    /// A ring popup is a popover where it presents as one and, on the iPad, where its ideal size fits under, over or beside the tapped
    /// target (LUL-73, in that order); else the card.
    private static func asPopover(_ s: RingSheet, mode: LayoutMode, placement: RingPopover.Placement?) -> Bool {
        RingPopover.presentsAsPopover(s, mode: mode) && placement != nil
    }

    /// Under, over or beside the target, or nil for the card: from the popup's ideal size and the room in the window. The iPhone's small popovers
    /// (a group, a predicted feed, a stir) keep their place.
    private func placement(_ s: RingSheet) -> RingPopover.Placement? {
        guard RingPopover.usesPopover(mode) else { return .below }
        let anchor = ringAnchor.offsetBy(dx: ringBoxFrame.minX, dy: ringBoxFrame.minY)
        // clear of the ring's centre (the countdown) where there is room beside the target (the wide landscape layout)
        return RingPopover.placement(ideal: idealPopupSize(s), anchor: anchor, container: pageFrame, avoid: RingPopover.centre(ofRing: ringBoxFrame))
    }

    /// Placement for a Coming up timeline row popover on iPad/Duo (no ring-centre avoidance); falls back to sheet (`nil`) when it does not fit.
    private func placement(_ s: RingSheet, fromTimelineRow rowFrame: CGRect) -> RingPopover.Placement? {
        guard RingPopover.usesPopover(mode) else { return .below }
        guard !rowFrame.isEmpty, !pageFrame.isEmpty else { return nil }
        return RingPopover.placement(ideal: idealPopupSize(s), anchor: rowFrame, container: pageFrame, avoid: nil)
    }

    /// The popup's ideal size, as the popover would show it: the editor and the decision at their 440 × 700 (600 × 900 from the
    /// accessibility sizes up: RingPopover.editorIdealSize); the rest measured.
    private func idealPopupSize(_ s: RingSheet) -> CGSize {
        switch s {
        case .edit, .decision, .wakeUp: return RingPopover.editorIdealSize(dynamicTypeSize)
        case .pastNap, .entries, .predicted, .stir, .current, .planned:
            let host = UIHostingController(rootView: ringSheetContent(s, inPopover: true).environment(\.layoutMode, mode)
                .environment(\.dynamicTypeSize, dynamicTypeSize))
            return host.sizeThatFits(in: CGSize(width: max(pageFrame.width, 1), height: .greatestFiniteMagnitude))
        }
    }

    static func popoverWidth(_ s: RingSheet, textSize: DynamicTypeSize) -> CGFloat? {
        switch s {
        case .edit, .decision, .wakeUp: RingPopover.editorIdealSize(textSize).width
        case .pastNap, .entries, .predicted, .stir, .current, .planned: nil   // they size themselves
        }
    }
    /// A form (the editor) needs room for its fields; the cards and lists are as tall as their content.
    static func popoverMinHeight(_ s: RingSheet, textSize: DynamicTypeSize) -> CGFloat? {
        if case .edit = s { return RingPopover.editorIdealSize(textSize).height }; return nil
    }

    /// The entries of the "…" marker whose popover is open (the ring rings it in sand).
    private static func openGroupIDs(for ringSheet: RingSheet?) -> [String]? {
        if case .entries(let ids) = ringSheet { return ids }
        return nil
    }

    private func openRing(_ a: RingTarget.Action) {
        switch a {
        case .sleep(let id, false) where RingPopover.usesPopover(mode):
            // the iPad: the nap in full, from where Edit nap opens its editor
            if let e = store.events.first(where: { $0.id == id }) {
                if let d = PadNapDetail(sleep: e, events: store.events, plan: store.plan, isNight: store.home.isNight, calendar: store.calendar) { presentRing(.pastNap(d)) }
                else { presentRing(.edit(e)) }
            }
        case .entry(let id), .sleep(let id, false): if let e = store.events.first(where: { $0.id == id }) { presentRing(.edit(e)) }
        case .entries(let ids): presentRing(.entries(ids))
        case .sleep(_, true):
            if let c = CurrentSleepCard(home: store.home, plan: store.plan, now: store.now, calendar: store.calendar) { presentRing(.current(c)) }
        case .planned(let rowID):
            if let row = store.plan?.rows.first(where: { $0.id == rowID }), let c = PlannedSleepCard(row: row, calendar: store.calendar) { presentRing(.planned(c)) }
        case .predicted(let rowID):
            if let p = store.feedPredictions.first(where: { $0.id == rowID }) { presentRing(.predicted(p)) }
        case .stir(let id):
            if let e = store.events.first(where: { $0.id == id }), let c = StirCard(stir: e, events: store.events, now: store.now, calendar: store.calendar) {
                presentRing(.stir(c))
            }
        }
    }

    /// Height of the soft edge where the scrolling content meets the top and the pinned section.
    static let fade: CGFloat = 18
    /// The phone page's side margins, and the status card's padding: with the screen, they give the status text its width.
    static let pageMargin: CGFloat = 20
    static let statusPadding: CGFloat = 14
    static func statusTextWidth(screenWidth: CGFloat) -> CGFloat { screenWidth - 2 * pageMargin - 2 * statusPadding }
    /// The clear band the chevron sits in: its 44 pt tap target.
    static let chevronBand: CGFloat = 44

    /// The zone bar, only within the hour of its event (as the ring's centre counts down); hidden, the ring gets its room (HomeFit).
    private static func visibleZoneBar(store: AppStore, home h: HomeModel, now: Date, stale: Bool) -> ZoneBarModel? {
        RingCentre.showsZoneBar(home: h, plan: store.plan, now: now) ? h.zoneBar(now: now, approximate: stale, plan: store.plan) : nil
    }

    /// The ring with its centre and its tap areas (extracted nominal View so layouts stay shallow).
    private struct RingBlockView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        let now: Date
        let stale: Bool
        let metrics: RingMetrics
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.tabActive) private var tabActive
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            let ring = DayRingModel.make(events: store.events, plan: store.plan, now: now, calendar: store.calendar, home: h,
                                         feedPaused: store.feed?.isPaused ?? false, planIsStale: stale, loggedPredictions: store.loggedPredictions, feedKnowledge: store.feedKnowledge, dreamFeedOn: store.dreamFeedOn, unit: store.volumeUnit, feedingTypes: store.baby?.feedingTypes ?? [], baby: store.baby)
            let palette: RingPalette = h.isNight ? .night : .day
            // the dome, with the context pill inside it (part of the centre)
            ZStack {
                // the sea under the dome, behind the ring: its far crests recede behind the dome's lower edge (its own canvas: the ring never
                // redraws per frame)
                HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), paused: scenePhase != .active || !tabActive, layer: .water)
                DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), highlight: HomeView.openGroupIDs(for: ringSheet))
                    .dynamicTypeSize(...Theme.ringTypeLimit)   // the ring is sized to the screen: its labels stop growing at xxxLarge
                // the dawn and the moon over the ring, so the arc's badges and ghosts go behind them
                HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), paused: scenePhase != .active || !tabActive, layer: .celestials)
                let planning = PlanningIndicator.mode(planning: store.isPlanning, reduceMotion: reduceMotion,
                                                      visible: PlanningIndicator.isVisible(tabActive: tabActive, scene: scenePhase))
                HorizonQuoteView(boxWidth: CGFloat(metrics.side), isNight: ring.isNight, now: now, palette: palette, planningMode: planning, calendar: store.calendar)
                PlanningLightView(boxWidth: CGFloat(metrics.side), mode: planning, palette: palette, paused: scenePhase != .active)
                // the centre block sits midway between the top of the window line and the horizon; DayRingCenter caps only its title/numerals at AX1
                // so the context pill (DayRingChip) scales freely with Dynamic Type (LUL-140)
                DayRingCenter(home: h, ring: ring, palette: palette, now: now, stale: stale, metrics: metrics, baby: store.ref, calendar: store.calendar, plan: store.plan)
                    .position(metrics.layout.centerBlockPosition)
                // on top: the feeds' (and later the sleeps') tap areas, only where they are
                DayRingHitLayer(targets: ring.targets(layout: metrics.layout, calendar: store.calendar, unit: store.volumeUnit), layout: metrics.layout) {
                    ringAnchor = RingPopover.anchor(center: $0.center)
                    ringPopoverSource = .ring
                    actions.openRing($0.action)
                }
            }
            .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ringBoxFrame = $0 }
            .popover(item: Binding(get: { ringPopoverSource == .ring ? ringSheet.flatMap { HomeView.asPopover($0, mode: mode, placement: ringPlacement) ? $0 : nil } : nil },
                                   set: { if $0 == nil { if ringPopoverSource == .ring { ringSheet = nil } } else { ringSheet = $0 } }),
                     attachmentAnchor: .rect(.rect(ringAnchor)), arrowEdge: ringPlacement?.arrowEdge ?? .top) { s in
                RingPopoverContentView(
                    store: store,
                    sheet: s,
                    ringSheet: $ringSheet,
                    afterRingSheet: $afterRingSheet,
                    nightCard: $nightCard,
                    actions: actions
                )
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("dayRing").accessibilityValue(h.isNight ? "night" : "day")
            .layoutProbe("dayRing")   // LUL-84: LullTests' layout harness (debug only)
        }
    }

    private struct RingPopoverContentView: View {
        @Bindable var store: AppStore
        let sheet: RingSheet
        @Binding var ringSheet: RingSheet?
        @Binding var afterRingSheet: (() -> Void)?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            Group {
                // the one popover on the iPhone too: a group's entries
                if RingPopover.presentsAsPopover(sheet, mode: .compact) {
                    // a group's list stays a popover at the marker even on the iPhone (Liquid Glass), sized to its rows
                    // on the iPhone the system's glass; on the iPad the darker backing of its larger popovers
                    if RingPopover.usesPopover(mode) {
                        RingSheetContentView(store: store, sheet: sheet, inPopover: false, ringSheet: $ringSheet, nightCard: $nightCard, actions: actions)
                            .presentationCompactAdaptation(.popover).presentationBackground(PadPopover.background)
                    } else {
                        RingSheetContentView(store: store, sheet: sheet, inPopover: false, ringSheet: $ringSheet, nightCard: $nightCard, actions: actions)
                            .presentationCompactAdaptation(.popover)
                    }
                } else {
                    // the iPad's sizes: an editor 440 wide, a card 480, the nap and the group their own; as tall as the content
                    RingSheetContentView(store: store, sheet: sheet, inPopover: true, ringSheet: $ringSheet, nightCard: $nightCard, actions: actions)
                        .frame(width: HomeView.popoverWidth(sheet, textSize: dynamicTypeSize))
                        .frame(minHeight: HomeView.popoverMinHeight(sheet, textSize: dynamicTypeSize))
                        .presentationCompactAdaptation(.sheet)
                        // a dark glass, as in the mock: the ring's big centre text must not show through the rows
                        .presentationBackground(PadPopover.background)
                }
            }
            // a popover has no onDismiss: what was to follow it (another sheet, Chat) runs once its content is gone
            .onDisappear { let next = afterRingSheet; afterRingSheet = nil; next?() }
        }
    }

    private struct ZoneBarSectionView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        let now: Date
        let stale: Bool
        var showsTimeLeft: Bool = true

        var body: some View {
            if let bar = HomeView.visibleZoneBar(store: store, home: h, now: now, stale: stale) {
                ZoneBarView(bar: bar, now: now, calendar: store.calendar, night: h.isNight, showsTimeLeft: showsTimeLeft)
            }
        }
    }

    /// The zone bar, the one thing to read or answer, the buttons and the running feed.
    private struct StatusBlockView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        let now: Date
        let stale: Bool
        let narrow: Bool
        var withZoneBar: Bool = true
        var withStatus: Bool = true
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        var body: some View {
            if withZoneBar { ZoneBarSectionView(store: store, h: h, now: now, stale: stale) }
            if withStatus {
                PinnedStatusView(store: store, h: h, now: now, statusFull: $statusFull, tookLessFor: $tookLessFor, nightCard: $nightCard, openDecision: actions.openDecision)
                OfflineLineView(store: store)
            }
            BigButtonsView(store: store, h: h, stirCard: $stirCard, openFeed: actions.openFeed, openAsleep: actions.openAsleep, openAwake: actions.openAwake)
            if let f = store.feed { RunningFeedBar(store: store, feed: f, narrow: narrow, open: actions.openFeed) }
        }
    }

    /// The iPhone structure (also the iPad's portrait, in a column at most 680 points wide): the ring scrolls with its cards, the status and
    /// the buttons are pinned under it.
    private func phoneLayout(_ h: HomeModel, now: Date, stale: Bool, width: Double, height: Double, container: Double? = nil) -> some View {
        PhoneLayoutView(
            store: store,
            billing: billing,
            h: h,
            now: now,
            stale: stale,
            width: width,
            height: height,
            container: container,
            zoneBarHeight: $zoneBarHeight,
            pinnedRestHeight: $pinnedRestHeight,
            latestPinnedRestHeight: $latestPinnedRestHeight,
            homeScroll: $homeScroll,
            homeScrollPosition: $homeScrollPosition,
            chevronDismissed: $chevronDismissed,
            pageInsets: $pageInsets,
            latestPageInsets: $latestPageInsets,
            hasPageInsets: $hasPageInsets,
            inBackground: inBackground,
            launchReadiness: $launchReadiness,
            homePage: $homePage,
            pagerPosition: $pagerPosition,
            pagerGeo: $pagerGeo,
            handoff: $handoff,
            pagerShown: $pagerShown,
            statsVisible: $statsVisible,
            babyToast: $babyToast,
            capsuleRetired: $capsuleRetired,
            showPlanPicker: $showPlanPicker,
            stirCard: $stirCard,
            statusFull: $statusFull,
            tookLessFor: $tookLessFor,
            nightCard: $nightCard,
            ringSheet: $ringSheet,
            ringPopoverSource: $ringPopoverSource,
            ringAnchor: $ringAnchor,
            ringBoxFrame: $ringBoxFrame,
            ringPlacement: ringPlacement,
            afterRingSheet: $afterRingSheet,
            actions: homeActions
        )
    }

    private struct RingPageConfig {
        let pinned: Bool
        let statusScrolls: Bool
        let barPinned: Bool
        let hasBar: Bool
        let hintShown: Bool
        let fitMeasured: Bool
        let metrics: RingMetrics
        let window: ZoneBarModel?
        let hintPageHeight: Double
        let hintTopGap: Double
        let width: Double
    }

    private struct PhoneLayoutView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let width: Double
        let height: Double
        let container: Double?
        @Binding var zoneBarHeight: Double
        @Binding var pinnedRestHeight: Double
        @Binding var latestPinnedRestHeight: Double
        @Binding var homeScroll: HomeScroll.Signal
        @Binding var homeScrollPosition: ScrollPosition
        @Binding var chevronDismissed: Bool
        @Binding var pageInsets: EdgeInsets
        @Binding var latestPageInsets: EdgeInsets
        @Binding var hasPageInsets: Bool
        let inBackground: Bool
        @Binding var launchReadiness: HomeLaunchReadiness
        @Binding var homePage: Int?
        @Binding var pagerPosition: ScrollPosition
        @Binding var pagerGeo: PagerGeometry
        @Binding var handoff: StatsHandoff
        @Binding var pagerShown: Bool
        @Binding var statsVisible: Bool
        @Binding var babyToast: BabySwitcher.Toast?
        @Binding var capsuleRetired: Bool
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.remindersHint) private var hintOverride
        @Environment(\.layoutMode) private var mode
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(\.headerTop) private var headerTop

        private var hintModel: RemindersHintModel { hintOverride ?? AppEnvironment.shared.remindersHint }
        private var billingBannerShows: Bool { billing.status?.showBillingGraceBanner == true || billing.status?.showTransitionGraceBanner == true }

        var body: some View {
            // on the iPad (portrait) the status and the buttons follow the ring directly; on the iPhone they are pinned under the scroll
            let pinned = mode == .compact
            // At the accessibility sizes the status box is as tall as the screen: it scrolls under the ring and only the buttons stay pinned. A
            // decision card is pinned in the buttons' place (they are hidden while it asks), so its choices are never under the zone bar
            let statusScrolls = pinned && Theme.stacksRows(dynamicTypeSize) && store.homeDecision(now: now) == nil
                && store.bottleFollowUp(now: store.now) == nil   // LUL-81: the bottle card is pinned as a decision card is
            // the part under the ring is about 330 points; the top bar and the fade take another 60
            let side = RingMetrics.side(mode: mode, columnWidth: width, availableHeight: height - (pinned ? 390 : 400))
            // the ring keeps its size unless the pinned section (the zone bar, a two-line banner) would hide its anchor times; then it shrinks to
            // fit, to 230 pt at least, and only then does the zone bar scroll under it and the page scroll (HomeFit)
            // the bar shows only within the hour; its room is not kept: the ring is centred in the space there is
            let window = h.zoneBar(now: now, approximate: stale, plan: store.plan)
            let hasBar = HomeView.visibleZoneBar(store: store, home: h, now: now, stale: stale) != nil
            let fit = HomeFit.fit(widthSide: RingMetrics(width: width).side, pageHeight: height - headerTop,   // the margin above the chip
                                  zoneBarHeight: HomeFit.zoneBarHeight(shown: hasBar, measured: zoneBarHeight), restHeight: pinnedRestHeight)
            let metrics = pinned ? RingMetrics(side: fit.side) : RingMetrics(side: side)
            let barPinned = !pinned || fit.zoneBarPinned
            // LUL-108: the reminders hint sits under the ring on the iPhone page; the rest of the cards come after it
            let hintShown = pinned && RemindersHintCard.decision(store: store, hint: hintModel, billingBanner: billingBannerShows, freePill: billing.isFree) != .hidden
            let hintPageHeight = HomeScroll.minContentHeight(visible: homeScroll.visible, padding: 6 + HomeView.fade)
            let hintTopGap = HomeScroll.topGap(visible: hintPageHeight, content: metrics.layout.boxSize.height)
            let config = RingPageConfig(
                pinned: pinned,
                statusScrolls: statusScrolls,
                barPinned: barPinned,
                hasBar: hasBar,
                hintShown: hintShown,
                fitMeasured: fit.measured,
                metrics: metrics,
                window: window,
                hintPageHeight: hintPageHeight,
                hintTopGap: hintTopGap,
                width: width
            )
            let homeLaunchReady = launchReadiness.isReady(
                pinned: pinned,
                fitMeasured: fit.measured,
                hasPageInsets: hasPageInsets,
                scrollVisible: homeScroll.visible,
                hasZoneBar: hasBar,
                zoneBarHeight: zoneBarHeight
            )
            let columnWidth: CGFloat? = pinned ? nil : CGFloat(width)
            let outerWidth: CGFloat? = pinned ? nil : CGFloat(container ?? width)
            // The header is pinned above the pages; Stats (iPhone, swipe right), the ring page and the day's feed (swipe left) sit side by side,
            // the dots above the bar.
            VStack(spacing: 0) {
                TopBarView(store: store, babyToast: $babyToast, capsuleRetired: $capsuleRetired, openSettings: actions.openSettings)
                    .padding(.horizontal, EdgeMargins.side(mode)).padding(.top, headerTop).frame(width: columnWidth).zIndex(1)   // a capsule below the chip floats over the pages
                PhonePagerView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    config: config,
                    columnWidth: columnWidth,
                    pageInsets: pageInsets,
                    zoneBarHeight: $zoneBarHeight,
                    pinnedRestHeight: $pinnedRestHeight,
                    latestPinnedRestHeight: $latestPinnedRestHeight,
                    homeScroll: $homeScroll,
                    homeScrollPosition: $homeScrollPosition,
                    chevronDismissed: $chevronDismissed,
                    inBackground: inBackground,
                    launchReadiness: $launchReadiness,
                    homePage: $homePage,
                    pagerPosition: $pagerPosition,
                    pagerGeo: $pagerGeo,
                    handoff: $handoff,
                    pagerShown: $pagerShown,
                    statsVisible: $statsVisible,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    actions: actions
                )
                HomePageDots(page: homePage, mode: mode).frame(height: HomeView.dotsHeight)
            }
            .frame(width: outerWidth)
            .opacity(homeLaunchReady ? 1 : 0)
            .accessibilityHidden(!homeLaunchReady)
            .animation(nil, value: homeLaunchReady)
            .onChange(of: homeLaunchReady, initial: true) { _, ready in
                guard ready, !launchReadiness.hasSettled else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { launchReadiness.markSettled() }
            }
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { next in
                latestPageInsets = next
                if !hasPageInsets || !inBackground {
                    pageInsets = next
                    hasPageInsets = true
                }
            }
        }
    }

    /// One page of the pager: the column, kept inside the safe area, in a page as wide as the scroll view.
    /// Nominal wrapper so `page(...)`'s generic `Content` stays a shallow nominal View (LUL-188).
    private struct HomePagerPage<Content: View>: View {
        let columnWidth: CGFloat?
        let pageInsets: EdgeInsets
        let content: Content

        init(columnWidth: CGFloat?, pageInsets: EdgeInsets, @ViewBuilder content: () -> Content) {
            self.columnWidth = columnWidth
            self.pageInsets = pageInsets
            self.content = content()
        }

        var body: some View {
            content
                .frame(width: columnWidth)
                .padding(.leading, pageInsets.leading).padding(.trailing, pageInsets.trailing)
                .containerRelativeFrame(.horizontal)
                .animation(nil, value: pageInsets)
        }
    }

    private struct PhonePagerView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let config: RingPageConfig
        let columnWidth: CGFloat?
        let pageInsets: EdgeInsets
        @Binding var zoneBarHeight: Double
        @Binding var pinnedRestHeight: Double
        @Binding var latestPinnedRestHeight: Double
        @Binding var homeScroll: HomeScroll.Signal
        @Binding var homeScrollPosition: ScrollPosition
        @Binding var chevronDismissed: Bool
        let inBackground: Bool
        @Binding var launchReadiness: HomeLaunchReadiness
        @Binding var homePage: Int?
        @Binding var pagerPosition: ScrollPosition
        @Binding var pagerGeo: PagerGeometry
        @Binding var handoff: StatsHandoff
        @Binding var pagerShown: Bool
        @Binding var statsVisible: Bool
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode

        var body: some View {
            // the pages span the whole width (a swipe works beside the column too); their content is the column
            // The pager runs under the side safe areas, so a page is exactly as wide as what the scroll view shows and the next page cannot
            // peek in at an edge when the safe area is on one side only (a notch, a hinge). Each page keeps clear of the inset itself.
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    if HomePages.pages(mode).contains(HomePages.stats) {
                        // computed only once the page scrolls into view (and kept while it is off screen); the id goes last: the pager's
                        // position reads it from the page's outermost view
                        HomePagerPage(columnWidth: columnWidth, pageInsets: pageInsets) {
                            StatsView(store: store, active: statsVisible)
                        }
                        .onScrollVisibilityChange(threshold: 0.01) { statsVisible = $0 }
                        .id(HomePages.stats)
                    }
                    HomePagerPage(columnWidth: columnWidth, pageInsets: pageInsets) {
                        PhoneRingPageView(
                            store: store,
                            billing: billing,
                            h: h,
                            now: now,
                            stale: stale,
                            config: config,
                            zoneBarHeight: $zoneBarHeight,
                            pinnedRestHeight: $pinnedRestHeight,
                            latestPinnedRestHeight: $latestPinnedRestHeight,
                            homeScroll: $homeScroll,
                            homeScrollPosition: $homeScrollPosition,
                            chevronDismissed: $chevronDismissed,
                            inBackground: inBackground,
                            launchReadiness: launchReadiness,
                            showPlanPicker: $showPlanPicker,
                            stirCard: $stirCard,
                            statusFull: $statusFull,
                            tookLessFor: $tookLessFor,
                            nightCard: $nightCard,
                            ringSheet: $ringSheet,
                            ringPopoverSource: $ringPopoverSource,
                            ringAnchor: $ringAnchor,
                            ringBoxFrame: $ringBoxFrame,
                            ringPlacement: ringPlacement,
                            afterRingSheet: $afterRingSheet,
                            actions: actions
                        )
                    }
                    .id(HomePages.ring)
                    HomePagerPage(columnWidth: columnWidth, pageInsets: pageInsets) {
                        HomeFeedPage(store: store, open: actions.openTimeline)
                    }
                    .id(HomePages.feed)
                }
                .scrollTargetLayout()
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .scrollTargetBehavior(.paging).scrollIndicators(.hidden)
            // opens directly on the current page (the ring by default): the middle of three pages (Stats, the ring, the feed), the first of two
            .defaultScrollAnchor(HomePages.initialAnchor(page: homePage, mode: mode), for: .initialOffset)
            .modifier(PagerStateModifier(
                pagerShown: $pagerShown,
                handoff: $handoff,
                homePage: $homePage,
                pagerPosition: $pagerPosition,
                pagerGeo: $pagerGeo,
                launchReadiness: $launchReadiness,
                resnapPager: actions.resnapPager
            ))
        }
    }

    private struct PagerStateModifier: ViewModifier {
        @Binding var pagerShown: Bool
        @Binding var handoff: StatsHandoff
        @Binding var homePage: Int?
        @Binding var pagerPosition: ScrollPosition
        @Binding var pagerGeo: PagerGeometry
        @Binding var launchReadiness: HomeLaunchReadiness
        let resnapPager: (LayoutMode, CGFloat, CGFloat) -> Bool

        @Environment(\.layoutMode) private var mode
        @Environment(\.scenePhase) private var scenePhase

        func body(content: Content) -> some View {
            content
                .onAppear {
                    pagerShown = true
                    if handoff.pagerAppeared() {
                        Task { @MainActor in
                            var t = Transaction()
                            t.disablesAnimations = true
                            withTransaction(t) {
                                homePage = HomePages.stats
                                pagerPosition.scrollTo(id: HomePages.stats)
                            }
                        }
                    }
                }
                .onDisappear { pagerShown = false }
                .scrollPosition($pagerPosition)
                .onChange(of: pagerPosition.viewID(type: Int.self)) { _, id in
                    guard scenePhase == .active, let id else { return }
                    homePage = id
                }
                .onScrollGeometryChange(for: PagerGeometry.self) {
                    PagerGeometry(
                        width: $0.containerSize.width.rounded(),
                        contentWidth: $0.contentSize.width.rounded(),
                        offsetX: $0.contentOffset.x.rounded()
                    )
                } action: { old, new in
                    pagerGeo = new
                    guard HomePages.shouldResnap(pagerAligned: launchReadiness.pagerAligned, isActive: scenePhase == .active, oldWidth: old.width, newWidth: new.width) else { return }
                    let snapped = resnapPager(mode, new.width, new.offsetX)
                    if !launchReadiness.pagerAligned && !snapped,
                       HomePages.isPagerGeometryAligned(page: homePage, mode: mode, pageWidth: new.width, contentWidth: new.contentWidth, offsetX: new.offsetX) {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { launchReadiness.markPagerAligned() }
                    }
                }
        }
    }

    private struct PhoneRingPageView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let config: RingPageConfig
        @Binding var zoneBarHeight: Double
        @Binding var pinnedRestHeight: Double
        @Binding var latestPinnedRestHeight: Double
        @Binding var homeScroll: HomeScroll.Signal
        @Binding var homeScrollPosition: ScrollPosition
        @Binding var chevronDismissed: Bool
        let inBackground: Bool
        let launchReadiness: HomeLaunchReadiness
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        var body: some View {
            VStack(spacing: 0) {
                PhoneRingScrollView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    config: config,
                    homeScroll: $homeScroll,
                    homeScrollPosition: $homeScrollPosition,
                    chevronDismissed: $chevronDismissed,
                    launchReadiness: launchReadiness,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    actions: actions
                )
                // Pinned above the tab bar: the one thing to read or answer, the buttons, the running feed.
                if config.pinned {
                    PhonePinnedSectionView(
                        store: store,
                        h: h,
                        now: now,
                        stale: stale,
                        config: config,
                        zoneBarHeight: $zoneBarHeight,
                        pinnedRestHeight: $pinnedRestHeight,
                        latestPinnedRestHeight: $latestPinnedRestHeight,
                        inBackground: inBackground,
                        launchReadiness: launchReadiness,
                        stirCard: $stirCard,
                        statusFull: $statusFull,
                        tookLessFor: $tookLessFor,
                        nightCard: $nightCard,
                        actions: actions
                    )
                }
            }
        }
    }

    private struct PhoneRingScrollView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let config: RingPageConfig
        @Binding var homeScroll: HomeScroll.Signal
        @Binding var homeScrollPosition: ScrollPosition
        @Binding var chevronDismissed: Bool
        let launchReadiness: HomeLaunchReadiness
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        var body: some View {
            let showsChevron = config.pinned && homeScroll.showsChevron(dismissed: chevronDismissed)
            // The ring, centred in the space above the pinned section; the page scrolls only when even a 230 pt ring does not fit.
            ScrollView {
                PhoneRingScrollContentView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    config: config,
                    launchReadiness: launchReadiness,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    actions: actions
                )
            }
            .scrollPosition($homeScrollPosition)
            .onScrollGeometryChange(for: HomeScroll.Signal.self) { g in
                HomeScroll(content: Double(g.contentSize.height), visible: Double(g.containerSize.height), offset: Double(g.contentOffset.y)).signal
            } action: { _, new in
                homeScroll = new
                if new.dismisses { chevronDismissed = true }
            }
            .scrollIndicators(.hidden)
            .refreshable { await store.pullToRefresh() }
            .mask(FadeMaskView(chevron: showsChevron))
            .accessibilityIdentifier("homeScroll")   // before the overlay, or the hint inherits it
            .layoutProbe("homeScroll")
            .overlay(alignment: .bottom) {
                // more below than fits (large text, a short phone): a small glass chevron, until the first scroll
                if showsChevron {
                    MoreBelowChevronButton { withAnimation { homeScrollPosition.scrollTo(edge: .bottom) } }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: homeScroll.showsChevron(dismissed: chevronDismissed))
        }
    }

    private struct PhoneRingScrollContentView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let config: RingPageConfig
        let launchReadiness: HomeLaunchReadiness
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.remindersHint) private var hintOverride

        private var hintModel: RemindersHintModel { hintOverride ?? AppEnvironment.shared.remindersHint }
        private var billingBannerShows: Bool { billing.status?.showBillingGraceBanner == true || billing.status?.showTransitionGraceBanner == true }

        var body: some View {
            VStack(spacing: 12) {
                RingBlockView(
                    store: store,
                    h: h,
                    now: now,
                    stale: stale,
                    metrics: config.metrics,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    nightCard: $nightCard,
                    actions: actions
                )
                    // LUL-108: with the hint under it the ring keeps the place it has centred: the same gap above it, never half the hint
                    .padding(.top, config.hintShown && config.barPinned && !config.statusScrolls ? config.hintTopGap : 0)
                    // shown once the pinned section is measured (or launch fallback fires), and resized without animation: no visible jump in size
                    .opacity(!config.pinned || config.fitMeasured || launchReadiness.timedOut ? 1 : 0)
                    .animation(nil, value: config.metrics.side)
                // the reminders hint, directly under the ring: only when nothing else is in the notice stack (it yields to every card)
                if config.hintShown {
                    RemindersHintCard(store: store, hint: hintModel, billingBanner: billingBannerShows, freePill: billing.isFree)
                }
                // below the fold: it comes into view when the page is scrolled, never half-faded above the banner
                if !config.barPinned, let bar = HomeView.visibleZoneBar(store: store, home: h, now: now, stale: stale) {
                    ZoneBarView(bar: bar, now: now, calendar: store.calendar, night: h.isNight, showsTimeLeft: false)
                        .padding(.top, HomeFit.belowFoldGap)
                }
                if !config.pinned {
                    StatusBlockView(
                        store: store,
                        h: h,
                        now: now,
                        stale: stale,
                        narrow: false,
                        stirCard: $stirCard,
                        statusFull: $statusFull,
                        tookLessFor: $tookLessFor,
                        nightCard: $nightCard,
                        actions: actions
                    )
                }
                if config.statusScrolls {
                    PronounCardView(store: store, compact: false)
                    PinnedStatusView(store: store, h: h, now: now, statusFull: $statusFull, tookLessFor: $tookLessFor, nightCard: $nightCard, openDecision: actions.openDecision)
                    OfflineLineView(store: store)
                }
                ScrollingCardsView(store: store, billing: billing, now: now, withPronounCard: !config.pinned, withHint: !config.pinned, showPlanPicker: $showPlanPicker)
            }
            // with room to spare the ring is centred between the chip and the status card (the leftover splits evenly); more than fits scrolls
            // (with the hint the top gap is set by hand, to the same value: the page is top-aligned then)
            .frame(minHeight: config.pinned ? config.hintPageHeight : nil, alignment: config.hintShown ? .top : .center)
            .padding(.horizontal, HomeView.pageMargin).padding(.top, 6).padding(.bottom, HomeView.fade)   // the header is pinned above
        }
    }

    private struct FadeMaskView: View {
        var chevron: Bool = false

        var body: some View {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: HomeView.fade)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: HomeView.fade)
                // the "more below" chevron sits in a clear band at the foot, over no words
                Color.clear.frame(height: chevron ? HomeView.chevronBand : 0)
            }
        }
    }

    private struct MoreBelowChevronButton: View {
        let action: () -> Void

        var body: some View {
            // a 28 pt glass circle in a 44 pt tap target, in the clear band at the foot of the page (fadeMask), over no words
            Button(action: action) {
                Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 28, height: 28).glassButton(.plain, in: Circle())
                    .frame(width: HomeView.chevronBand, height: HomeView.chevronBand).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More below").accessibilityIdentifier("homeMoreBelow")
            .transition(.opacity)
        }
    }

    private struct PhonePinnedSectionView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        let now: Date
        let stale: Bool
        let config: RingPageConfig
        @Binding var zoneBarHeight: Double
        @Binding var pinnedRestHeight: Double
        @Binding var latestPinnedRestHeight: Double
        let inBackground: Bool
        let launchReadiness: HomeLaunchReadiness
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            VStack(spacing: 12) {
                if config.barPinned { ZoneBarSectionView(store: store, h: h, now: now, stale: stale) }
                VStack(spacing: 12) {
                    // the one-time pronoun question is pinned with the status, never below the fold under the ring
                    if !config.statusScrolls { PronounCardView(store: store, compact: RingMetrics.isNarrow(width: config.width)) }
                    StatusBlockView(
                        store: store,
                        h: h,
                        now: now,
                        stale: stale,
                        narrow: RingMetrics.isNarrow(width: config.width),
                        withZoneBar: false,
                        withStatus: !config.statusScrolls,
                        stirCard: $stirCard,
                        statusFull: $statusFull,
                        tookLessFor: $tookLessFor,
                        nightCard: $nightCard,
                        actions: actions
                    )
                }
                .padding(.bottom, 6)
                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { next in
                    guard next > 0 else { return }
                    latestPinnedRestHeight = next
                    if pinnedRestHeight == 0 || !inBackground { pinnedRestHeight = next }
                }
            }
            // the one place the bar's height is measured: the full bar as pinned, hidden and taking no room, whether the bar shows, is
            // kept as room, or scrolls under the ring (shorter there); two measurers that disagreed set the layout cycling
            .background(alignment: .top) {
                if let w = config.window {
                    ZoneBarView(bar: w, now: now, calendar: store.calendar, night: h.isNight)
                        .fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true).layoutProbesOff()
                        .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { if $0 > 0 { zoneBarHeight = $0 } }
                }
            }
            .padding(.horizontal, HomeView.pageMargin)
            // the bar comes and goes (on the hour before its event) in its own place, with a short ease after initial launch settles (never with Reduce Motion)
            .animation(launchReadiness.allowsZoneBarAnimation(reduceMotion: reduceMotion) ? .easeInOut(duration: 0.25) : nil, value: config.hasBar)
        }
    }

    private struct PagerGeometry: Equatable, Sendable {
        var width: CGFloat
        var contentWidth: CGFloat
        var offsetX: CGFloat
    }

    /// LUL-144: non-animated resnap if UIKit's paging `UIScrollView` drifted away from `homePage` during a background snapshot resize,
    /// then restores `pagerPosition` back to view-ID mode on the next main-actor turn so repeated cycles cannot be deduplicated as no-ops.
    @discardableResult
    private func resnapPagerIfNeeded(mode: LayoutMode, width: CGFloat, offsetX: CGFloat) -> Bool {
        guard let targetX = HomePages.resnapOffsetX(page: homePage, mode: mode, pageWidth: width, currentOffsetX: offsetX) else { return false }
        let targetPage = homePage ?? HomePages.initial
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            pagerPosition.scrollTo(x: targetX)
        }
        Task { @MainActor in
            guard (homePage ?? HomePages.initial) == targetPage,
                  pagerPosition.viewID(type: Int.self) == nil else { return }
            var restore = Transaction()
            restore.disablesAnimations = true
            withTransaction(restore) {
                pagerPosition.scrollTo(id: targetPage)
            }
        }
        return true
    }

    /// The side safe areas the pager runs under, measured on the page's column (which respects them).
    @State private var pageInsets = EdgeInsets()
    @State private var latestPageInsets = EdgeInsets()
    @State private var hasPageInsets = false
    /// Freezes `pinnedRestHeight` and `pageInsets` across `.background` and trailing `.inactive` (matching `WindowGeometryFreeze`).
    @State private var inBackground = false
    /// LUL-148: holds compact Home at opacity 0 (mounted for measurements) until frame-1 geometry and pager alignment settle.
    @State private var launchReadiness = HomeLaunchReadiness()

    /// The strip the page dots sit in, above the tab bar.
    static let dotsHeight: CGFloat = 14
    @State private var homePage: Int? = HomePages.initial
    @State private var pagerPosition = ScrollPosition(id: HomePages.initial)
    @State private var pagerGeo = PagerGeometry(width: 0, contentWidth: 0, offsetX: 0)
    /// Stats left the rail for Home (a narrowing window): the pager, once it shows, turns to its Stats page.
    @State private var handoff = StatsHandoff()
    @State private var pagerShown = false
    @State private var statsVisible = false

    /// The wide landscape layout: the ring and the zone bar on the left, as large as the height allows (at most 760); on the right, in a
    /// column, the status, the buttons and the cards. `size` is the safe area's (the ring is sized to it); `safeBottom` the inset under it:
    /// LUL-44: the cards' scroll runs down to the screen's bottom edge, its resting room under the last row inside it (`HomeScrollBleed`).
    private func wideLayout(_ h: HomeModel, now: Date, stale: Bool, size: CGSize, safeBottom: Double, side: Double = LayoutMode.sideColumnWidth) -> some View {
        WideLayoutView(
            store: store,
            billing: billing,
            h: h,
            now: now,
            stale: stale,
            size: size,
            safeBottom: safeBottom,
            side: side,
            babyToast: $babyToast,
            capsuleRetired: $capsuleRetired,
            showPlanPicker: $showPlanPicker,
            stirCard: $stirCard,
            statusFull: $statusFull,
            tookLessFor: $tookLessFor,
            nightCard: $nightCard,
            ringSheet: $ringSheet,
            ringPopoverSource: $ringPopoverSource,
            ringAnchor: $ringAnchor,
            ringBoxFrame: $ringBoxFrame,
            ringPlacement: ringPlacement,
            afterRingSheet: $afterRingSheet,
            actions: homeActions
        )
    }

    private struct WideLayoutView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let size: CGSize
        let safeBottom: Double
        let side: Double
        @Binding var babyToast: BabySwitcher.Toast?
        @Binding var capsuleRetired: Bool
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode
        @Environment(\.headerTop) private var headerTop

        var body: some View {
            let leftWidth = size.width - side - 3 * 28
            let zoneBar = HomeView.visibleZoneBar(store: store, home: h, now: now, stale: stale)
            // the context pill is inside the dome (TF31): only the chip's row, the margins and the zone bar (when it shows) are kept
            let available = WideRingFit.availableHeight(sizeHeight: size.height, hasZoneBar: zoneBar != nil)
            let metrics = RingMetrics(side: RingMetrics.side(mode: .wide, columnWidth: leftWidth, availableHeight: available))
            let topGap = WideRingFit.topGap(slack: available - metrics.boxHeight)
            HStack(alignment: .top, spacing: 28) {
                WideLeftColumnView(
                    store: store,
                    h: h,
                    now: now,
                    stale: stale,
                    metrics: metrics,
                    topGap: topGap,
                    zoneBar: zoneBar,
                    babyToast: $babyToast,
                    capsuleRetired: $capsuleRetired,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    nightCard: $nightCard,
                    actions: actions
                )
                WideRightColumnView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    safeBottom: safeBottom,
                    side: side,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    actions: actions
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, EdgeMargins.side(mode)).padding(.top, headerTop)
        }
    }

    private struct WideLeftColumnView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        let now: Date
        let stale: Bool
        let metrics: RingMetrics
        let topGap: Double
        let zoneBar: ZoneBarModel?
        @Binding var babyToast: BabySwitcher.Toast?
        @Binding var capsuleRetired: Bool
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        var body: some View {
            VStack(spacing: 14) {
                // the baby's name chip, top left of the Home column, as on the iPhone
                TopBarView(store: store, babyToast: $babyToast, capsuleRetired: $capsuleRetired, openSettings: actions.openSettings).zIndex(1)
                // the ring rides high, toward the chip: a capped gap above it, the rest below
                Spacer(minLength: 0).frame(maxHeight: topGap)
                RingBlockView(
                    store: store,
                    h: h,
                    now: now,
                    stale: stale,
                    metrics: metrics,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    nightCard: $nightCard,
                    actions: actions
                )
                if let bar = zoneBar {
                    ZoneBarView(bar: bar, now: now, calendar: store.calendar, night: h.isNight).frame(width: metrics.side)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private struct WideRightColumnView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let safeBottom: Double
        let side: Double
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            let scrollsStatus = dynamicTypeSize.isAccessibilitySize
            VStack(spacing: 12) {
                // LUL-170: up to .xxxLarge the status and buttons stay pinned above the scroll; at accessibility sizes
                // (.accessibility1 and up) they become the first item inside homeScroll so the full timeline stays reachable.
                if !scrollsStatus {
                    StatusBlockView(
                        store: store,
                        h: h,
                        now: now,
                        stale: stale,
                        narrow: false,
                        withZoneBar: false,
                        stirCard: $stirCard,
                        statusFull: $statusFull,
                        tookLessFor: $tookLessFor,
                        nightCard: $nightCard,
                        actions: actions
                    )
                }
                WideRightScrollView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    safeBottom: safeBottom,
                    scrollsStatus: scrollsStatus,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    actions: actions
                )
            }
            .frame(width: side)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 14)
            // LUL-44: no floating crop line above the bottom edge: the cards scroll under the home indicator to the screen's edge
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private struct WideRightScrollView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let safeBottom: Double
        let scrollsStatus: Bool
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        let actions: HomeActions

        var body: some View {
            ScrollView {
                VStack(spacing: 12) {
                    if scrollsStatus {
                        StatusBlockView(
                            store: store,
                            h: h,
                            now: now,
                            stale: stale,
                            narrow: false,
                            withZoneBar: false,
                            stirCard: $stirCard,
                            statusFull: $statusFull,
                            tookLessFor: $tookLessFor,
                            nightCard: $nightCard,
                            actions: actions
                        )
                    }
                    ScrollingCardsView(store: store, billing: billing, now: now, showPlanPicker: $showPlanPicker)
                    TodayTimelineView(store: store, open: actions.openTimeline)
                }
                .padding(.bottom, HomeScrollBleed.wideBottomPadding(safeBottom: safeBottom))
            }
            .scrollIndicators(.hidden)
            .refreshable { await store.pullToRefresh() }
            .accessibilityIdentifier("homeScroll")
            .frame(minHeight: 0, maxHeight: .infinity)
        }
    }

    /// Beside the rail in a narrow content area (the unfolded Duo in portrait, or in landscape with a safe area at its sides): one column, no pages. The ring, the zone bar, the status and
    /// the buttons, then the cards and the day's feed under them, all scrolling together.
    private func railColumnLayout(_ h: HomeModel, now: Date, stale: Bool, size: CGSize, safeBottom: Double) -> some View {
        RailColumnLayoutView(
            store: store,
            billing: billing,
            h: h,
            now: now,
            stale: stale,
            size: size,
            safeBottom: safeBottom,
            railVisible: $railVisible,
            railStatusHeight: $railStatusHeight,
            railScrollPosition: $railScrollPosition,
            babyToast: $babyToast,
            capsuleRetired: $capsuleRetired,
            showPlanPicker: $showPlanPicker,
            stirCard: $stirCard,
            statusFull: $statusFull,
            tookLessFor: $tookLessFor,
            nightCard: $nightCard,
            ringSheet: $ringSheet,
            ringPopoverSource: $ringPopoverSource,
            ringAnchor: $ringAnchor,
            ringBoxFrame: $ringBoxFrame,
            ringPlacement: ringPlacement,
            afterRingSheet: $afterRingSheet,
            actions: homeActions
        )
    }

    private struct RailColumnLayoutView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let size: CGSize
        let safeBottom: Double
        @Binding var railVisible: Double
        @Binding var railStatusHeight: Double
        @Binding var railScrollPosition: ScrollPosition
        @Binding var babyToast: BabySwitcher.Toast?
        @Binding var capsuleRetired: Bool
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode
        @Environment(\.headerTop) private var headerTop

        var body: some View {
            VStack(spacing: 0) {
                TopBarView(store: store, babyToast: $babyToast, capsuleRetired: $capsuleRetired, openSettings: actions.openSettings)
                    .padding(.horizontal, EdgeMargins.side(mode)).padding(.top, headerTop).zIndex(1)
                RailColumnScrollView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    size: size,
                    safeBottom: safeBottom,
                    railVisible: $railVisible,
                    railStatusHeight: $railStatusHeight,
                    railScrollPosition: $railScrollPosition,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    actions: actions
                )
            }
        }
    }

    private struct RailColumnScrollView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let size: CGSize
        let safeBottom: Double
        @Binding var railVisible: Double
        @Binding var railStatusHeight: Double
        @Binding var railScrollPosition: ScrollPosition
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        var body: some View {
            ScrollView {
                RailColumnScrollContentView(
                    store: store,
                    billing: billing,
                    h: h,
                    now: now,
                    stale: stale,
                    size: size,
                    safeBottom: safeBottom,
                    railVisible: railVisible,
                    railStatusHeight: $railStatusHeight,
                    showPlanPicker: $showPlanPicker,
                    stirCard: $stirCard,
                    statusFull: $statusFull,
                    tookLessFor: $tookLessFor,
                    nightCard: $nightCard,
                    ringSheet: $ringSheet,
                    ringPopoverSource: $ringPopoverSource,
                    ringAnchor: $ringAnchor,
                    ringBoxFrame: $ringBoxFrame,
                    ringPlacement: ringPlacement,
                    afterRingSheet: $afterRingSheet,
                    actions: actions
                )
            }
            .scrollIndicators(.hidden)
            .scrollPosition($railScrollPosition)
            .refreshable { await store.pullToRefresh() }
            // the visible height only (rounded), never the scroll offset: an ordinary scroll does not invalidate Home's body. The safe
            // part only: the bleed under the home indicator does not grow the hero (RailColumnFit). Inside `.ignoresSafeArea` the scroll's
            // own bottom inset reads 0, so the bleed is the page's safe bottom, measured outside it
            .onGeometryChange(for: Double.self) { HomeScrollBleed.safeVisible(height: $0.size.height, bottomBleed: safeBottom) } action: {
                if abs($0 - railVisible) >= 1 { railVisible = $0 }
            }
            .accessibilityIdentifier("homeScroll")
            .layoutProbe("homeScroll")
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private struct RailColumnScrollContentView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let h: HomeModel
        let now: Date
        let stale: Bool
        let size: CGSize
        let safeBottom: Double
        let railVisible: Double
        @Binding var railStatusHeight: Double
        @Binding var showPlanPicker: Bool
        @Binding var stirCard: StirCardItem?
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        @Binding var ringSheet: RingSheet?
        @Binding var ringPopoverSource: RingPopoverSource
        @Binding var ringAnchor: CGRect
        @Binding var ringBoxFrame: CGRect
        let ringPlacement: RingPopover.Placement?
        @Binding var afterRingSheet: (() -> Void)?
        let actions: HomeActions

        @Environment(\.layoutMode) private var mode

        var body: some View {
            let widthSide = RingMetrics.side(mode: .rail, columnWidth: size.width - 2 * EdgeMargins.side(mode), availableHeight: .infinity)
            let metrics = RingMetrics(side: RailColumnFit.side(widthSide: widthSide, visible: railVisible, statusHeight: railStatusHeight))
            // LUL-174: only compact-height rail windows (< 700 pt, e.g. unfolded Duo landscape) centre the hero in the first screenful;
            // taller single-column rail windows (unfolded Duo portrait ~860 pt, portrait iPads >= 1045 pt) anchor the hero under the top bar
            // so the status card sits directly under the ring (no dead gap) and Coming Up / Today timeline start above the fold.
            let centres = RailColumnFit.centresHero(visible: railVisible)
            let tall = railVisible > 0 && !centres
            let topGap = RailColumnFit.topGap(visible: railVisible, leftover: 0)
            VStack(spacing: RailColumnFit.spacing) {
                // compact (< 700 pt): ring with 6 pt top gap and Spacer before status; anchored (>= 700 pt): ring near the top, status directly below
                VStack(spacing: RailColumnFit.spacing) {
                    RingBlockView(
                        store: store,
                        h: h,
                        now: now,
                        stale: stale,
                        metrics: metrics,
                        ringSheet: $ringSheet,
                        ringPopoverSource: $ringPopoverSource,
                        ringAnchor: $ringAnchor,
                        ringBoxFrame: $ringBoxFrame,
                        ringPlacement: ringPlacement,
                        afterRingSheet: $afterRingSheet,
                        nightCard: $nightCard,
                        actions: actions
                    )
                        .padding(.top, centres ? topGap : 0)
                    if let bar = HomeView.visibleZoneBar(store: store, home: h, now: now, stale: stale) {
                        ZoneBarView(bar: bar, now: now, calendar: store.calendar, night: h.isNight).frame(width: metrics.side)
                    }
                    if centres { Spacer(minLength: 0) }
                    VStack(spacing: RailColumnFit.spacing) {
                        StatusBlockView(
                            store: store,
                            h: h,
                            now: now,
                            stale: stale,
                            narrow: false,
                            withZoneBar: false,
                            stirCard: $stirCard,
                            statusFull: $statusFull,
                            tookLessFor: $tookLessFor,
                            nightCard: $nightCard,
                            actions: actions
                        )
                    }
                    .onGeometryChange(for: Double.self) { $0.size.height.rounded() } action: { if abs($0 - railStatusHeight) >= 1 { railStatusHeight = $0 } }
                }
                .frame(minHeight: centres ? RailColumnFit.heroMinHeight(visible: railVisible) : nil)
                VStack(spacing: RailColumnFit.spacing) {
                    ScrollingCardsView(store: store, billing: billing, now: now, showPlanPicker: $showPlanPicker)
                    TodayTimelineView(store: store, open: actions.openTimeline)
                }
                .padding(.top, tall ? RailColumnFit.tallTimelineGap - RailColumnFit.spacing : 0)
            }
            .padding(.horizontal, EdgeMargins.side(mode)).padding(.top, tall ? RailColumnFit.tallTopPadding : RailColumnFit.topPadding)
            // the chip's margin, and the home indicator's room (LUL-44: the scroll runs to the screen's bottom edge)
            .padding(.bottom, HomeScrollBleed.railBottomPadding(safeBottom: safeBottom))
        }
    }

    /// The baby's name chip: pinned at the top of every page, top left (no heading). Beside it, for a few seconds, the undo capsule ("Diaper
    /// saved · Undo", "Now showing Mia · Undo"): trailing on the iPhone, centred over the ring column on the iPad and the unfolded Duo, and
    /// just below the chip row, centred, when it does not fit there (`UndoCapsuleFit`).
    private var topBar: some View {
        TopBarView(store: store, babyToast: $babyToast, capsuleRetired: $capsuleRetired, openSettings: openSettings)
    }
    @State private var capsuleRetired = false

    private struct TopBarView: View {
        @Bindable var store: AppStore
        @Binding var babyToast: BabySwitcher.Toast?
        @Binding var capsuleRetired: Bool
        let openSettings: () -> Void

        @Environment(\.layoutMode) private var mode

        /// When the saved line and the baby toast have both run out (nil: neither has been shown).
        private var capsuleDeadline: Date? {
            UndoCapsuleFit.deadline(savedAt: store.lastSaved?.at, savedSeconds: store.lastSaved?.seconds ?? AppStore.savedLineSeconds,
                                    toastAt: babyToast?.at, toastSeconds: BabySwitcher.Toast.seconds)
        }

        var body: some View {
            HeaderCapsuleLayout(alignment: UndoCapsuleFit.alignment(mode)) {
                BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openSettings)
                // ticks once a second only while a message can show, so the chip does not redraw every second at rest
                if capsuleDeadline != nil && !capsuleRetired {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        HeaderCapsuleView(store: store, babyToast: $babyToast, now: store.now)
                    }
                }
            }
            .frame(minHeight: 40)
            .clearsStatusCluster(side: EdgeMargins.side(mode))
            // retire the timer when the last message runs out
            .task(id: capsuleDeadline) {
                capsuleRetired = false
                guard let d = capsuleDeadline else { return }
                if UndoCapsuleFit.ticks(deadline: d, now: store.now) { try? await Task.sleep(for: .seconds(d.timeIntervalSince(store.now) + 0.2)) }
                if !Task.isCancelled { capsuleRetired = true }
            }
        }
    }

    /// The capsule for the newer live message, if any.
    private struct HeaderCapsuleView: View {
        @Bindable var store: AppStore
        @Binding var babyToast: BabySwitcher.Toast?
        let now: Date

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let saved = store.visibleSaved(now: now)
            let toast = babyToast.flatMap { $0.visible(at: now) ? $0 : nil }
            let message = UndoCapsuleFit.pick(savedAt: saved?.at, toastAt: toast?.at)
            Group {
                if message == .saved, let saved {
                    UndoCapsule(text: saved.text, textID: "savedLine", canUndo: saved.canUndo, undoID: "undo", mark: {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(UndoCapsule<EmptyView>.savedCheck)
                            .accessibilityHidden(true)
                    }, onUndo: { store.undoLastSaved() })
                    .id("saved-\(saved.at.timeIntervalSince1970)")
                    .transition(.undoCapsule(reduceMotion: reduceMotion))
                } else if message == .toast, let t = toast {
                    BabyToastView(toast: t, store: store) { t.undo(store); withAnimation { babyToast = nil } }
                        .id("toast-\(t.at.timeIntervalSince1970)")
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3), value: message)
        }
    }

    /// Once, for an account that has a baby but no pronoun yet.
    /// The one-time pronoun question. `compact`, on a narrow phone (an SE): one row, "Which fits?" beside the chips and the close button, so
    /// the pinned section leaves the ring its anchor times; VoiceOver reads the whole question either way.
    private struct PronounCardView: View {
        @Bindable var store: AppStore
        var compact: Bool = false

        var body: some View {
            if store.shouldAskPronoun {
                let question = "Lull says they for now. Which fits?"
                let chips = PronounChips(selection: Binding(get: { nil }, set: { if let p = $0 { Task { await store.choosePronoun(p) } } }), idPrefix: "pronounCard",
                                         compact: compact).disabled(store.savingPronoun)
                let close = Button { store.dismissPronounCard() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 44, height: 44) }
                    .accessibilityLabel("Not now").accessibilityIdentifier("pronounCard.dismiss").foregroundStyle(Theme.textDim)
                Group {
                    if compact {
                        HStack(spacing: 6) {
                            Text("Which fits?").font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                                .accessibilityLabel(question).accessibilityIdentifier("pronounCard.title")
                            Spacer(minLength: 4)
                            chips
                            close.padding(.trailing, -10)
                        }
                        .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 4)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Lull says \"they\" for now. Which fits?").font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                                    .accessibilityLabel(question).accessibilityIdentifier("pronounCard.title")
                                Spacer()
                                close
                            }
                            chips
                        }
                        .padding(14)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
                .accessibilityElement(children: .contain).accessibilityIdentifier("pronounCard")
            }
        }
    }

    private struct ScrollingCardsView: View {
        @Bindable var store: AppStore
        @Bindable var billing: BillingManager
        let now: Date
        var withPronounCard: Bool = true
        var withHint: Bool = true
        @Binding var showPlanPicker: Bool

        @Environment(\.remindersHint) private var hintOverride

        private var hintModel: RemindersHintModel { hintOverride ?? AppEnvironment.shared.remindersHint }
        private var billingBannerShows: Bool { billing.status?.showBillingGraceBanner == true || billing.status?.showTransitionGraceBanner == true }

        var body: some View {
            if withPronounCard { PronounCardView(store: store) }
            if billing.status?.showBillingGraceBanner == true {
                BillingGraceBanner()
            }
            if billing.status?.showTransitionGraceBanner == true {
                TransitionGraceBanner(until: billing.status?.transitionGraceUntil, now: now,
                                      isOwner: store.isFamilyOwner, ownerName: store.familyOwnerName) {
                    showPlanPicker = true
                }
            }
            if billing.isFree {
                FreeModeHomePill(isOwner: store.isFamilyOwner, ownerName: store.familyOwnerName) {
                    showPlanPicker = true
                }
            }
            if let d = store.doctorNotice(on: .home) {
                DoctorLine(text: d.text) { store.dismissDoctorNotice(on: .home) }
            }
            if let n = store.planNotice {
                if n.showsFlag {
                    Label(n.text(calendar: store.calendar, now: store.now), systemImage: "flag.fill").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                        .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("planNote")
                } else {
                    UnloggedSleepLine(notice: n, calendar: store.calendar, now: store.now)
                }
            }
            if let notice = store.babyNotice {
                // the baby on screen was removed on another phone
                Button { store.babyNotice = nil } label: {
                    Label(notice, systemImage: "info.circle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityIdentifier("babyNotice").accessibilityHint("Dismiss")
            }
            if let notice = store.openSleepNotice {
                // LUL-112: a double tap was dropped and another caregiver had started this sleep
                Button { store.openSleepNotice = nil } label: {
                    Label(notice, systemImage: "info.circle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityIdentifier("openSleepNotice").accessibilityHint("Dismiss")
            }
            if let err = store.lastError {
                Button { store.lastError = nil } label: {
                    Label(err, systemImage: "exclamationmark.triangle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityIdentifier("lastError").accessibilityHint("Dismiss")
            }
            if withHint { RemindersHintCard(store: store, hint: hintModel, billingBanner: billingBannerShows, freePill: billing.isFree) }
        }
    }

    /// One quiet line under the status while offline (or the pulls keep failing): no icon, no button. The planning light goes on as it is.
    private struct OfflineLineView: View {
        @Bindable var store: AppStore

        var body: some View {
            if store.offlineLineShown {
                Text(OfflineLine.text).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                    .accessibilityIdentifier("offlineLine")
            }
            StaleLineView(store: store)
        }
    }

    /// A stale plan: "Plan not refreshed · Try again" in the same quiet style, Try again asking for a new plan (as pull to refresh does);
    /// "Refreshing the plan…" while it runs; a failure's short note under it.
    private struct StaleLineView: View {
        @Bindable var store: AppStore

        var body: some View {
            if store.replanning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Refreshing the plan…").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                .accessibilityElement(children: .combine).accessibilityIdentifier("staleLine")
            } else if store.staleLineShown {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Plan not refreshed").foregroundStyle(Theme.textDim)
                        Text("·").foregroundStyle(Theme.textDim).accessibilityHidden(true)
                        Button("Try again") { Task { await store.retryPlan() } }
                            .buttonStyle(.plain).foregroundStyle(Theme.accent)
                            .accessibilityHint("Refreshes the plan").accessibilityIdentifier("staleTryAgain")
                    }
                    if let note = store.staleNote {
                        Text(note).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("replanNote")
                    }
                }
                .font(Theme.ui(13))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                .accessibilityElement(children: .contain).accessibilityIdentifier("staleLine")
            }
        }
    }

    /// The one most urgent thing, kept above the buttons: a decision, else a question, else the plan's status line.
    private struct PinnedStatusView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        let now: Date
        @Binding var statusFull: StatusFull?
        @Binding var tookLessFor: EventDTO?
        @Binding var nightCard: NightCardItem?
        let openDecision: (DecisionFollowUp) -> Void

        var body: some View {
            switch store.homeSlot(home: h, now: now) {
            case .decision:
                if let d = store.homeDecision(now: now) {
                    DecisionBanner(decision: d, asleep: h.phase == .asleep, locked: store.sleepControlsLocked(now: store.now, tick: store.lockTick)) {
                        if let follow = store.choose($0, in: d) { openDecision(follow) }
                    }
                }
            case .bottle(let c):
                // LUL-81: how the bottle just logged went, in the decision card's place (the big buttons stay: the next feed or a nap may start)
                BottleFollowUpBanner(card: c, unit: store.volumeUnit, calendar: store.calendar,
                                     onAnswer: { store.answerBottle(c.event, $0) }, onTookLess: { tookLessFor = c.event })
            case .question:
                if let q = store.question {
                    // A new question (or a retry after a failed send) starts with no answers picked.
                    QuestionCard(question: q, now: now) { answers in Task { await store.answer(q, answers: answers, on: .home) } }
                        .id("\(q.id)-\(store.answerAttempt)")
                }
            case .headline:
                if let line = store.headlineLine(h, now: now) {
                    let headline = line.text
                    // the planner's own line, when it says more than the headline
                    let detail = HomeModel.statusDetail(statusLine: store.visibleStatusLine, headline: headline, home: h, plan: store.plan, now: now)
                    VStack(alignment: .leading, spacing: 4) {
                        // two lines each; cut, the words open in full
                        StatusText(headline: headline, spokenHeadline: line.spoken, detail: detail, compactHeadline: line.compactText) { statusFull = StatusFull(headline: headline, detail: detail) }
                        nightLine(h, now: now).padding(.top, 6)
                    }
                    .padding(HomeView.statusPadding).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.statusCard))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
                    .layoutProbe("statusCard")
                }
            case .none:
                EmptyView()
            }
        }

        /// At night, under the status: "Stirred at 1:20 AM" with Back asleep, or "Awake since 4:55 AM. Up for good?" with Up for the day.
        @ViewBuilder private func nightLine(_ h: HomeModel, now: Date) -> some View {
            if let s = StirLine.make(events: store.events, now: now, calendar: store.calendar) {
                NightLine(text: s.text, icon: "waveform", iconTint: Theme.sand, pill: "Back asleep", pillID: "backAsleep") { nightCard = .backAsleep }
            } else if let up = UpLine.text(h, now: now, calendar: store.calendar) {
                NightLine(text: up, icon: "moon.stars", iconTint: Theme.textDim, pill: "Up for the day", pillIcon: "sun.max.fill", pillID: "upForTheDay") {
                    nightCard = .upForTheDay
                }
            }
        }
    }

    /// The two big buttons, hidden while a decision card asks: its choices are the actions then (option A).
    private struct BigButtonsView: View {
        @Bindable var store: AppStore
        let h: HomeModel
        @Binding var stirCard: StirCardItem?
        let openFeed: () -> Void
        let openAsleep: () -> Void
        let openAwake: () -> Void

        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            if store.homeDecision(now: store.now) == nil {
                let sleepLocked = store.sleepControlsLocked(now: store.now, tick: store.lockTick)   // the lock runs out on its own: draw again then
                GlassEffectContainer(spacing: 12) {
                    // from the accessibility sizes the two buttons sit one above the other, each as wide as the screen
                    let stack = Theme.stacksRows(dynamicTypeSize)
                    let layout = stack ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        switch h.phase {
                        case .awake:
                            GlassActionButton(title: "Asleep", action: .asleep, phase: h.phase, locked: sleepLocked, id: "btn.asleep") { Haptics.tap(); openAsleep() }
                            GlassActionButton(title: "Feeding", action: .feeding, phase: h.phase, id: "btn.feeding") { Haptics.tap(); openFeed() }
                        case .asleep:
                            GlassActionButton(title: "Stirring", action: .stirring, phase: h.phase, locked: sleepLocked, id: "btn.stirring") { Haptics.tap(); stirCard = StirCardItem(sleepID: h.openSleep?.id) }
                            // at night: Night waking, or Up for the day from 90 min before the morning window
                            GlassActionButton(title: WakeKind.of(h, now: store.now).title, action: .awake, phase: h.phase, locked: sleepLocked, id: "btn.awake") {
                                Haptics.tap(); openAwake()
                            }
                        }
                    }
                }
            }
        }
    }
}

/// While a breast feed runs: "Feeding · right, 12 min", with switch side, pause and stop. Tap the bar for the timer sheet.
struct RunningFeedBar: View {
    @Bindable var store: AppStore
    let feed: FeedSession
    var narrow = false
    let open: () -> Void

    var body: some View {
        let f = feed
        let other = f.currentSide == "left" ? "right" : "left"
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: "heart").frame(width: 40, height: 40).background(Circle().fill(Color(red: 0.2, green: 0.45, blue: 0.4)))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(f.isPaused ? "Paused" : "Feeding") · \(f.currentSide ?? "")").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        Text(HomeModel.durationText(f.activeElapsed(now: store.now))).font(Theme.display(22, weight: .semibold)).foregroundStyle(Theme.text)
                            .lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("feedBar.open")
                .accessibilityLabel("Feeding on the \(f.currentSide ?? "") side, \(HomeModel.durationText(f.activeElapsed(now: store.now)))\(f.isPaused ? ", paused" : ""). Opens the timer.")
            barButton("arrow.left.arrow.right", narrow ? nil : other.capitalized, "feedBar.switch", "Switch to the \(other) side") { store.switchFeedSide(to: other) }
            barButton(f.isPaused ? "play.fill" : "pause.fill", nil, "feedBar.pause", f.isPaused ? "Resume" : "Pause") { f.isPaused ? store.resumeFeed() : store.pauseFeed() }
            barButton("stop.fill", nil, "feedBar.stop", "Stop and save the feed") { Haptics.ok(); store.finishFeed() }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.cardHi))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(red: 0.45, green: 0.85, blue: 0.7).opacity(0.6)))
        .foregroundStyle(Theme.text)
        .accessibilityElement(children: .contain).accessibilityIdentifier("feedBar")
    }

    private func barButton(_ icon: String, _ title: String?, _ id: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                if let title { Text(title).font(Theme.ui(15, weight: .semibold)) }
            }.padding(.horizontal, title == nil ? 0 : 12).frame(minWidth: 44, minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        }.buttonStyle(.plain).accessibilityIdentifier(id).accessibilityLabel(label)
    }
}

struct UpcomingSheet: View {
    let rows: [PlanRow]
    /// A row's time, "~2:35 PM" (it stands alone in its row).
    static func timeText(_ r: PlanRow, calendar: Calendar = .current) -> String { "~" + Fmt.time(r.gradient?.idealDown ?? r.likely, calendar: calendar) }
    var body: some View {
        NavigationStack {
            List(rows) { r in
                let time = Self.timeText(r)
                HStack { Text(label(r)); Spacer(); Text(Fmt.keepingTimesTogether(time)).foregroundStyle(Theme.textDim).accessibilityLabel(time) }
                    .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .navigationTitle("Rest of today").navigationBarTitleDisplayMode(.inline)
        }
    }
    private func label(_ r: PlanRow) -> String {
        switch r.kind { case PlanKind.nap: "Nap"; case PlanKind.bedtime: "Bedtime"; case PlanKind.dreamFeed: "Dream feed"; default: r.kind.capitalized }
    }
}

/// A decision on Home (option A): a light glass card with a faint tint of the state colour, a thin bright rim and an icon before the
/// question; the choices are flat pills inside it (not glass on glass), the first one emphasized. One row when they fit, else the first
/// on its own row and the others side by side, and one per row at the accessibility sizes.
struct DecisionBanner: View {
    let decision: DecisionDTO
    /// The state colour: lavender while asleep, the accent while awake.
    var asleep = false
    /// Off while the plan for a sleep change is on its way.
    var locked = false
    var onChoose: (DecisionAction) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    enum Topic: Equatable { case wake, putDown, feed, other }
    static func topic(_ d: DecisionDTO) -> Topic {
        let point = d.id.split(separator: ":").last.map { $0.lowercased() } ?? ""
        let choices = Set(d.actions.map(\.choice))
        if point.contains("wake") || !choices.isDisjoint(with: ["waking_now", "let_sleep"]) { return .wake }
        if point.contains("down") || !choices.isDisjoint(with: ["putting_down", "not_tired"]) { return .putDown }
        if point.contains("feed") || choices.contains("feeding") { return .feed }
        return .other
    }
    /// The banner's short words ("10 more min"); notifications and the Log keep the full ones.
    static func label(_ a: DecisionAction) -> String { a.choice == "ten_more" ? "10 more min" : a.label }
    /// Voice Control's names for a choice: the short words on the pill, and the full ones VoiceOver reads, so "Tap 10 more min" works.
    static func inputLabels(_ a: DecisionAction) -> [String] { label(a) == a.label ? [a.label] : [label(a), a.label] }

    private var tint: Color { asleep ? Theme.lavender : Theme.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                icon.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                // never cut short: the pinned section grows and the ring makes room (HomeFit)
                Text(decision.text).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
            choices
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.08)), in: .rect(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.28), lineWidth: 0.75))
        .accessibilityElement(children: .contain).accessibilityIdentifier("decisionBanner").layoutProbe("decisionBanner")
    }

    @ViewBuilder private var icon: some View {
        switch Self.topic(decision) {
        case .wake: Image(systemName: "alarm").font(.system(size: 15, weight: .semibold)).foregroundStyle(tint).accessibilityHidden(true)
        case .putDown: Image(systemName: "moon").font(.system(size: 15, weight: .semibold)).foregroundStyle(tint).accessibilityHidden(true)
        case .feed: RingEntryGlyph(kind: .bottle(ml: nil, milk: nil), size: 20, outline: false)
        case .other: EmptyView()
        }
    }

    @ViewBuilder private var choices: some View {
        let a = decision.actions
        if Theme.stacksRows(dynamicTypeSize) || a.count > 3 {
            VStack(spacing: 8) { ForEach(a.indices, id: \.self) { pill(a[$0], first: $0 == 0, fill: true) } }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { ForEach(a.indices, id: \.self) { pill(a[$0], first: $0 == 0, fill: false) } }
                VStack(spacing: 8) {
                    if let f = a.first { pill(f, first: true, fill: true) }
                    if a.count > 1 { HStack(spacing: 8) { ForEach(a.indices.dropFirst(), id: \.self) { pill(a[$0], first: false, fill: true) } } }
                }
                VStack(spacing: 8) { ForEach(a.indices, id: \.self) { pill(a[$0], first: $0 == 0, fill: true) } }
            }
        }
    }

    private func pill(_ a: DecisionAction, first: Bool, fill: Bool) -> some View {
        Button { Haptics.ok(); onChoose(a) } label: {
            Text(Self.label(a)).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                .padding(.horizontal, 14).frame(maxWidth: fill ? .infinity : nil, minHeight: 44)
                .background(Capsule().fill(first ? tint.opacity(0.3) : .white.opacity(0.08)))
                .overlay(Capsule().stroke(first ? tint : .white.opacity(0.18), lineWidth: first ? 1.5 : 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(locked).opacity(locked ? 0.5 : 1)
        .accessibilityLabel(a.label).accessibilityInputLabels(Self.inputLabels(a).map { Text($0) }).accessibilityIdentifier("decision.\(a.choice)")
    }
}

/// "Lull asks": solid lavender, one question at a time, drains toward expiry, swipe sideways to skip.
struct QuestionCard: View {
    let question: QuestionDTO
    let now: Date
    var onDone: ([QuestionAnswer]) -> Void
    @State private var answers: [QuestionAnswer] = []
    @State private var drag: CGFloat = 0
    /// A pager above the card hosts the swipe (`CardSwipe`); otherwise the SwiftUI drag is used.
    @State private var hosted = false

    private var index: Int { answers.count }

    var body: some View {
        let total = max(1, question.expiresAt.timeIntervalSince(question.askedAt))
        let left = max(0, question.expiresAt.timeIntervalSince(now))
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { g in
                Capsule().fill(.white.opacity(0.25)).overlay(alignment: .leading) {
                    Capsule().fill(.white).frame(width: g.size.width * left / total)
                }
            }.frame(height: 4)
            headerRow(left: left)
            if index < question.items.count {
                let item = question.items[index]
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.text)
                        .font(Theme.ui(17, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        QuestionOptions(options: item.options, idPrefix: "question.option") { option in
                            answer(option: option)
                        }
                        QuestionSkipFooter(accessibilityID: "question.skip") {
                            answer(option: nil)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.lavenderSolid))
        .offset(x: drag)
        // A horizontal drag on the card skips the question. It is a UIKit pan the pager's own pan waits for, so inside the Home pager the
        // drag is the card's and never turns the page (a SwiftUI gesture, even a high priority one, only sometimes won against it).
        .background(CardSwipe(hosted: $hosted, onChanged: { drag = $0 }, onEnded: { w in
            finishDrag(w)
        }))
        // no pager above the card (wide iPad): the plain SwiftUI drag does it
        .gesture(DragGesture(minimumDistance: 20)
            .onChanged { drag = $0.translation.width }
            .onEnded { finishDrag($0.translation.width) }, including: hosted ? .subviews : .all)
        .accessibilityElement(children: .contain).accessibilityIdentifier("questionCard")
        .layoutProbe("questionCard")
    }

    @ViewBuilder private func headerRow(left: TimeInterval) -> some View {
        let leftLabel = HStack(spacing: 0) {
            Text("Lull asks").font(Theme.ui(12, weight: .semibold)).textCase(.uppercase)
            if let step = QuestionOptionsLayout.stepText(index: index, count: question.items.count) {
                Text(" · ").font(Theme.ui(12, weight: .medium))
                Text(step)
                    .font(Theme.ui(12, weight: .medium))
                    .accessibilityIdentifier("question.step")
            }
        }
        let rightLabel = Text("goes away in \(max(1, Int(ceil(left / 60)))) min")
            .font(Theme.ui(12))
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                leftLabel.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                rightLabel.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 2) {
                leftLabel.fixedSize(horizontal: false, vertical: true)
                rightLabel.fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white.opacity(0.85))
    }

    private func finishDrag(_ w: CGFloat) {
        if abs(w) > 100 { answer(option: nil) }
        withAnimation { drag = 0 }
    }

    private func answer(option: String?) {
        guard index < question.items.count else { return }
        Haptics.tap()
        answers.append(QuestionAnswer(itemId: question.items[index].id, option: option, text: nil, skipped: option == nil))
        if answers.count == question.items.count { onDone(answers) }
    }
}

/// The card's horizontal swipe as a UIKit pan hosted on the horizontal scroll view above it (the Home pager), which that scroll view's own
/// pan waits for: a horizontal drag that starts on the card is the card's and never turns the page; a vertical one fails it and scrolls.
/// One pan per pager, shared by every card (`PagerSwipe`); a card finds its pager when it joins the window and again at each layout until
/// it has. `hosted` tells the card whether to leave the swipe to this (else it uses a SwiftUI drag).
struct CardSwipe: UIViewRepresentable {
    @Binding var hosted: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat) -> Void

    func makeUIView(context: Context) -> AnchorView {
        let v = AnchorView(); v.isUserInteractionEnabled = false; v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: AnchorView, context: Context) {
        v.onChanged = onChanged; v.onEnded = onEnded
        v.onHosted = { h in if hosted != h { DispatchQueue.main.async { hosted = h } } }
        v.attachIfNeeded()
    }
    static func dismantleUIView(_ v: AnchorView, coordinator: ()) { v.detach() }

    final class AnchorView: UIView {
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat) -> Void = { _ in }
        var onHosted: (Bool) -> Void = { _ in }
        private weak var pager: PagerSwipe?

        override func didMoveToWindow() { super.didMoveToWindow(); attachIfNeeded() }
        override func layoutSubviews() { super.layoutSubviews(); attachIfNeeded() }

        func attachIfNeeded() {
            guard pager == nil, window != nil else { return }
            // the nearest scroll view above that scrolls sideways (the pager): it has laid out once its content is wider than it is
            var view = superview
            while let v = view {
                if let s = v as? UIScrollView, s.contentSize.width > s.bounds.width + 1 {
                    let p = PagerSwipe.shared(for: s)
                    p.register(self); pager = p
                    onHosted(true)
                    return
                }
                view = v.superview
            }
        }
        func detach() { pager?.unregister(self); pager = nil }
    }
}

/// The one pan of a pager. The pager's own pan waits for it to fail; it begins only for a horizontal drag that starts on a registered card.
final class PagerSwipe: NSObject, UIGestureRecognizerDelegate {
    private static var key = 0
    private let pan = UIPanGestureRecognizer()
    private let cards = NSHashTable<CardSwipe.AnchorView>.weakObjects()
    private weak var active: CardSwipe.AnchorView?

    static func shared(for scroll: UIScrollView) -> PagerSwipe {
        if let p = objc_getAssociatedObject(scroll, &key) as? PagerSwipe { return p }
        let p = PagerSwipe(scroll)
        objc_setAssociatedObject(scroll, &key, p, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return p
    }

    private init(_ scroll: UIScrollView) {
        super.init()
        pan.addTarget(self, action: #selector(handle(_:)))
        pan.delegate = self
        scroll.addGestureRecognizer(pan)
        scroll.panGestureRecognizer.require(toFail: pan)
    }

    func register(_ c: CardSwipe.AnchorView) { cards.add(c) }
    func unregister(_ c: CardSwipe.AnchorView) { cards.remove(c); if active === c { active = nil } }
    var cardCount: Int { cards.allObjects.count }

    @objc private func handle(_ g: UIPanGestureRecognizer) {
        guard let c = active else { return }
        let x = g.translation(in: g.view).x
        switch g.state {
        case .changed: c.onChanged(x)
        case .ended: c.onEnded(x); active = nil
        case .cancelled, .failed: c.onEnded(0); active = nil
        default: break
        }
    }

    // the touch must start on a card, and the move must be horizontal
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        active = cards.allObjects.first { $0.window != nil && $0.bounds.contains(touch.location(in: $0)) }
        return active != nil
    }
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard active != nil, let p = g as? UIPanGestureRecognizer else { return false }
        let v = p.velocity(in: p.view)
        return abs(v.x) > abs(v.y)
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
}

/// LUL-44: Home's scrolls beside the ring (the wide layout's right-hand column) and beside the rail (one column) run down to the screen's
/// bottom edge, under the home indicator, so a scrolled card is never cut at a line floating above it. The room under the last row is
/// inside the scroll. The ring's column keeps the safe height (`WideRingFit`, `RailColumnFit`). Never the iPhone's layout, whose bar sits
/// in the bottom safe area.
enum HomeScrollBleed {
    /// The least room under the last row, and the gap kept above the home indicator (the wide column; the one column beside the rail).
    static let minBottom = 24.0, wideGap = 14.0, railGap = 12.0
    static func wideBottomPadding(safeBottom: Double) -> Double { max(minBottom, max(0, safeBottom) + wideGap) }
    static func railBottomPadding(safeBottom: Double) -> Double { max(minBottom, max(0, safeBottom) + railGap) }
    /// A bleeding scroll's visible height above the bottom safe area (what it measured before it bled), rounded to the point.
    static func safeVisible(height: Double, bottomBleed: Double) -> Double { max(0, height - max(0, bottomBleed)).rounded() }
}

/// Home's page 2 on the phone: the day's feed, newest first, in the same column. Its own view so that LullTests' layout harness renders
/// this same page (LUL-84: LUL-71's check of the "Earlier today" header on the real page).
struct HomeFeedPage: View {
    /// LUL-150: baseline top inset floor (also shared with compact `StatsView` via `StatsLayout.scrollTopInset(pinned:)`).
    static let topInset: CGFloat = 68

    /// LUL-153: full visual art footprint of the active sun or moon (disc + rays, including maximum oscillation) in window coordinates
    /// (`y = 0` at the top of the screen). Mirrors `AmbientPainter.drawSun` / `drawMoon` without moving or shrinking the art.
    static func orbArtFrame(state: AmbientState, sky: AmbientSkyMetrics) -> CGRect {
        let scene = state.scene
        if scene.sunAlpha > 0.002 {
            let base = AmbientOrbPlacement.sun(scene, sky)
            let cx = Double(base.x), cy = Double(base.y)
            let r = AmbientOrbPlacement.sunRadius + (scene.rays > 0.002 ? 22 : 0)
            // drawSun shifts the sun by (8 * sin(w), 5 * cos(w)); +5 is the lowest (and still-frame w = 0) center.
            return CGRect(x: cx - 8 - r, y: cy - 5 - r, width: 2 * (r + 8), height: 2 * (r + 5))
        }
        if scene.moonAlpha > 0.002 {
            let base = AmbientOrbPlacement.moon(scene, sky)
            let cx = Double(base.x), cy = Double(base.y)
            let r = AmbientOrbPlacement.moonRadius
            // drawMoon shifts the moon by (3 * sin(w), 2 * cos(w)); +2 is the lowest (and still-frame w = 0) center.
            return CGRect(x: cx - 3 - r, y: cy - 2 - r, width: 2 * (r + 3), height: 2 * (r + 2))
        }
        return .zero
    }

    /// LUL-153: top inset for `HomeFeedPage` so the first timeline section header row (including `comingUp.toggle`'s 12 pt upward 44 pt
    /// tap-target overhang) and first card (including the LUL-159 `NOW` card) always sit strictly below the active sun/moon art on every
    /// compact phone across day, night, and daytime nap.
    static func topInset(for state: AmbientState) -> CGFloat {
        let scene = state.scene
        let maxOrbBottomFromSafeTop: Double
        if scene.sunAlpha > 0.002 {
            let r = AmbientOrbPlacement.sunRadius + (scene.rays > 0.002 ? 22 : 0)
            maxOrbBottomFromSafeTop = scene.sun.compact.maxDy + 5 + r
        } else if scene.moonAlpha > 0.002 {
            maxOrbBottomFromSafeTop = scene.moon.compact.maxDy + 2 + AmbientOrbPlacement.moonRadius
        } else {
            return topInset
        }
        // topBar starts at least EdgeMargins.gapBelowStatusBar (12 pt) below safeArea.top and has minHeight 40 pt.
        let minTopBarFromSafeTop = Double(EdgeMargins.gapBelowStatusBar) + 40
        // 12 pt clears comingUp.toggle's `.padding(.vertical, -12)` 44 pt tap target + 8 pt breathing room below the art.
        let clearance = CGFloat(ceil(maxOrbBottomFromSafeTop - minTopBarFromSafeTop)) + 20
        return max(topInset, clearance)
    }

    @Bindable var store: AppStore
    var open: (TodayTimeline.Entry, CGRect) -> Void = { _, _ in }

    var body: some View {
        ScrollView {
            TodayTimelineView(store: store, open: open)
                .padding(.horizontal, 20)
                .padding(.top, Self.topInset(for: AmbientState.of(store.home)))
                .padding(.bottom, HomeView.fade)
        }
        .scrollIndicators(.hidden).refreshable { await store.pullToRefresh() }.accessibilityIdentifier("feedScroll")
    }
}
