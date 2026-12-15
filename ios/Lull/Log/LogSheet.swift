import SwiftUI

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
    }

    var body: some View {
        Group {
            if route == .feed {
                // Feeding is the shared card (as Asleep, Awake and Stirring): no navigation bar
                FeedEntry(store: store, close: { dismiss() }, at: at, back: startRoute == .tiles ? { route = .tiles } : nil, prefill: prefill)
            } else if route == .tiles {
                menu
            } else {
                entries
            }
        }
        .onChange(of: route) { _, r in detent = r == .tiles ? .medium : .large }
    }

    private var entries: some View {
        entriesStack.presentationDetents([.medium, .large], selection: $detent)
    }

    private var entriesStack: some View {
        NavigationStack {
            Group {
                switch route {
                case .tiles: EmptyView()   // the menu is its own card (`menu`)
                case .feed: EmptyView()
                case .sleep: SleepEntry(store: store, close: { dismiss() }, at: at)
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

    @State private var menuHeight: CGFloat = 0
    /// The sheet's side safe area (the folded Duo's status strip is on one side): the same margin on both sides, clear of it.
    @State private var sideInset: CGFloat = 0

    /// The + menu, in the shared cards' look: the drag handle (swiping down or tapping outside closes it, so no Cancel), "Log" centred, the
    /// rows full width with the same margin on both sides, and the sheet as tall as they are.
    private var menu: some View {
        VStack(spacing: 14) {
            Text("Log").font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader).accessibilityIdentifier("logTitle")
            tileRows
        }
        .padding(.top, 22).padding(.horizontal, 20 + sideInset).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        // settled values only: a fitted sheet and its own measurement can feed each other (seen spinning on the 17 Pro)
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { if abs($0 - menuHeight) >= 1 { menuHeight = $0 } }
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .horizontal)
        .background { Color.clear.onGeometryChange(for: CGFloat.self) { max($0.safeAreaInsets.leading, $0.safeAreaInsets.trailing) } action: { sideInset = max(sideInset, $0.rounded()) } }
        .presentationDragIndicator(.visible)
        .presentationDetents(menuHeight > 0 ? [.height(menuHeight)] : [.medium])
        .accessibilityElement(children: .contain).accessibilityIdentifier("logMenu")
    }

    private var title: String {
        switch route { case .tiles: "Log"; case .feed: "Feed"; case .sleep: "Sleep"; case .diaper: "Diaper" }
    }

    private var tileRows: some View {
        VStack(spacing: 14) {
            ForEach(Array(store.prefs.tileOrder.enumerated()), id: \.element) { i, t in
                Button { open(t) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: icon(t)).font(.system(size: i == 0 ? 30 : 24)).frame(width: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(t)).font(Theme.display(i == 0 ? 28 : 22, weight: .medium))
                            if t == .feed, store.feed != nil { Text("Timer running").font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.sun) }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Theme.textDim)
                    }
                    .padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: i == 0 ? 110 : 84)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(i == 0 ? Theme.cardHi : Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line))
                    .foregroundStyle(Theme.text)
                }.accessibilityIdentifier("tile.\(t.rawValue)")
            }
        }
    }

    private func open(_ t: LogPrefs.Tile) {
        switch t {
        case .feed: route = .feed
        case .sleep: route = .sleep
        case .diaper: route = .diaper
        }
    }
    private func icon(_ t: LogPrefs.Tile) -> String {
        switch t { case .feed: "drop.fill"; case .sleep: "moon.zzz.fill"; case .diaper: "checkmark.circle" }
    }
    private func name(_ t: LogPrefs.Tile) -> String {
        switch t { case .feed: "Feed"; case .sleep: "Sleep"; case .diaper: "Diaper" }
    }
}

// MARK: Pieces

struct SegmentRow: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String
    var idPrefix: String
    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.id) { o in
                Button { selection = o.id } label: {
                    Text(o.title).font(Theme.ui(16, weight: .medium)).frame(maxWidth: .infinity, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selection == o.id ? Theme.lavender : Theme.card))
                        .foregroundStyle(selection == o.id ? Theme.bg : Theme.text)
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
                }.buttonStyle(.plain).accessibilityIdentifier("\(idPrefix).\(o.id)")
            }
        }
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
            .buttonStyle(BigButtonStyle(tint: tint, filled: filled)).disabled(!enabled).opacity(enabled ? 1 : 0.5).accessibilityIdentifier(id)
    }
}

// MARK: Feed

struct FeedEntry: View {
    @Bindable var store: AppStore
    let close: () -> Void
    @State private var kind: LogPrefs.FeedKind
    @State private var past = false
    @State private var start: Date
    @State private var end: Date
    @State private var pastSide = "left"
    @State private var ml: Int
    @State private var milk: String
    @State private var unfinished = false
    @State private var offered: Int
    @State private var note = ""
    /// A running feed that ended before now: when ("It ended earlier").
    @State private var endedEarlier = false
    @State private var ended = Date()

