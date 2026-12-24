import SwiftUI
import UIKit

/// The + sheet (the tiles: Feed, Sleep, Diaper, last used first) and the entries behind them. The big Feeding button opens the
/// Feed entry directly, on the kind used last. Nothing is logged until a side is tapped or Save is pressed (a diaper saves on its tap).
struct LogSheet: View {
    @Bindable var store: AppStore
    enum Route: Hashable { case tiles, feed, sleep, diaper }
    let startRoute: Route
    @Environment(\.dismiss) private var dismiss
    @State private var route: Route
    /// The tiles sit in a half sheet (glass, inset); an entry (feed, sleep, diaper) opens at the large height.
    @State private var detent: PresentationDetent
    /// When the entries start: now, or a day History picked ("Add an entry for 4 December"), at the time it is now.
    let at: Date?
    /// Opened from a predicted feed's Log it: the Feeding card prefilled with it.
    let prefill: FeedPrefill?
    /// The first open of the Feed entry from the + tile: on the kind used last. From Feeding: on Breast.

    init(store: AppStore, startRoute: Route = .tiles, at: Date? = nil, prefill: FeedPrefill? = nil) {
        self.store = store; self.startRoute = startRoute; self.at = at; self.prefill = prefill
        _route = State(initialValue: startRoute)
        _detent = State(initialValue: startRoute == .tiles ? .medium : .large)
        _bottomInset = State(initialValue: Self.windowBottomInset)
    }

    var body: some View {
        Group {
            if route == .feed {
                // Feeding is the shared card (as Asleep, Awake and Stirring): no navigation bar
                FeedEntry(store: store, close: { dismiss() }, at: at, back: startRoute == .tiles ? { route = .tiles } : nil, prefill: prefill)
            } else if route == .sleep {
                SleepEntry(store: store, close: { dismiss() }, at: at, back: startRoute == .tiles ? { route = .tiles } : nil)
            } else if route == .tiles {
                menu
            } else {
                entries
            }
        }
        .onChange(of: route) { oldRoute, newRoute in
            detent = newRoute == .tiles ? .medium : .large
            if oldRoute == .tiles || newRoute == .tiles {
                var cleared = windowMetrics
                cleared.presentedSheetTopY = nil
                cleared.presentedSheetHeight = nil
                windowMetrics = cleared
                fullWidthLatch.reset()
                if newRoute == .tiles {
                    refreshFullWidthAllowance(metrics: cleared)
                }
            }
        }
    }

    private var entries: some View {
        entriesStack.presentationDetents([.medium, .large], selection: $detent)
    }

    private var entriesStack: some View {
        NavigationStack {
            Group {
                switch route {
                case .tiles: EmptyView()   // the panel is its own sheet (`menu`)
                case .feed: EmptyView()
                case .sleep: EmptyView()   // the shared card (`body`)
                case .diaper: DiaperEntry(store: store, close: { dismiss() }, at: at)
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if route != .tiles && startRoute == .tiles {
                        Button { route = .tiles } label: { Image(systemName: "chevron.left") }.accessibilityIdentifier("logBack").accessibilityLabel("Back")
                    } else {
                        Button("Cancel") { dismiss() }.accessibilityIdentifier("logCancel")
                    }
                }
            }
        }
    }

