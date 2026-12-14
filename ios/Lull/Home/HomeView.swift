import SwiftUI

struct HomeView: View {
    @Bindable var store: AppStore
    @Bindable private var family = AppEnvironment.shared.family
    var openFeed: () -> Void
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// False while another tab shows (Home is kept alive behind it): the planning light is then not drawn.
    @Environment(\.tabActive) private var tabActive
    @Environment(\.scenePhase) private var scenePhase
    /// The Stirring card, for the sleep that was open when it opened.
    @State private var stirCard: StirCardItem?
    /// Back asleep (after a stir) or Up for the day (awake late at night), from the status card's line.
    @State private var nightCard: NightCardItem?
    enum NightCardItem: String, Identifiable { case backAsleep, upForTheDay; var id: String { rawValue } }
    struct StirCardItem: Identifiable { let id = UUID(); let sleepID: String? }
    /// A sheet opened from the ring: an entry's editor, the list behind a "…" marker, or a sleep's card.
    @State private var ringSheet: RingSheet?
    /// Where the popover's arrow points (the tapped target, in the ring box's coordinates).
    @State private var ringAnchor: CGRect = .zero
    /// The page's safe area and the ring's box, in the window: where a ring popup has room (RingPopover.placement).
    @State private var pageFrame: CGRect = .zero
    @State private var ringBoxFrame: CGRect = .zero
    @State private var placements = PopupPlacements()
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
            }
        }
    }

    @Environment(\.layoutMode) private var mode
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The zone bar's height and the rest of the pinned section's (status or decision, buttons, feed bar), each measured on its own so
    /// where the bar goes does not change them: the ring is sized so its anchor times stay above the pinned section (see `HomeFit`).
    @State private var zoneBarHeight: Double = 0
    @State private var pinnedRestHeight: Double = 0

    var body: some View {
        GeometryReader { geo in
            // Home shows no seconds: it is built once a minute, with its model built once per tick. Only the Undo line has a short timer.
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                let now = store.now
                let h = store.home
                let stale = store.planStaleShown
                switch mode {
                case .compact: phoneLayout(h, now: now, stale: stale, width: geo.size.width, height: geo.size.height)
                case .portrait: phoneLayout(h, now: now, stale: stale, width: min(geo.size.width, mode.contentWidth ?? geo.size.width), height: geo.size.height, container: geo.size.width)
                case .wide: wideLayout(h, now: now, stale: stale, size: geo.size)
                }
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pageFrame = $0 }
        // Stirring opens the same modal as Feeding, Awake and Asleep (a form sheet on the iPad, never a popover that can be cropped)
        .sheet(item: $stirCard) { c in StirDetailsSheet(store: store, sleepID: c.sleepID).formSheet() }
        .sheet(item: $nightCard) { c in
            switch c {
            case .backAsleep: BackAsleepSheet(store: store).formSheet()
            case .upForTheDay: UpForTheDaySheet(store: store).formSheet()
            }
        }
        .overlay(alignment: .top) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in savedLine(now: store.now) }
        }
        // someone joined the family: a quiet one-time banner under the header
        .overlay(alignment: .top) {
            if let n = family.joinNotice {
                FamilyNoticeBanner(notice: n, initial: String(n.title.first ?? "?")) { withAnimation { family.dismissJoinNotice() } }
                    .padding(.horizontal, 20).padding(.top, 56).transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sheet(item: Binding(get: { ringSheet.flatMap { asPopover($0) ? nil : $0 } }, set: { ringSheet = $0 }),
               onDismiss: { let next = afterRingSheet; afterRingSheet = nil; next?() }) { s in
            if RingPopover.usesPopover(mode) {
                // an iPad popup with no room as a popover: the card, a form sheet with the popovers' dark backing; one that sizes itself (a
                // nap, a group, a predicted feed, a stir) as tall as its content, the editors at the form's size
                switch s {
                case .pastNap, .entries, .predicted, .stir:
                    ringSheetContent(s).presentationSizing(.form.fitted(horizontal: false, vertical: true)).presentationBackground(PadPopover.background)
                default:
                    ringSheetContent(s).formSheet().presentationBackground(PadPopover.background)
                }
            } else {
                ringSheetContent(s)
            }
        }
        .sheet(item: $timelineSheet) { s in
            if case .entries(let ids) = s {
                // a timeline feed group: the same list, with its own editor (the ring's sheet state is not this one)
                TimelineEntriesSheet(store: store, ids: ids, padDetail: RingPopover.usesPopover(mode)).formSheet()
            } else { ringSheetContent(s).formSheet() }
        }
    }

    @ViewBuilder private func ringSheetContent(_ s: RingSheet) -> some View {
        switch s {
        case .edit(let e): EventEditor(store: store, event: e)
        case .entries(let ids):
            if RingPopover.usesPopover(mode) {
                // the iPad: each entry in full, with an Edit button
                let es = store.events.filter { ids.contains($0.id) && !$0.deleted }
                PadEntryGroupPopover(group: PadEntryGroup(entries: es, events: store.events, isNight: store.home.isNight, calendar: store.calendar, plan: store.plan,
                                                          account: store.familyAccount()),
                                     palette: store.home.isNight ? .night : .day,
                                     onBackAsleep: groupOffersBackAsleep(es) ? { closeRingSheet { nightCard = .backAsleep } } : nil,
                                     onEdit: { id in if let e = store.events.first(where: { $0.id == id }) { closeRingSheet { ringSheet = .edit(e) } } },
                                     onClose: { ringSheet = nil })
            } else {
                RingEntriesPopover(store: store, ids: ids, width: 320, palette: store.home.isNight ? .night : .day,
                                   onBackAsleep: { closeRingSheet { nightCard = .backAsleep } }) { e in
                    closeRingSheet { ringSheet = .edit(e) }
                }
            }
        case .predicted(let p):
            PredictedFeedPopover(card: PredictedFeedCard(prediction: p, now: store.now, suggestedSide: store.suggestedSide, calendar: store.calendar),
                                 width: RingPopover.usesPopover(mode) ? 440 : 340,
                                 onLog: {
                                     // a bottle is logged at once (with Undo) and its editor opens; a breast feed opens the feed sheet
                                     if let e = store.logPredicted(p) { closeRingSheet { ringSheet = .edit(e) } } else { closeRingSheet { openFeed() } }
                                 },
                                 onClose: { ringSheet = nil })
        case .pastNap(let n):
            PadNapPopover(nap: n,
                          onEdit: { if let e = store.events.first(where: { $0.id == n.sleepID }) { closeRingSheet { ringSheet = .edit(e) } } },
                          onAsk: { text in closeRingSheet { openChat(text) } },
                          onClose: { ringSheet = nil })
        case .decision(let e): DecisionDetailView(store: store, event: e)
        case .stir(let c):
            StirPopover(card: c, width: RingPopover.usesPopover(mode) ? 380 : 320,
                        onEdit: { if let e = store.events.first(where: { $0.id == c.stirID }) { closeRingSheet { ringSheet = .edit(e) } } },
                        onBackAsleep: { closeRingSheet { nightCard = .backAsleep } })
        case .current(let c):
            RingSleepCardSheet(content: .current(c), sleepLocked: store.sleepControlsLocked(now: store.now, tick: store.lockTick),
                               onWakeUp: { closeRingSheet(then: openAwake) },
                               onEditStart: { if let e = store.events.first(where: { $0.id == c.sleepID }) { closeRingSheet { ringSheet = .edit(e) } } },
                               onAsk: { text in closeRingSheet { openChat(text) } })
        case .planned(let c):
            RingSleepCardSheet(content: .planned(c), onAsk: { text in closeRingSheet { openChat(text) } })
        }
    }

    /// A tap on a timeline entry: its editor (or the decision) or the feeds' list, in a form sheet.
    private func openTimeline(_ e: TodayTimeline.Entry) {
        guard let first = e.eventIDs.first, let ev = store.events.first(where: { $0.id == first }) else { return }
        if e.kind == .feed && e.eventIDs.count > 1 { timelineSheet = .entries(e.eventIDs) }
        else if ev.type == EventKind.decision { timelineSheet = .decision(ev) }
        else { timelineSheet = .edit(ev) }
    }

    private func closeRingSheet(then next: @escaping () -> Void) { afterRingSheet = next; ringSheet = nil }
    /// A group with a stir he can still settle from offers Back asleep.
    private func groupOffersBackAsleep(_ es: [EventDTO]) -> Bool {
        es.contains { $0.type == EventKind.stir && (StirCard(stir: $0, events: store.events, now: store.now, calendar: store.calendar)?.offersBackAsleep ?? false) }
    }

    /// A ring popup is a popover where it presents as one and, on the iPad, where its ideal size fits under or over the tapped target; else
    /// the card.
    private func asPopover(_ s: RingSheet) -> Bool { RingPopover.presentsAsPopover(s, mode: mode) && placement(s) != nil }

    /// Under or over the target, or nil for the card: from the popup's ideal size and the room in the window. The iPhone's small popovers
    /// (a group, a predicted feed, a stir) keep their place.
    private func placement(_ s: RingSheet) -> RingPopover.Placement? {
        guard RingPopover.usesPopover(mode) else { return .below }
        let anchor = ringAnchor.offsetBy(dx: ringBoxFrame.minX, dy: ringBoxFrame.minY)
        let key = "\(s.id)|\(anchor)|\(pageFrame)"
        if let hit = placements.cached(key) { return hit }
        let p = RingPopover.placement(ideal: idealPopupSize(s), anchor: anchor, container: pageFrame)
        placements.store(key, p)
        return p
    }

    /// The popup's ideal size, as the popover would show it: the editor and the decision at their 440 × 700; the sleep cards (a navigation
    /// stack, which has no ideal height) at 480 × 460; the rest measured.
    private func idealPopupSize(_ s: RingSheet) -> CGSize {
        switch s {
        case .edit, .decision: return CGSize(width: PadPopover.width(.editor), height: Self.editorMinHeight)
        case .current, .planned: return CGSize(width: PadPopover.width(.card), height: 460)
        case .pastNap, .entries, .predicted, .stir:
            let host = UIHostingController(rootView: ringSheetContent(s).environment(\.layoutMode, mode))
            return host.sizeThatFits(in: CGSize(width: max(pageFrame.width, 1), height: .greatestFiniteMagnitude))
        }
    }

    static func popoverWidth(_ s: RingSheet) -> CGFloat? {
        switch s {
        case .edit, .decision: PadPopover.width(.editor)
        case .current, .planned: PadPopover.width(.card)
        case .pastNap, .entries, .predicted, .stir: nil   // they size themselves
        }
    }
    /// A form (the editor) needs room for its fields; the cards and lists are as tall as their content.
    static func popoverMinHeight(_ s: RingSheet) -> CGFloat? { if case .edit = s { return editorMinHeight }; return nil }
    static let editorMinHeight: CGFloat = 700

    /// The entries of the "…" marker whose popover is open (the ring rings it in sand).
    private var openGroupIDs: [String]? { if case .entries(let ids) = ringSheet { return ids }; return nil }

    private func openRing(_ a: RingTarget.Action) {
        switch a {
        case .sleep(let id, false) where RingPopover.usesPopover(mode):
            // the iPad: the nap in full, from where Edit nap opens its editor
            if let e = store.events.first(where: { $0.id == id }) {
                if let d = PadNapDetail(sleep: e, events: store.events, plan: store.plan, isNight: store.home.isNight, calendar: store.calendar) { ringSheet = .pastNap(d) }
                else { ringSheet = .edit(e) }
            }
        case .entry(let id), .sleep(let id, false): if let e = store.events.first(where: { $0.id == id }) { ringSheet = .edit(e) }
        case .entries(let ids): ringSheet = .entries(ids)
        case .sleep(_, true):
            if let c = CurrentSleepCard(home: store.home, plan: store.plan, now: store.now, calendar: store.calendar) { ringSheet = .current(c) }
        case .planned(let rowID):
            if let row = store.plan?.rows.first(where: { $0.id == rowID }), let c = PlannedSleepCard(row: row, calendar: store.calendar) { ringSheet = .planned(c) }
        case .predicted(let rowID):
            if let p = store.feedPredictions.first(where: { $0.id == rowID }) { ringSheet = .predicted(p) }
        case .stir(let id):
            if let e = store.events.first(where: { $0.id == id }), let c = StirCard(stir: e, events: store.events, now: store.now, calendar: store.calendar) {
                ringSheet = .stir(c)
            }
        }
    }

    /// Height of the soft edge where the scrolling content meets the top and the pinned section.
    static let fade: CGFloat = 18
    private var fadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
        }
    }

    /// The ring with its centre and its tap areas.
    @ViewBuilder private func ringBlock(_ h: HomeModel, now: Date, stale: Bool, metrics: RingMetrics) -> some View {
        let ring = DayRingModel.make(events: store.events, plan: store.plan, now: now, calendar: store.calendar, home: h,
                                     feedPaused: store.feed?.isPaused ?? false, planIsStale: stale, loggedPredictions: store.loggedPredictions, feedKnowledge: store.feedKnowledge)
        let palette: RingPalette = h.isNight ? .night : .day
        ZStack {
            DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), highlight: openGroupIDs)
                .dynamicTypeSize(...Theme.ringTypeLimit)   // the ring is sized to the screen: its labels stop growing at xxxLarge
            PlanningLightView(boxWidth: CGFloat(metrics.side),
                              mode: PlanningIndicator.mode(planning: store.isPlanning, reduceMotion: reduceMotion,
                                                           visible: PlanningIndicator.isVisible(tabActive: tabActive, scene: scenePhase)),
                              palette: palette, paused: scenePhase != .active)
            // the centre block is centred on the ring's centre, 10 u below the box's middle
            DayRingCenter(home: h, ring: ring, palette: palette, now: now, stale: stale, metrics: metrics, baby: store.ref, calendar: store.calendar, plan: store.plan)
                .dynamicTypeSize(...Theme.ringTypeLimit)
                .position(x: metrics.layout.center.x, y: metrics.layout.center.y)
            // on top: the feeds' (and later the sleeps') tap areas, only where they are
            DayRingHitLayer(targets: ring.targets(layout: metrics.layout, calendar: store.calendar), layout: metrics.layout) { ringAnchor = RingPopover.anchor(center: $0.center); openRing($0.action) }
        }
        .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ringBoxFrame = $0 }
        .popover(item: Binding(get: { ringSheet.flatMap { asPopover($0) ? $0 : nil } }, set: { ringSheet = $0 }),
                 attachmentAnchor: .rect(.rect(ringAnchor)), arrowEdge: ringSheet.flatMap(placement)?.arrowEdge ?? .top) { s in
            Group {
                // the lists and cards that stay popovers on the iPhone too: a group's entries, a predicted feed
                if RingPopover.presentsAsPopover(s, mode: .compact) {
                    // a group's list stays a popover at the marker even on the iPhone (Liquid Glass), sized to its rows
                    // on the iPhone the system's glass; on the iPad the darker backing of its larger popovers
                    if RingPopover.usesPopover(mode) {
                        ringSheetContent(s).presentationCompactAdaptation(.popover).presentationBackground(PadPopover.background)
                    } else {
                        ringSheetContent(s).presentationCompactAdaptation(.popover)
                    }
                } else {
                    // the iPad's sizes: an editor 440 wide, a card 480, the nap and the group their own; as tall as the content
                    ringSheetContent(s).frame(width: Self.popoverWidth(s)).frame(minHeight: Self.popoverMinHeight(s)).presentationCompactAdaptation(.sheet)
                        // a dark glass, as in the mock: the ring's big centre text must not show through the rows
                        .presentationBackground(PadPopover.background)
                }
            }
                // a popover has no onDismiss: what was to follow it (another sheet, Chat) runs once its content is gone
                .onDisappear { let next = afterRingSheet; afterRingSheet = nil; next?() }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("dayRing").accessibilityValue(h.isNight ? "night" : "day")
    }

    /// The zone bar, the one thing to read or answer, the buttons and the running feed. `keptBar`: the hidden bar's room, under the status
    /// box and above the buttons (the status box moves up under the ring; the ring and the buttons stay where they are).
    @ViewBuilder private func statusBlock(_ h: HomeModel, now: Date, stale: Bool, narrow: Bool, withZoneBar: Bool = true, keptBar: ZoneBarModel? = nil,
                                          withStatus: Bool = true) -> some View {
        if withZoneBar { zoneBar(h, now: now, stale: stale) }
        if withStatus {
            pinnedStatus(h, now: now)
            offlineLine
        }
        if let kept = keptBar {
            // the bar, invisible: exactly its room, and measured as it would be
            ZoneBarView(bar: kept, now: now, calendar: store.calendar, night: h.isNight)
                .hidden().accessibilityHidden(true).accessibilityIdentifier("zoneBarRoom")
        }
        buttons(h)
        if let f = store.feed { RunningFeedBar(store: store, feed: f, narrow: narrow, open: openFeed) }
    }

    /// The zone bar, only within the hour of its event (as the ring's centre counts down); hidden, the ring gets its room (HomeFit).
    private func visibleZoneBar(_ h: HomeModel, now: Date, stale: Bool) -> ZoneBarModel? {
        RingCentre.showsZoneBar(home: h, plan: store.plan, now: now) ? h.zoneBar(now: now, approximate: stale) : nil
    }

    @ViewBuilder private func zoneBar(_ h: HomeModel, now: Date, stale: Bool, showsTimeLeft: Bool = true) -> some View {
        if let bar = visibleZoneBar(h, now: now, stale: stale) {
            ZoneBarView(bar: bar, now: now, calendar: store.calendar, night: h.isNight, showsTimeLeft: showsTimeLeft)
        }
    }

    /// The iPhone structure (also the iPad's portrait, in a column at most 680 points wide): the ring scrolls with its cards, the status and
    /// the buttons are pinned under it.
    private func phoneLayout(_ h: HomeModel, now: Date, stale: Bool, width: Double, height: Double, container: Double? = nil) -> some View {
        // on the iPad (portrait) the status and the buttons follow the ring directly; on the iPhone they are pinned under the scroll
        let pinned = mode == .compact
        // At the accessibility sizes the status box is as tall as the screen: it scrolls under the ring and only the buttons stay pinned
        let statusScrolls = pinned && Theme.stacksRows(dynamicTypeSize)
        // the part under the ring is about 330 points; the top bar and the fade take another 60
        let side = RingMetrics.side(mode: mode, columnWidth: width, availableHeight: height - (pinned ? 390 : 400))
        // the ring keeps its size unless a tall pinned section (a two-line banner) would hide its anchor times; then it shrinks a little,
        // and on a short phone the zone bar scrolls under it (HomeFit)
        // the bar shows only within the hour; its room is kept either way, so the ring never jumps
        let window = h.zoneBar(now: now, approximate: stale)
        let hasBar = visibleZoneBar(h, now: now, stale: stale) != nil
        let fit = HomeFit.fit(widthSide: RingMetrics(width: width).side, pageHeight: height,
                              zoneBarHeight: HomeFit.zoneBarHeight(hasWindow: window != nil, measured: zoneBarHeight), restHeight: pinnedRestHeight)
        let metrics = pinned ? RingMetrics(side: fit.side) : RingMetrics(side: side)
        let barPinned = !pinned || fit.zoneBarPinned
        let keptBar = pinned && barPinned && !hasBar && !statusScrolls ? window : nil
        let ringPage = VStack(spacing: 0) {
            // The page scrolls: the ring keeps one size whatever shows under it.
            ScrollView {
                VStack(spacing: 12) {
                    ringBlock(h, now: now, stale: stale, metrics: metrics)
                        // shown once the pinned section is measured, and resized without animation: no visible jump in size
                        .opacity(!pinned || fit.measured ? 1 : 0)
                        .animation(nil, value: metrics.side)
                    // below the fold: it comes into view when the page is scrolled, never half-faded above the banner
                    if !barPinned { zoneBar(h, now: now, stale: stale, showsTimeLeft: false).padding(.top, HomeFit.belowFoldGap) }
                    if !pinned { statusBlock(h, now: now, stale: stale, narrow: false) }
                    if statusScrolls { pronounCard(compact: false); pinnedStatus(h, now: now); offlineLine }
                    scrollingCards(h, now: now, stale: stale, withPronounCard: !pinned)
                }
                .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, Self.fade)   // the header is pinned above: the ring starts right under it
            }
            .scrollIndicators(.hidden)
            .mask(fadeMask)
            .accessibilityIdentifier("homeScroll")
            // Pinned above the tab bar: the one thing to read or answer, the buttons, the running feed.
            if pinned {
                VStack(spacing: 12) {
                    if barPinned { zoneBar(h, now: now, stale: stale) }
                    VStack(spacing: 12) {
                        // the one-time pronoun question is pinned with the status, never below the fold under the ring
                        if !statusScrolls { pronounCard(compact: RingMetrics.isNarrow(width: width)) }
                        statusBlock(h, now: now, stale: stale, narrow: RingMetrics.isNarrow(width: width), withZoneBar: false, keptBar: keptBar, withStatus: !statusScrolls)
                    }
                    .padding(.bottom, 6)
                    .onGeometryChange(for: Double.self) { Double($0.size.height) } action: {
                        pinnedRestHeight = HomeFit.restHeight(measured: $0, keptBarRoom: keptBar == nil ? 0 : zoneBarHeight)
                    }
                }
                // the one place the bar's height is measured: the full bar as pinned, hidden and taking no room, whether the bar shows, is
                // kept as room, or scrolls under the ring (shorter there); two measurers that disagreed set the layout cycling
                .background(alignment: .top) {
                    if let w = window {
                        ZoneBarView(bar: w, now: now, calendar: store.calendar, night: h.isNight)
                            .fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true)
                            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { zoneBarHeight = $0 }
                    }
                }
                .padding(.horizontal, 20)
                // the bar comes and goes (on the hour before its event) with a short ease: the status box slides between the two places
                .animation(.easeInOut(duration: 0.25), value: hasBar)
                // the toast sits above the buttons, so they do not move under the thumb
                .overlay(alignment: .top) { babyToastLayer.alignmentGuide(.top) { d in d[.bottom] + 8 } }
            }
        }
        let columnWidth: CGFloat? = pinned ? nil : CGFloat(width)
        let outerWidth: CGFloat? = pinned ? nil : CGFloat(container ?? width)
        // The header is pinned above both pages; the ring page and the day's feed sit side by side (swipe left), the dots above the bar.
        return VStack(spacing: 0) {
            topBar.padding(.horizontal, 20).frame(width: columnWidth)
            // the pages span the whole width (a swipe works beside the column too); their content is the column
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ringPage.frame(width: columnWidth).containerRelativeFrame(.horizontal).id(HomePages.ring)
                    feedPage.frame(width: columnWidth).containerRelativeFrame(.horizontal).id(HomePages.feed)
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging).scrollIndicators(.hidden)
            .scrollPosition(id: $homePage)
            HomePageDots(page: homePage).frame(height: Self.dotsHeight)
        }
        .frame(width: outerWidth)
        // iPad portrait: the buttons scroll with the ring, so the toast floats at the foot of the column
        .overlay(alignment: .bottom) { if !pinned { babyToastLayer.padding(.bottom, 16 + Self.dotsHeight).frame(width: columnWidth) } }
    }

    /// The strip the page dots sit in, above the tab bar.
    static let dotsHeight: CGFloat = 14
    @State private var homePage: Int? = HomePages.ring

    /// Page 2: the day's feed, newest first, in the same column.
    private var feedPage: some View {
        ScrollView {
            TodayTimelineView(store: store, open: openTimeline).padding(.horizontal, 20).padding(.vertical, Self.fade)
        }
        .scrollIndicators(.hidden).accessibilityIdentifier("feedScroll")
    }

    /// "Now showing Mia" with Undo, for 5 seconds after a switch.
    private var babyToastLayer: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let t = babyToast, t.visible(at: store.now) {
                BabyToastView(toast: t, store: store) { t.undo(store); withAnimation { babyToast = nil } }
                    .padding(.horizontal, 20)
            }
        }
    }

    /// The wide landscape layout: the ring and the zone bar on the left, as large as the height allows (at most 620); on the right, in a
    /// column, the status, the buttons and the cards.
    private func wideLayout(_ h: HomeModel, now: Date, stale: Bool, size: CGSize) -> some View {
        let side = LayoutMode.sideColumnWidth
        let leftWidth = size.width - side - 3 * 28
        let metrics = RingMetrics(side: RingMetrics.side(mode: .wide, columnWidth: leftWidth, availableHeight: size.height - 190))
        return HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 14) {
                // the baby's name chip, top left of the Home column, as on the iPhone
                topBar
                Spacer(minLength: 0)
                ringBlock(h, now: now, stale: stale, metrics: metrics)
                if let bar = visibleZoneBar(h, now: now, stale: stale) {
                    ZoneBarView(bar: bar, now: now, calendar: store.calendar, night: h.isNight).frame(width: metrics.side)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 12) {
                // the status and the buttons at the top, the cards (and later the day's timeline) under them
                statusBlock(h, now: now, stale: stale, narrow: false, withZoneBar: false)
                ScrollView {
                    VStack(spacing: 12) {
                        scrollingCards(h, now: now, stale: stale)
                        TodayTimelineView(store: store, open: openTimeline)
                    }
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("homeScroll")
            }
            .frame(width: side)
            .padding(.vertical, 14)
            // the toast at the foot of the status column, clear of the ring and the zone bar
            .overlay(alignment: .bottom) { babyToastLayer.padding(.horizontal, -20).padding(.bottom, 14) }
        }
        .padding(.horizontal, 28).padding(.top, 14)
    }

    /// The baby's name chip: pinned at the top of every page, top left (no heading).
    private var topBar: some View {
        HStack {
            BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openSettings)
            Spacer()
        }
        .frame(minHeight: 40)
    }

    /// Once, for an account that has a baby but no pronoun yet.
    /// The one-time pronoun question. `compact`, on a narrow phone (an SE): one row, "Which fits?" beside the chips and the close button, so
    /// the pinned section leaves the ring its anchor times; VoiceOver reads the whole question either way.
    @ViewBuilder private func pronounCard(compact: Bool = false) -> some View {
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

    @ViewBuilder private func scrollingCards(_ h: HomeModel, now: Date, stale: Bool, withPronounCard: Bool = true) -> some View {
        if withPronounCard { pronounCard() }
        if let d = store.doctorNotice {
            DoctorLine(text: d.text) { store.dismissDoctorNotice() }
        }
        if let note = store.planNote {
            Label(note, systemImage: "flag.fill").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("planNote")
        }
        if let notice = store.babyNotice {
            // the baby on screen was removed on another phone
            Button { store.babyNotice = nil } label: {
                Label(notice, systemImage: "info.circle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).accessibilityIdentifier("babyNotice").accessibilityHint("Dismiss")
        }
        if let err = store.lastError {
            Button { store.lastError = nil } label: {
                Label(err, systemImage: "exclamationmark.triangle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).accessibilityIdentifier("lastError").accessibilityHint("Dismiss")
        }
    }

    /// The one most urgent thing, kept above the buttons: a decision, else a question, else the plan's status line.
    /// One quiet line under the status while offline (or the pulls keep failing): no icon, no button. The planning light goes on as it is.
    @ViewBuilder private var offlineLine: some View {
        if store.offlineLineShown {
            Text(OfflineLine.text).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                .accessibilityIdentifier("offlineLine")
        }
    }

    @ViewBuilder private func pinnedStatus(_ h: HomeModel, now: Date) -> some View {
        if let d = store.visibleDecision(store.decision, now: now) {
            DecisionBanner(decision: d, locked: store.sleepControlsLocked(now: store.now, tick: store.lockTick)) { if let follow = store.choose($0) { openDecision(follow) } }
        } else if let q = store.question, q.expiresAt > now {
            // A new question (or a retry after a failed send) starts with no answers picked.
            QuestionCard(question: q, now: now) { answers in Task { await store.answer(q, answers: answers) } }
                .id("\(q.id)-\(store.answerAttempt)")
        } else if let line = h.headlineLine(now: now, calendar: store.calendar, baby: store.ref, plan: store.plan, feeds: store.feedPredictions)
                    ?? store.visibleStatusLine.map(HomeModel.HeadlineLine.init) {
            let headline = line.text
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text).accessibilityLabel(line.spoken).accessibilityIdentifier("headline")
                // the planner's own line, when it says more than the headline
                if let line = store.visibleStatusLine, line != headline {
                    Text(line).font(Theme.ui(14)).foregroundStyle(Theme.textDim).accessibilityIdentifier("statusCard")
                }
                nightLine(h, now: now).padding(.top, 6)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.statusCard))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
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

    @ViewBuilder private func buttons(_ h: HomeModel) -> some View {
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

    /// "Diaper saved · Undo", for a few seconds.
    @ViewBuilder private func savedLine(now: Date) -> some View {
        if let saved = store.visibleSaved(now: now) {
            HStack {
                Text(saved.text).font(Theme.ui(15, weight: .medium)).accessibilityIdentifier("savedLine")
                Spacer()
                if saved.canUndo {
                    Button("Undo") { store.undoLastSaved() }.font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender).accessibilityIdentifier("undo")
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .background(Capsule().fill(Theme.cardHi)).overlay(Capsule().stroke(Theme.line)).padding(.horizontal, 8).padding(.top, 36)
            .transition(.move(edge: .top).combined(with: .opacity))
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
    var body: some View {
        NavigationStack {
            List(rows) { r in
                HStack { Text(label(r)); Spacer(); Text("~" + Fmt.clock(r.gradient?.idealDown ?? r.likely)).foregroundStyle(Theme.textDim) }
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

struct DecisionBanner: View {
    let decision: DecisionDTO
    /// Off while the plan for a sleep change is on its way.
    var locked = false
    var onChoose: (DecisionAction) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // never cut short: the pinned section grows and the ring makes room (HomeFit)
            Text(decision.text).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(decision.actions) { a in
                    Button { Haptics.ok(); onChoose(a) } label: {
                        // the choices are fills on the glass, not glass on glass
                        Text(a.label).font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(GlassStyle.choiceFill.opacity(GlassStyle.choiceFillOpacity)))
                    }.buttonStyle(.plain).disabled(locked).opacity(locked ? 0.5 : 1).accessibilityIdentifier("decision.\(a.choice)")
                }
            }
        }
        .padding(14)
        .glassEffect(.regular.tint(GlassStyle.bannerTint), in: .rect(cornerRadius: GlassStyle.bannerCornerRadius))
        .accessibilityElement(children: .contain).accessibilityIdentifier("decisionBanner")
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
            HStack {
                Text("Lull asks").font(Theme.ui(12, weight: .semibold)).textCase(.uppercase)
                Spacer()
                Text("goes away in \(max(1, Int(ceil(left / 60)))) min").font(Theme.ui(12))
            }.foregroundStyle(.white.opacity(0.85))
            if index < question.items.count {
                let item = question.items[index]
                Text(item.text).font(Theme.ui(17, weight: .semibold)).foregroundStyle(.white)
                HStack(spacing: 8) {
                    ForEach(item.options, id: \.self) { o in
                        Button { answer(option: o) } label: {
                            Text(o).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.lavenderSolid)
                                .padding(.horizontal, 12).frame(minHeight: 40).background(Capsule().fill(.white))
                        }.accessibilityIdentifier("question.option.\(o)")
                    }
                    Spacer(minLength: 0)
                    Button("Skip") { answer(option: nil) }.font(Theme.ui(13)).foregroundStyle(.white.opacity(0.8)).accessibilityIdentifier("question.skip")
                }
            }
        }
        .padding(14).background(RoundedRectangle(cornerRadius: 18).fill(Theme.lavenderSolid))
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

/// The last popup placement worked out, by popup, target and window: measuring a popup's content is not repeated on every render.
final class PopupPlacements {
    private var key: String?
    private var value: RingPopover.Placement?
    func cached(_ k: String) -> RingPopover.Placement?? { k == key ? .some(value) : nil }
    func store(_ k: String, _ v: RingPopover.Placement?) { key = k; value = v }
}