    /// Opened from the + Log menu: the card has a way back to it.
    let back: (() -> Void)?
    /// Opened from a predicted feed's Log it: its kind, amount, milk and time; what the card logs is recorded as that prediction.
    let prefill: FeedPrefill?

    init(store: AppStore, close: @escaping () -> Void, at: Date? = nil, back: (() -> Void)? = nil, prefill: FeedPrefill? = nil) {
        self.store = store; self.close = close; self.back = back; self.prefill = prefill
        let running = store.feed != nil
        _kind = State(initialValue: running ? .breast : (prefill?.kind ?? LogPrefs.openingKind(feedRunning: false, last: store.prefs.feedKind)))
        // on an earlier day a timer cannot run: the past feed's form, 15 minutes long; a prediction's bottle at its log time
        let begin = min(prefill?.start ?? at ?? store.now, store.now)
        _start = State(initialValue: begin); _end = State(initialValue: min(begin.addingTimeInterval(15 * 60), store.now))
        _past = State(initialValue: prefill == nil && begin < store.now.addingTimeInterval(-60))
        let ml = prefill?.ml ?? store.prefs.lastMl
        _ml = State(initialValue: ml); _milk = State(initialValue: prefill?.milk ?? store.prefs.lastMilk)
        _offered = State(initialValue: ml)
    }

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
            return ("Log feed", Theme.lavender, "bottle.save", true, {
                // a prediction's bottle: offered and taken both, unless it was not finished
                let e = store.logBottle(ml: ml, milk: milk, offered: unfinished ? max(offered, ml) : (prefill == nil ? nil : ml), at: min(start, store.now), note: note)
                logged(e)
                close()
            })
        }
        if store.feed != nil {
            return ("Done", Theme.sand, "feed.done", true, { store.finishFeed(at: endedEarlier ? ended : nil); close() })
        }
        if past {
            return ("Log feed", Theme.lavender, "pastSave", end > start, {
                let sides: [JSONValue] = pastSide == "both" ? ["left", "right"] : [.string(pastSide)]
                store.prefs.feedKind = .breast; store.prefs.used(.feed)
                var p: [String: JSONValue] = ["sides": .array(sides)]
                if let n = NoteText.clean(note) { p["note"] = .string(n) }
                logged(store.log(EventKind.breast, start: start, end: end, payload: p))
                close()
            })
        }
        let side = prefill?.side ?? store.suggestedSide ?? "left"
        return ("Start \(side)", Theme.lavender, "feed.start", true, { logged(store.startFeed(side: side, at: min(start, store.now), note: note)) })
    }

    // MARK: Breast

    @ViewBuilder private var breast: some View {
        if let f = store.feed {
            RunningFeed(store: store, feed: f, endedEarlier: $endedEarlier, ended: $ended)
        } else if past {
            VStack(spacing: 14) {
                TimeSelector(label: "Started", date: $start, now: { store.now }, id: "pastStart")
                TimeSelector(label: "Ended", date: $end, now: { store.now }, earliest: start, id: "pastEnd")
                SegmentRow(options: [("left", "Left"), ("right", "Right"), ("both", "Both")], selection: $pastSide, idPrefix: "pastSide")
                NoteField(text: $note)
                Button("Timer instead") { past = false }.font(Theme.ui(15)).foregroundStyle(Theme.textDim).accessibilityIdentifier("feed.timerMode")
            }
        } else {
            VStack(spacing: 14) {
                TimeSelector(label: "Started", date: $start, now: { store.now }, id: "start")
                NoteField(text: $note)
                Text("Tap a side to start the timer").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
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
        VStack(spacing: 14) {
            amountBlock(title: unfinished ? LogText.drank(store.ref) : "Amount", value: $ml, idPrefix: "ml")
            HStack(spacing: 8) {
                ForEach(BottleAmount.presets, id: \.self) { p in
                    Button { ml = p; if offered < p { offered = p } } label: {
                        Text("\(p)").frame(maxWidth: .infinity, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ml == p ? Theme.lavender : Theme.card))
                            .foregroundStyle(ml == p ? Theme.bg : Theme.text).font(Theme.ui(17, weight: .semibold))
                    }.buttonStyle(.plain).accessibilityIdentifier("ml.\(p)")
                }
            }
            SegmentRow(options: [("breast milk", "Breast milk"), ("formula", "Formula")], selection: $milk, idPrefix: "milk")
            TimeSelector(label: "When", date: $start, now: { store.now }, id: "when")
            Toggle(LogText.didntFinish(store.ref), isOn: $unfinished).tint(Theme.lavender).accessibilityIdentifier("didntFinish")
                .onChange(of: unfinished) { _, on in if on { offered = max(offered, ml) } }
            if unfinished { amountBlock(title: "Offered", value: $offered, idPrefix: "offered") }
            NoteField(text: $note)
        }
    }

    private func amountBlock(title: String, value: Binding<Int>, idPrefix: String) -> some View {
        MlStepper(title: title, text: "\(value.wrappedValue) ml", idPrefix: idPrefix) { value.wrappedValue = BottleAmount.stepped(value.wrappedValue, by: $0) }
    }
}