    private var title: String {
        switch route { case .tiles: "Log"; case .feed: "Feed"; case .sleep: "Sleep"; case .diaper: "Diaper" }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var menuWidth: CGFloat = 0
    @State private var menuHeight: CGFloat = 0
    @State private var bottomInset: CGFloat = 0
    @State private var sideSafeArea: CGFloat = 0
    @State private var windowMetrics = SheetWindowMetrics()
    @State private var fullWidthLatch = LogMenuLayout.FullWidthLatch()
    @State private var allowsFullWidth = false

    private func refreshFullWidthAllowance(
        measuredHeight: CGFloat? = nil,
        bottom: CGFloat? = nil,
        side: CGFloat? = nil,
        metrics: SheetWindowMetrics? = nil,
        typeSize: DynamicTypeSize? = nil
    ) {
        let height = measuredHeight ?? menuHeight
        let bottomValue = bottom ?? bottomInset
        let sideValue = side ?? sideSafeArea
        let currentMetrics = metrics ?? windowMetrics
        let currentTypeSize = typeSize ?? dynamicTypeSize
        let fittedSheetHeight = height > 0 ? SheetFit.height(content: height, bottomInset: bottomValue) : 0
        let topY = LogMenuLayout.resolvedSheetTopY(
            measuredSheetTopY: currentMetrics.presentedSheetTopY,
            presentedSheetHeight: currentMetrics.presentedSheetHeight,
            windowHeight: currentMetrics.windowHeight,
            fittedSheetHeight: fittedSheetHeight
        )
        let next = fullWidthLatch.update(
            dynamicTypeSize: currentTypeSize,
            windowHeight: currentMetrics.windowHeight,
            sideSafeArea: sideValue,
            sheetTopY: topY
        )
        if next != allowsFullWidth { allowsFullWidth = next }
    }

    /// The + panel: three tiles in a compact glass sheet with a drag handle, no title and no Cancel (a swipe down or a tap outside closes
    /// it), as tall as the tiles plus the bottom safe area (SheetFit, as the cards).
    private var menu: some View {
        let renderedUsesRows = LogTiles.usesRows(dynamicTypeSize, width: menuWidth)
        return LogTilesPanel(store: store, externalWidth: menuWidth) { open($0) }
            .padding(.top, LogMenuLayout.topPadding).padding(.horizontal, LogMenuLayout.horizontalPadding).padding(.bottom, LogMenuLayout.bottomPadding)
            .fixedSize(horizontal: false, vertical: true)
            // settled values only: a fitted sheet and its own measurement must not feed each other
            .onGeometryChange(for: CGSize.self) { CGSize(width: $0.size.width.rounded(), height: $0.size.height.rounded()) } action: { size in
                let panelWidth = LogMenuLayout.panelWidth(containerWidth: size.width)
                if panelWidth > 0 && abs(panelWidth - menuWidth) >= 1 { menuWidth = panelWidth }
                var nextHeight = menuHeight
                if let next = LogMenuLayout.acceptedHeight(current: menuHeight, measuredHeight: size.height, panelWidth: panelWidth,
                                                           renderedUsesRows: renderedUsesRows, dynamicTypeSize: dynamicTypeSize) {
                    menuHeight = next
                    nextHeight = next
                }
                refreshFullWidthAllowance(measuredHeight: nextHeight)
            }
            .frame(maxWidth: .infinity)
            // LUL-166 Option A: on folded Duo, expand across the horizontal safe area only when the compact menu clears the
            // permanent vertical-bar `<` back control (y >= 230); fall back cleanly to native horizontal safe area otherwise.
            .ignoresSafeArea(.container, edges: allowsFullWidth ? .horizontal : [])
            .onGeometryChange(for: CGFloat.self) { max($0.safeAreaInsets.leading, $0.safeAreaInsets.trailing).rounded() } action: { inset in
                if abs(inset - sideSafeArea) >= 1 {
                    sideSafeArea = inset
                    refreshFullWidthAllowance(side: inset)
                }
            }
            .background {
                SheetWindowMetricsReader { metrics in
                    if metrics != windowMetrics {
                        windowMetrics = metrics
                        refreshFullWidthAllowance(metrics: metrics)
                    }
                }
                .allowsHitTesting(false)
            }
            .onChange(of: dynamicTypeSize) { _, next in refreshFullWidthAllowance(typeSize: next) }
            // the window's home indicator inset (not the sheet's: a clamped sheet's own inset grows with it, seen at 147 pt on the Duo)
            .onAppear {
                let inset = Self.windowBottomInset
                bottomInset = inset
                refreshFullWidthAllowance(bottom: inset)
            }
            .presentationDragIndicator(.visible)
            .presentationDetents(menuHeight > 0 ? [.height(SheetFit.height(content: menuHeight, bottomInset: bottomInset))] : [.medium])
            .accessibilityElement(children: .contain).accessibilityIdentifier("logMenu")
    }

    static var windowBottomInset: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.bottom ?? 0
    }

    private func open(_ t: LogPrefs.Tile) {
        switch t {
        case .feed: route = .feed
        case .sleep: route = .sleep
        case .diaper: route = .diaper
        }
    }
}

private struct SheetWindowMetrics: Equatable, Sendable {
    var windowHeight: CGFloat = 0
    /// Real top Y of the presented sheet surface (`presentationController?.presentedView ?? vc.view`) in its window, else `nil`.
    var presentedSheetTopY: CGFloat? = nil
    /// Real height of the presented sheet surface in its window, else `nil`.
    var presentedSheetHeight: CGFloat? = nil
}

private struct SheetWindowMetricsReader: UIViewRepresentable {
    var onChange: @MainActor (SheetWindowMetrics) -> Void

    final class Probe: UIView {
        var onChange: (@MainActor (SheetWindowMetrics) -> Void)?
        private var last: SheetWindowMetrics?
        private var observedViewIDs: [ObjectIdentifier] = []
        private nonisolated(unsafe) var observations: [NSKeyValueObservation] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        deinit {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
        }

        private func owningViewController() -> UIViewController? {
            var firstVC: UIViewController?
            var responder: UIResponder? = next
            while let current = responder {
                if let vc = current as? UIViewController {
                    if vc.presentingViewController != nil { return vc }
                    if firstVC == nil { firstVC = vc }
                }
                responder = current.next
            }
            return firstVC
        }

        private func clearObservers() {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            observedViewIDs.removeAll()
        }

        private func attachObserversIfNeeded(sheetView: UIView, containerView: UIView?) {
            var targets: [UIView] = [sheetView]
            if let containerView, containerView !== sheetView {
                targets.append(containerView)
            }
            let targetIDs = targets.map(ObjectIdentifier.init)
            guard targetIDs != observedViewIDs else { return }
            clearObservers()
            observedViewIDs = targetIDs
            for view in targets {
                observations.append(view.observe(\.frame, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.report() }
                })
                observations.append(view.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.report() }
                })
                observations.append(view.observe(\.center, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.report() }
                })
            }
        }

        func report() {
            guard let window else { return }
            let winHeight = window.bounds.height.rounded()
            guard winHeight > 0 else { return }
            let vc = owningViewController()
            let isPresentedSheet = vc?.presentingViewController != nil
            let topY: CGFloat?
            let sheetHeight: CGFloat?
            if isPresentedSheet, let vc, let sheetView = vc.presentationController?.presentedView ?? vc.view {
                attachObserversIfNeeded(sheetView: sheetView, containerView: vc.view)
                let y = sheetView.convert(CGPoint.zero, to: window).y.rounded()
                let h = sheetView.bounds.height.rounded()
                topY = (y > 0 && y < winHeight) ? y : nil
                sheetHeight = h > 0 ? h : nil
            } else {
                clearObservers()
                topY = nil
                sheetHeight = nil
            }
            let next = SheetWindowMetrics(windowHeight: winHeight, presentedSheetTopY: topY, presentedSheetHeight: sheetHeight)
            guard next != last else { return }
            last = next
            let callback = onChange
            Task { @MainActor in callback?(next) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                clearObservers()
            } else {
                report()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
        probe.report()
    }
}

// MARK: Pieces

struct SegmentRow: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String
    var idPrefix: String
    /// The card's colour for the picked one: lavender for sleep, mint for feeds.
    var accent: Color = Theme.lavender
    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.id) { o in
                Button { selection = o.id } label: {
                    Text(o.title).font(Theme.ui(16, weight: .medium)).frame(maxWidth: .infinity, minHeight: 48)
                        .glassButton(selection == o.id ? .selected(accent) : .plain, in: Capsule())
                        .foregroundStyle(Theme.text)
                }.buttonStyle(.plain).accessibilityIdentifier("\(idPrefix).\(o.id)")
            }
        }.glassGroup(8)
    }
}

struct BigAction: View {
    let title: String
    var tint: Color = Theme.lavender
    var filled = true
    let id: String
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(title) }
            .buttonStyle(BigButtonStyle(tint: tint, filled: filled)).disabled(!enabled).accessibilityIdentifier(id)
    }
}

// MARK: Feed

struct FeedEntry: View {
    @Bindable var store: AppStore
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var kind: LogPrefs.FeedKind
    @State private var past = false
    @State private var start: Date
    @State private var end: Date
    @State private var pastSide = "left"
    @State private var amount: BottleAmountState
    @State private var amountInnerWidth: CGFloat = 0
    @State private var milk: String
    @State private var note = ""
    /// A running feed that ended before now: when ("It ended earlier").
    @State private var endedEarlier = false
    @State private var ended = Date()

    /// Opened from the + Log menu: the card has a way back to it.
    let back: (() -> Void)?
    /// Opened from a predicted feed's Log it: its kind, amount, milk and time; what the card logs is recorded as that prediction.
    let prefill: FeedPrefill?

    static func initialSelection(feedRunning: Bool, prefill: FeedPrefill?, prefs: LogPrefs, feedingTypes: [String]) -> (kind: LogPrefs.FeedKind, milk: String) {
        let kind = feedRunning ? .breast : (prefill?.kind ?? LogPrefs.openingKind(feedRunning: false, last: prefs.feedKind, feedingTypes: feedingTypes))
        let milk = prefill?.milk ?? LogPrefs.openingMilk(last: prefs.savedLastMilk, feedingTypes: feedingTypes)
        return (kind, milk)
    }

    init(store: AppStore, close: @escaping () -> Void, at: Date? = nil, back: (() -> Void)? = nil, prefill: FeedPrefill? = nil) {
        self.store = store; self.close = close; self.back = back; self.prefill = prefill
        let initial = Self.initialSelection(feedRunning: store.feed != nil, prefill: prefill, prefs: store.prefs, feedingTypes: store.baby?.feedingTypes ?? [])
        _kind = State(initialValue: initial.kind)
        // on an earlier day a timer cannot run: the past feed's form, 15 minutes long; a prediction's bottle at its log time
        let begin = min(prefill?.start ?? at ?? store.now, store.now)
        _start = State(initialValue: begin); _end = State(initialValue: min(begin.addingTimeInterval(15 * 60), store.now))
        _past = State(initialValue: prefill == nil && begin < store.now.addingTimeInterval(-60))
        // LUL-34: in ounces the sheet opens on the half-ounce grid (120 ml reads 4 oz, not 4.1)
        let initialMl = store.volumeUnit == .ml ? (prefill?.ml ?? store.prefs.lastMl) : store.volumeUnit.snapped(prefill?.ml ?? store.prefs.lastMl)
        _amount = State(initialValue: BottleAmountState(ml: initialMl))
        _milk = State(initialValue: initial.milk)
    }

    #if DEBUG
    /// Test-only initializer for `LayoutHarness` bottle sheet geometry checks (LUL-173).
    init(store: AppStore, close: @escaping () -> Void, debugBottleMl: Int, debugOffered: Int? = nil, debugUnfinished: Bool = false, debugMilk: String = "breast milk", at: Date? = nil, back: (() -> Void)? = nil, prefill: FeedPrefill? = nil) {
        self.store = store; self.close = close; self.back = back; self.prefill = prefill
        let begin = min(prefill?.start ?? at ?? store.now, store.now)
        _kind = State(initialValue: .bottle)
        _start = State(initialValue: begin); _end = State(initialValue: min(begin.addingTimeInterval(15 * 60), store.now))
        _past = State(initialValue: false)
        _amount = State(initialValue: BottleAmountState(ml: debugBottleMl, offered: debugOffered, unfinished: debugUnfinished))
        _milk = State(initialValue: debugMilk)
    }
    #endif

    /// What this card logged is the prediction it was opened from (its ghost goes; Undo brings it back).
    private func logged(_ e: EventDTO) { store.notePredictionLogged(prefill, event: e) }