/// The bottle's amount: a large readout between − and + buttons that step by 5 ml. The Log sheet and the editor share it.
struct MlStepper: View {
    let title: String
    let text: String
    let idPrefix: String
    var step: (Int) -> Void
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            HStack(spacing: 16) {
                button("minus", -1)
                Text(text).font(Theme.display(40, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(minWidth: 150).accessibilityIdentifier("\(idPrefix).value")
                button("plus", 1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func button(_ icon: String, _ steps: Int) -> some View {
        Button { step(steps) } label: {
            Image(systemName: icon).font(.system(size: 22, weight: .bold)).frame(width: 64, height: 64)
                .background(Circle().fill(Theme.card)).overlay(Circle().stroke(Theme.line)).foregroundStyle(Theme.text)
        }.buttonStyle(.plain).accessibilityIdentifier("\(idPrefix).\(icon)").accessibilityLabel(steps < 0 ? "Less, 5 millilitres" : "More, 5 millilitres")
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
                Text("Started \(TimeSelection(value: f.startedAt, now: store.now).readout)").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                Text(Fmt.timer(f.activeElapsed(now: store.now))).font(Theme.display(64, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                    .accessibilityIdentifier("feed.timer")
                if f.isPaused { Text("Paused").font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.sun).accessibilityIdentifier("feed.paused") }
                HStack(spacing: 12) { sideButton("left", f); sideButton("right", f) }
                Text(f.isPaused ? "Tap the side to go on, or the other side to switch" : "Tap the other side to switch, this side to pause")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
                if endedEarlier {
                    TimeSelector(label: "It ended", date: $ended, now: { store.now }, earliest: f.startedAt, id: "ended")
                } else {
                    Button("It ended earlier") { ended = store.now; endedEarlier = true }
                        .font(Theme.ui(15)).foregroundStyle(Theme.textDim).accessibilityIdentifier("feed.endedEarlier")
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
                else if secs >= 60 || f.sides.contains(side) { Text("\(Fmt.duration(secs))").font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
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
                            .background(Capsule().fill(location == l ? Theme.lavender : Theme.card))
                            .foregroundStyle(location == l ? Theme.bg : Theme.text)
                    }.buttonStyle(.plain).accessibilityIdentifier("loc.\(l)")
                }
            }
        }
    }
}

/// A sleep from the + sheet: start, and an end or "still asleep", a place, and a check against the sleeps already logged.
struct SleepEntry: View {
    @Bindable var store: AppStore
    let close: () -> Void
    @State private var start: Date
    @State private var end: Date
    @State private var still = true
    @State private var location: String

    init(store: AppStore, close: @escaping () -> Void, at: Date? = nil) {
        self.store = store; self.close = close
        // on an earlier day the sleep is over: an hour from that time, unless it is still going now
        let begin = min(at ?? store.now, store.now)
        let earlier = begin < store.now.addingTimeInterval(-60)
        _start = State(initialValue: begin); _end = State(initialValue: earlier ? min(begin.addingTimeInterval(3600), store.now) : store.now)
        _still = State(initialValue: !earlier); _location = State(initialValue: store.prefs.lastLocation)
    }

    private var overlap: SleepOverlap.Found? { SleepOverlap.find(start: start, end: still ? nil : end, among: store.events) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                TimeSelector(label: "Fell asleep", date: $start, now: { store.now }, id: "start")
                Toggle("Still asleep", isOn: $still).tint(Theme.lavender).accessibilityIdentifier("stillAsleep")
                if !still { TimeSelector(label: "Woke up", date: $end, now: { store.now }, earliest: start, id: "end") }
                LocationChips(location: $location)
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
                    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("overlapWarning")
                }
                BigAction(title: "Save", id: "sleep.save", enabled: overlap == nil && (still || end >= start)) {
                    store.logSleep(start: min(start, store.now), end: still ? nil : min(end, store.now), location: location)
                    Haptics.ok(); close()
                }
            }
            .padding(20)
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
                       if store.confirm(confirm) != nil { dismiss() }
                       else { refused = store.home.openSleep != nil ? LogText.alreadyAsleep(store.ref) : "That time is inside a sleep you already logged." }
                   }) {
            VStack(alignment: .leading, spacing: 16) {
                TimeSelector(label: "Fell asleep", date: $confirm.start, now: { store.now }, earliest: confirm.earliest, id: "start", compact: true)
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
            TimeSelector(label: "Woke up", date: $confirm.start, now: { store.now }, earliest: confirm.earliest, id: "start", compact: true)
        }
    }
}

/// The sleep cards' titles, pronoun-aware.
enum SleepCardText {
    static func asleepTitle(_ b: BabyRef) -> String { b.pronoun == .they ? "When did they fall asleep?" : "When did \(b.subject) fall asleep?" }
    static func awakeTitle(_ b: BabyRef) -> String { b.pronoun == .they ? "When did they wake up?" : "When did \(b.subject) wake up?" }
}