    var body: some View {
        let running = kind == .breast ? store.feed : nil
        ActionCard(kind: "feed", eyebrow: ActionCard<EmptyView>.eyebrow("Feeding", running?.startedAt ?? start, calendar: store.calendar),
                   title: title(running: running != nil),
                   actionTitle: action.title, actionTint: action.tint, actionID: action.id, actionEnabled: action.enabled,
                   back: running == nil ? back : nil,
                   onAction: action.run) {
            VStack(spacing: 18) {
                if running == nil {
                    Picker("", selection: $kind) {
                        Text("Breast").tag(LogPrefs.FeedKind.breast); Text("Bottle").tag(LogPrefs.FeedKind.bottle)
                    }.pickerStyle(.segmented).accessibilityIdentifier("feedKind")
                }
                if kind == .breast { breast } else { bottle }
            }
        }
    }

    private func title(running: Bool) -> String {
        if kind == .bottle { return "Bottle" }
        if running { return "Feeding now" }
        return past ? "A past feed" : "Breast feed"
    }

    /// The pinned main action, for the form on show: Log feed (a bottle, a past feed), Start (the timer, on the suggested side) or Done
    /// (the running feed). The ids are the ones each had before.
    private var action: (title: String, tint: Color, id: String, enabled: Bool, run: () -> Void) {
        if kind == .bottle {
            return ("Log bottle · \(store.volumeUnit.format(amount.ml))", Theme.mint, "bottle.save", true, {
                // a prediction's bottle: offered and taken both, unless it was not finished
                let e = store.logBottle(ml: amount.ml, milk: milk, offered: amount.payloadOffered(hasPrefill: prefill != nil), at: min(start, store.now), note: note)
                logged(e)
                close()
            })
        }
        if store.feed != nil {
            return ("Done", Theme.sand, "feed.done", true, { store.finishFeed(at: endedEarlier ? ended : nil); close() })
        }
        if past {
            return ("Log feed", Theme.mint, "pastSave", end > start, {
                let sides: [JSONValue] = pastSide == "both" ? ["left", "right"] : [.string(pastSide)]
                store.prefs.feedKind = .breast
                var p: [String: JSONValue] = ["sides": .array(sides)]
                if let n = NoteText.clean(note) { p["note"] = .string(n) }
                logged(store.log(EventKind.breast, start: start, end: end, payload: p))
                close()
            })
        }
        let side = prefill?.side ?? store.suggestedSide ?? "left"
        return ("Start \(side)", Theme.mint, "feed.start", true, { logged(store.startFeed(side: side, at: min(start, store.now), note: note)) })
    }

    // MARK: Breast

    @ViewBuilder private var breast: some View {
        if let f = store.feed {
            RunningFeed(store: store, feed: f, endedEarlier: $endedEarlier, ended: $ended)
        } else if past {
            VStack(spacing: 18) {
                GlassSection {
                    TimeSelector(label: "Started", date: $start, now: { store.now }, id: "pastStart", accent: Theme.mint)
                    SectionDivider()
                    TimeSelector(label: "Ended", date: $end, now: { store.now }, earliest: start, id: "pastEnd", accent: Theme.mint)
                }
                GlassSection(title: "Side") {
                    SegmentRow(options: [("left", "Left"), ("right", "Right"), ("both", "Both")], selection: $pastSide, idPrefix: "pastSide", accent: Theme.mint)
                }
                GlassSection(title: "Note", bare: true) { NoteField(text: $note, glass: true) }
                Button("Timer instead") { past = false }.font(Theme.ui(15)).foregroundStyle(Theme.sheetDim).accessibilityIdentifier("feed.timerMode")
            }
        } else {
            VStack(spacing: 18) {
                GlassSection { TimeSelector(label: "Started", date: $start, now: { store.now }, id: "start", accent: Theme.mint) }
                GlassSection(title: "Note", bare: true) { NoteField(text: $note, glass: true) }
                Text("Tap a side to start the timer").font(Theme.ui(15)).foregroundStyle(Theme.sheetDim)
                HStack(spacing: 12) {
                    sideButton("left"); sideButton("right")
                }
                Button("Past feed") { past = true; end = store.now }.font(Theme.ui(15)).foregroundStyle(Theme.lavender).accessibilityIdentifier("feed.past")
            }
        }
    }

    private func sideButton(_ side: String) -> some View {
        let suggested = (prefill?.side ?? store.suggestedSide) == side
        return Button { Haptics.tap(); logged(store.startFeed(side: side, at: min(start, store.now), note: note)) } label: {
            VStack(spacing: 4) {
                Text(side.capitalized)
                if suggested { Text("suggested").font(Theme.ui(12, weight: .semibold)).foregroundStyle(Theme.sun) }
            }
        }
        .buttonStyle(BigButtonStyle(filled: suggested)).accessibilityIdentifier("side.\(side)")
    }

    // MARK: Bottle

    @ViewBuilder private var bottle: some View {
        let stacked = BottleAmountState.usesStackedRows(availableWidth: amountInnerWidth, dynamicTypeSize: dynamicTypeSize)
        let compactMetrics = BottleAmountState.compactMetrics(for: amountInnerWidth)
        VStack(spacing: 18) {
          GlassSection(title: "Amount") {
            SegmentRow(options: [("breast milk", "Breast milk"), ("formula", "Formula")], selection: $milk, idPrefix: "milk", accent: Theme.mint)
                .layoutProbe("bottle.milk")
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
                    if width > 0, abs(width - amountInnerWidth) >= 1 { amountInnerWidth = width }
                }
            if amount.unfinished {
                VStack(spacing: stacked ? 14 : 10) {
                    if stacked {
                        BottleStepper(title: "Offered", text: store.volumeUnit.format(amount.offered), idPrefix: "offered", unit: store.volumeUnit,
                                      canDecrement: amount.canDecrementOffered, canIncrement: amount.canIncrementOffered) {
                            amount.stepOffered(by: $0, unit: store.volumeUnit)
                        }
                        .layoutProbe("bottle.offered")
                        BottleStepper(title: LogText.drank(store.ref), text: store.volumeUnit.format(amount.ml), idPrefix: "ml", unit: store.volumeUnit,
                                      canDecrement: amount.canDecrementDrank, canIncrement: amount.canIncrementDrank) {
                            amount.stepDrank(by: $0, unit: store.volumeUnit)
                        }
                        .layoutProbe("bottle.drank")
                    } else {
                        BottleCompactRow(title: "Offered", text: store.volumeUnit.format(amount.offered), idPrefix: "offered", unit: store.volumeUnit,
                                         metrics: compactMetrics, canDecrement: amount.canDecrementOffered, canIncrement: amount.canIncrementOffered) {
                            amount.stepOffered(by: $0, unit: store.volumeUnit)
                        }
                        .layoutProbe("bottle.offered")
                        BottleCompactRow(title: LogText.drank(store.ref), text: store.volumeUnit.format(amount.ml), idPrefix: "ml", unit: store.volumeUnit,
                                         metrics: compactMetrics, canDecrement: amount.canDecrementDrank, canIncrement: amount.canIncrementDrank) {
                            amount.stepDrank(by: $0, unit: store.volumeUnit)
                        }
                        .layoutProbe("bottle.drank")
                    }
                    if let leftover = amount.leftoverText(unit: store.volumeUnit) {
                        Text(leftover)
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.sheetDim)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.top, -4)
                            .accessibilityIdentifier("bottle.leftover")
                            .layoutProbe("bottle.leftover")
                    }
                }
            } else {
                BottleStepper(title: nil, text: store.volumeUnit.format(amount.ml), idPrefix: "ml", unit: store.volumeUnit,
                              canDecrement: amount.canDecrementDrank, canIncrement: amount.canIncrementDrank) {
                    amount.stepDrank(by: $0, unit: store.volumeUnit)
                }
                .layoutProbe("bottle.drank")
            }
            HStack(spacing: 8) {
                ForEach(BottleAmount.presets(store.volumeUnit), id: \.self) { p in
                    Button { amount.applyPreset(p) } label: {
                        Text(store.volumeUnit == .ml ? "\(p)" : store.volumeUnit.format(p)).frame(maxWidth: .infinity, minHeight: 48)
                            .glassButton(amount.isPresetSelected(p) ? .selected(Theme.mint) : .plain, in: Capsule())
                            .foregroundStyle(Theme.text).font(Theme.ui(17, weight: .semibold))
                            .minimumScaleFactor(0.75).lineLimit(1)
                    }.buttonStyle(.plain).accessibilityIdentifier("ml.\(p)")
                }
            }.glassGroup(8)
                .layoutProbe("bottle.presets")
            SectionDivider()
            Toggle(LogText.didntFinish(store.ref), isOn: Binding(get: { amount.unfinished }, set: { amount.toggleUnfinished(on: $0) }))
                .tint(Theme.mint).font(Theme.ui(17)).foregroundStyle(Theme.text)
                .accessibilityIdentifier("didntFinish")
                .layoutProbe("bottle.didntFinish")
          }
          GlassSection {
            TimeSelector(label: "When", date: $start, now: { store.now }, id: "when", accent: Theme.mint)
          }
          .layoutProbe("bottle.when")
          GlassSection(title: "Note", bare: true) { NoteField(text: $note, glass: true) }
        }
    }
}

/// Width-adaptive compact side-by-side stepper row for Offered / drank inside the Amount card (LUL-173 r3).
/// Standard (`>= 310 pt`, e.g. iPhone 17 Pro `322 pt`): 48 pt glass circles + 32 pt serif readout (`116 pt` width).
/// Narrow (`276..<310 pt`, e.g. Folded Duo `286 pt`, iPhone SE `295 pt`): 44 pt glass circles + 26 pt serif (`96 pt` width).
struct BottleCompactRow: View {
    let title: String
    let text: String
    let idPrefix: String
    var unit: VolumeUnit = .ml
    var metrics: BottleAmountState.CompactMetrics = .standard
    var canDecrement = true
    var canIncrement = true
    var step: (Double) -> Void
    private var fine: Double { unit == .ml ? 5 : 0.5 }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: metrics.outerSpacing) {
                Text(title)
                    .font(Theme.ui(15, weight: .regular))
                    .foregroundStyle(Theme.sheetDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutProbe("\(idPrefix).title")
                Spacer(minLength: 0)
                HStack(spacing: metrics.innerSpacing) {
                    circleButton("minus", -fine, enabled: canDecrement)
                    Text(text)
                        .font(Theme.display(metrics.amountFontSize, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.text)
                        .frame(width: metrics.amountWidth)
                        .minimumScaleFactor(metrics.amountMinScaleFactor)
                        .lineLimit(1)
                        .accessibilityIdentifier("\(idPrefix).value")
                        .layoutProbe("\(idPrefix).value")
                    circleButton("plus", fine, enabled: canIncrement)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            if unit == .oz {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    wide("−1 oz", -1, id: "minus1", label: "Less, 1 fluid ounce", enabled: canDecrement)
                    wide("+1 oz", 1, id: "plus1", label: "More, 1 fluid ounce", enabled: canIncrement)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func circleButton(_ icon: String, _ delta: Double, enabled: Bool) -> some View {
        let hitSize = max(44, metrics.buttonSize)
        return Button { step(delta) } label: {
            Image(systemName: icon)
                .font(.system(size: metrics.iconSize, weight: .bold))
                .frame(width: metrics.buttonSize, height: metrics.buttonSize)
                .glassButton(.plain, in: Circle(), enabled: enabled)
                .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
        .frame(width: hitSize, height: hitSize)
        .fixedSize()
        .contentShape(Rectangle())
        .disabled(!enabled)
        .accessibilityIdentifier("\(idPrefix).\(icon)")
        .accessibilityLabel("\(delta < 0 ? "Less" : "More"), \(unit == .ml ? "5 millilitres" : "half a fluid ounce")")
        .layoutProbe("\(idPrefix).\(icon)")
    }

    private func wide(_ title: String, _ delta: Double, id: String, label: String, enabled: Bool) -> some View {
        Button { step(delta) } label: {
            Text(title).font(Theme.ui(15, weight: .semibold)).frame(minWidth: 88, minHeight: 44)
                .glassButton(.plain, in: Capsule(), enabled: enabled).foregroundStyle(Theme.text)
        }.buttonStyle(.plain).disabled(!enabled).accessibilityIdentifier("\(idPrefix).\(id)").accessibilityLabel(label)
    }
}

/// The bottle's amount: a large readout between − and + buttons. In ml they step by 5; in ounces (LUL-34) they step by half an ounce and a
/// row of ±1 oz sits below. The Log sheet and the editor share it. `step` gets the change in the unit's own terms (±5, or ±0.5 / ±1 oz).
struct BottleStepper: View {
    /// nil under a section heading that already says it
    let title: String?
    let text: String
    let idPrefix: String
    var unit: VolumeUnit = .ml
    var canDecrement = true
    var canIncrement = true
    var step: (Double) -> Void
    private var fine: Double { unit == .ml ? 5 : 0.5 }
    var body: some View {
        VStack(spacing: 8) {
            if let title {
                Text(title).font(Theme.ui(14)).foregroundStyle(Theme.sheetDim)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .layoutProbe("\(idPrefix).title")
            }
            HStack(spacing: 12) {
                button("minus", -fine, id: "minus", enabled: canDecrement)
                Text(text).font(Theme.display(40, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(minWidth: 0, maxWidth: 150).accessibilityIdentifier("\(idPrefix).value")
                    .layoutProbe("\(idPrefix).value")
                    .minimumScaleFactor(0.55).lineLimit(1)
                button("plus", fine, id: "plus", enabled: canIncrement)
            }
            if unit == .oz {
                HStack(spacing: 12) {
                    wide("−1 oz", -1, id: "minus1", label: "Less, 1 fluid ounce", enabled: canDecrement)
                    wide("+1 oz", 1, id: "plus1", label: "More, 1 fluid ounce", enabled: canIncrement)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func button(_ icon: String, _ delta: Double, id: String, enabled: Bool) -> some View {
        Button { step(delta) } label: {
            Image(systemName: icon).font(.system(size: 22, weight: .bold)).frame(width: 64, height: 64)
                .glassButton(.plain, in: Circle(), enabled: enabled).foregroundStyle(Theme.text)
        }.buttonStyle(.plain).disabled(!enabled).accessibilityIdentifier("\(idPrefix).\(icon)")
            .accessibilityLabel("\(delta < 0 ? "Less" : "More"), \(unit == .ml ? "5 millilitres" : "half a fluid ounce")")
            .layoutProbe("\(idPrefix).\(icon)")
    }

    private func wide(_ title: String, _ delta: Double, id: String, label: String, enabled: Bool) -> some View {
        Button { step(delta) } label: {
            Text(title).font(Theme.ui(17, weight: .semibold)).frame(minWidth: 96, minHeight: 44)
                .glassButton(.plain, in: Capsule(), enabled: enabled).foregroundStyle(Theme.text)
        }.buttonStyle(.plain).disabled(!enabled).accessibilityIdentifier("\(idPrefix).\(id)").accessibilityLabel(label)
    }
}

/// The running breast feed: one timer, whichever way it was opened.
struct RunningFeed: View {
    @Bindable var store: AppStore
    let feed: FeedSession
    /// "It ended earlier" and when: the card's Done reads them.
    @Binding var endedEarlier: Bool
    @Binding var ended: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let f = store.feed ?? feed
            VStack(spacing: 18) {
                Text("Started \(TimeSelection(value: f.startedAt, now: store.now).readout)").font(Theme.ui(15)).foregroundStyle(Theme.sheetDim)
                Text(Fmt.timer(f.activeElapsed(now: store.now))).font(Theme.display(64, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                    .accessibilityIdentifier("feed.timer")
                if f.isPaused { Text("Paused").font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.sun).accessibilityIdentifier("feed.paused") }
                HStack(spacing: 12) { sideButton("left", f); sideButton("right", f) }
                Text(f.isPaused ? "Tap the side to go on, or the other side to switch" : "Tap the other side to switch, this side to pause")
                    .font(Theme.ui(13)).foregroundStyle(Theme.sheetDim).multilineTextAlignment(.center)
                if endedEarlier {
                    TimeSelector(label: "It ended", date: $ended, now: { store.now }, earliest: f.startedAt, id: "ended")
                } else {
                    Button("It ended earlier") { ended = store.now; endedEarlier = true }
                        .font(Theme.ui(15)).foregroundStyle(Theme.sheetDim).accessibilityIdentifier("feed.endedEarlier")
                }
            }
        }
    }

    private func sideButton(_ side: String, _ f: FeedSession) -> some View {
        let current = f.currentSide == side
        let secs = f.sideSeconds(now: store.now)[side] ?? 0
        return Button {
            Haptics.tap()
            if current { f.isPaused ? store.resumeFeed() : store.pauseFeed() } else { store.switchFeedSide(to: side) }
        } label: {
            VStack(spacing: 2) {
                Text(side.capitalized)
                if current { Text(f.isPaused ? "paused" : "feeding").font(Theme.ui(12, weight: .semibold)) }
                else if secs >= 60 || f.sides.contains(side) { Text("\(Fmt.duration(secs))").font(Theme.ui(12)).foregroundStyle(Theme.sheetDim) }
            }
        }
        .buttonStyle(BigButtonStyle(filled: current && !f.isPaused)).accessibilityIdentifier("side.\(side)")
    }
}

// MARK: Sleep

struct LocationChips: View {
    @Binding var location: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["crib", "contact", "stroller", "car"], id: \.self) { l in
                    Button { location = l } label: {
                        Text(l.capitalized).font(Theme.ui(15, weight: .medium)).padding(.horizontal, 16).frame(minHeight: 44)
                            .glassButton(location == l ? .selected(Theme.lavender) : .plain, in: Capsule())
                            .foregroundStyle(Theme.text)
                    }.buttonStyle(.plain).accessibilityIdentifier("loc.\(l)")
                }
            }.glassGroup(8)
        }
    }
}

/// A sleep from the + sheet, as the shared card: when it began, and when it ended or "still asleep", in one glass section; where; a
/// check against the sleeps already logged; Log sleep pinned at the bottom (with its length once it has an end).
struct SleepEntry: View {
    @Bindable var store: AppStore
    let close: () -> Void
    /// Opened from the + Log menu: the card's round Back goes to it.
    let back: (() -> Void)?
    @State private var start: Date
    @State private var end: Date
    @State private var still = true
    @State private var location: String

    init(store: AppStore, close: @escaping () -> Void, at: Date? = nil, back: (() -> Void)? = nil) {
        self.store = store; self.close = close; self.back = back
        // on an earlier day the sleep is over: an hour from that time, unless it is still going now
        let begin = min(at ?? store.now, store.now)
        let earlier = begin < store.now.addingTimeInterval(-60)
        _start = State(initialValue: begin); _end = State(initialValue: earlier ? min(begin.addingTimeInterval(3600), store.now) : store.now)
        _still = State(initialValue: !earlier); _location = State(initialValue: store.prefs.lastLocation)
    }

    /// A sleep still going is not an overlap for a new open sleep: that is asked about (LUL-112).
    private var overlap: SleepOverlap.Found? {
        SleepOverlap.find(start: start, end: still ? nil : end, among: store.events,
                          ignoring: still && start >= (store.home.openSleep?.start ?? .distantFuture) ? store.home.openSleep?.id : nil)
    }

    /// "Log sleep", or "Log sleep · 1 h 34 min" once it has an end a minute or more after the start.
    static func actionTitle(start: Date, end: Date?) -> String {
        guard let end, end.timeIntervalSince(start) >= 60 else { return "Log sleep" }
        return "Log sleep · \(Fmt.duration(end.timeIntervalSince(start)))"
    }

    var body: some View {
        ActionCard(kind: "sleep", eyebrow: ActionCard<EmptyView>.eyebrow("Sleep", start, calendar: store.calendar), title: "Sleep",
                   actionTitle: Self.actionTitle(start: start, end: still ? nil : end), actionTint: Theme.lavender, actionID: "sleep.save",
                   actionEnabled: overlap == nil && (still || end >= start), back: back,
                   onAction: {
                       if still, store.home.openSleep != nil {
                           // this sheet closes first (History's + presents it itself), then the root shows the ask
                           if case .dropped = store.startSleep(SleepConfirm(kind: .asleep, start: min(start, store.now), earliest: nil, location: location, sleepID: nil), willAsk: close) { close() }
                           return
                       }
                       store.logSleep(start: min(start, store.now), end: still ? nil : min(end, store.now), location: location)
                       close()
                   }) {
            VStack(spacing: 18) {
                GlassSection {
                    TimeSelector(label: "Fell asleep", date: $start, now: { store.now }, id: "start")
                    SectionDivider()
                    Toggle("Still asleep", isOn: $still).tint(Theme.lavender).font(Theme.ui(17)).foregroundStyle(Theme.text)
                        .accessibilityIdentifier("stillAsleep")
                    if !still {
                        SectionDivider()
                        TimeSelector(label: "Woke up", date: $end, now: { store.now }, earliest: start, id: "end")
                    }
                }
                GlassSection(title: "Where") { LocationChips(location: $location) }
                if let o = overlap {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("This overlaps a sleep you already logged (\(TimeSelection(value: o.event.start, now: store.now).readout)\(o.event.end.map { " to " + TimeSelection(value: $0, now: store.now).readout } ?? ", still asleep")).")
                            .font(Theme.ui(14)).foregroundStyle(Theme.sand)
                        if o.isInside {
                            Text("It lies inside that sleep. Pick other times.").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                        } else if let s = o.fixedStart, s <= store.now {
                            Button("Start when it ended") { start = s }.font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender).accessibilityIdentifier("overlapFix")
                        } else if let e = o.fixedEnd {
                            Button("End when it started") { still = false; end = e }.font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender).accessibilityIdentifier("overlapFix")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).accessibilityIdentifier("overlapWarning")
                }
            }
        }
    }
}

// MARK: Diaper

struct DiaperEntry: View {
    @Bindable var store: AppStore
    let close: () -> Void
    @State private var when: Date
    @State private var note = ""

    init(store: AppStore, close: @escaping () -> Void, at: Date? = nil) {
        self.store = store; self.close = close; _when = State(initialValue: min(at ?? store.now, store.now))
    }

    var body: some View {
        VStack(spacing: 14) {
            TimeSelector(label: "When", date: $when, now: { store.now }, id: "start")
            NoteField(text: $note)
            Text("Tap one to save").font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            HStack(spacing: 10) {
                ForEach([("wet", "Wet"), ("dirty", "Dirty"), ("both", "Both")], id: \.0) { k in
                    Button { Haptics.ok(); store.logDiaper(kind: k.0, at: min(when, store.now), note: note); close() } label: { Text(k.1) }
                        .buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("diaper.\(k.0)")
                }
            }
            Spacer()
        }
        .layoutProbe("diaper.content")
        .padding(20)
    }
}

// MARK: Confirm sheets

/// Asleep: opens set to now. Nothing is logged until the big button.
struct AsleepConfirmSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: SleepConfirm
    @State private var refused: String?

    init(store: AppStore) { self.store = store; _confirm = State(initialValue: .asleep(now: store.now, location: store.prefs.lastLocation, lastWake: store.lastWake)) }

    var body: some View {
        ActionCard(kind: "asleep", eyebrow: ActionCard<EmptyView>.eyebrow("Asleep", confirm.start, calendar: store.calendar),
                   title: SleepCardText.asleepTitle(store.ref),
                   actionTitle: LogText.asleepButton(store.ref), actionID: "confirm.asleep",
                   onAction: {
                       switch store.startSleep(confirm, willAsk: { dismiss() }) {
                       case .started: dismiss()
                       case .ask: break   // the root swaps this sheet for the ask
                       case .dropped: dismiss()   // a double tap: the open sleep stays, and this closes as if it saved
                       case .refused: refused = store.home.openSleep != nil ? LogText.alreadyAsleep(store.ref) : "That time is inside a sleep you already logged."
                       }
                   }) {
            VStack(alignment: .leading, spacing: 16) {
                TimeSelector(label: "Fell asleep", date: $confirm.start, now: { store.now }, earliest: confirm.earliest, id: "start")
                LocationChips(location: $confirm.location)
                if let refused { Text(refused).font(Theme.ui(14)).foregroundStyle(Theme.sand).accessibilityIdentifier("confirm.refused") }
            }
        }
    }
}

/// Awake: ends the open sleep. Nothing is logged until the big button. Built from the sleep as it was when the sheet opened.
struct AwakeConfirmSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: SleepConfirm

    init(store: AppStore, confirm: SleepConfirm) { self.store = store; _confirm = State(initialValue: confirm) }

    var body: some View {
        // at night this is Night waking (it ends the sleep, not the night), or Up for the day late in the night (it ends both)
        let kind = WakeKind.of(store.home, now: store.now)
        ActionCard(kind: "awake", eyebrow: ActionCard<EmptyView>.eyebrow(kind == .awake ? "Awake" : kind.title, confirm.start, calendar: store.calendar),
                   title: kind == .upForTheDay ? UpText.title(store.ref) : SleepCardText.awakeTitle(store.ref),
                   hint: kind == .upForTheDay ? UpText.hint : nil,
                   actionTitle: kind == .awake ? LogText.awakeButton(store.ref) : kind.title, actionTint: Theme.sun, actionID: "confirm.awake",
                   onAction: {
                       if kind == .upForTheDay { store.upForTheDay(at: confirm.start) } else { store.confirm(confirm) }
                       dismiss()
                   }) {
            TimeSelector(label: "Woke up", date: $confirm.start, now: { store.now }, earliest: confirm.earliest, id: "start")
        }
    }
}

/// The sleep cards' titles, pronoun-aware.
enum SleepCardText {
    static func asleepTitle(_ b: BabyRef) -> String { b.pronoun == .they ? "When did they fall asleep?" : "When did \(b.subject) fall asleep?" }
    static func awakeTitle(_ b: BabyRef) -> String { b.pronoun == .they ? "When did they wake up?" : "When did \(b.subject) wake up?" }
}
