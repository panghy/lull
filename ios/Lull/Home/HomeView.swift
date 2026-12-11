import SwiftUI

struct HomeView: View {
    @Bindable var store: AppStore
    var openFeed: () -> Void
    var openAsleep: () -> Void
    var openAwake: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            // Home shows no seconds: it is built once a minute, with its model built once per tick. Only the Undo line has a short timer.
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                let now = store.now
                let h = store.home
                let feed = store.feed
                let stale = store.planNotRefreshed
                let dim = h.isNight
                let metrics = RingMetrics(width: geo.size.width)
                VStack(spacing: 0) {
                    // The page scrolls: the ring keeps one size whatever shows under it.
                    ScrollView {
                        VStack(spacing: 12) {
                            topBar
                            ZStack {
                                RingView(events: store.events, plan: store.plan, now: now, phase: h.phase, calendar: store.calendar,
                                         openSleepRowID: h.openSleep == nil ? nil : h.sleepRow?.id, wakeBy: h.openSleep == nil ? nil : h.sleepRow?.gradient?.shouldWakeBy)
                                center(h, now: now, stale: stale, metrics: metrics).offset(y: -6)
                            }
                            .overlay { PlanningShimmer(metrics: metrics, mode: PlanningIndicator.mode(planning: store.isPlanning, reduceMotion: reduceMotion)) }
                            .frame(width: metrics.side, height: metrics.side)
                            .accessibilityElement(children: .contain).accessibilityIdentifier("dayRing").accessibilityValue(h.isNight ? "night" : "day")
                            .saturation(dim ? 0.8 : 1).brightness(dim ? -0.1 : 0)

                            if let bar = h.zoneBar(now: now, approximate: stale) {
                                ZoneBarView(bar: bar, now: now, calendar: store.calendar).saturation(dim ? 0.8 : 1).brightness(dim ? -0.1 : 0)
                            }
                            scrollingCards(h, now: now, stale: stale)
                        }
                        .padding(.horizontal, 20).padding(.top, Self.fade).padding(.bottom, Self.fade)
                    }
                    .scrollIndicators(.hidden)
                    .mask(fadeMask)
                    .accessibilityIdentifier("homeScroll")
                    // Pinned above the tab bar: the one thing to read or answer, the buttons, the running feed.
                    VStack(spacing: 12) {
                        if RingMetrics.pinsZoneBar(height: geo.size.height), let bar = h.zoneBar(now: now, approximate: stale) {
                            ZoneBarView(bar: bar, now: now, calendar: store.calendar, compact: true).saturation(dim ? 0.8 : 1).brightness(dim ? -0.1 : 0)
                        }
                        pinnedStatus(h, now: now)
                        buttons(h)
                        if let f = feed { RunningFeedBar(store: store, feed: f, narrow: RingMetrics.isNarrow(width: geo.size.width), open: openFeed) }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 6)
                }
            }
        }
        .overlay(alignment: .top) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in savedLine(now: store.now) }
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

    /// "Asleep for / 46 min / wake by 1:10", no seconds. With nothing logged and no plan there is no time to show.
    /// Everything is sized to the ring's inner circle: a long value gets its short form ("2h 49m") before it shrinks.
    private func center(_ h: HomeModel, now: Date, stale: Bool, metrics: RingMetrics) -> some View {
        VStack(spacing: 6) {
            Text(h.centerLabel).font(Theme.ui(18)).foregroundStyle(Theme.textDim).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityLabel(h.title).accessibilityIdentifier("stateTitle")
            if let seconds = h.centerSeconds(now: now) {
                ViewThatFits(in: .horizontal) {
                    Text(HomeModel.durationText(seconds)).font(Theme.display(52, weight: .semibold))
                    Text(HomeModel.durationText(seconds)).font(Theme.display(40, weight: .semibold))
                    Text(HomeModel.durationCompact(seconds)).font(Theme.display(46, weight: .semibold))
                }
                .foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityLabel(HomeModel.durationText(seconds)).accessibilityIdentifier("stateTimer")
            } else {
                Text(HomeModel.firstLogLine(store.ref)).font(Theme.ui(16)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
                    .accessibilityIdentifier("stateTimer")
            }
            if let chip = h.chip(now: now, calendar: store.calendar, approximate: stale) {
                Label(chip, systemImage: "flag").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 12).frame(minHeight: 36).frame(maxWidth: metrics.innerWidth - 28)
                    .background(Capsule().fill(Theme.card)).overlay(Capsule().stroke(Theme.line)).accessibilityIdentifier("zoneChip")
            }
        }
        .frame(width: metrics.innerWidth)
    }

    private var topBar: some View {
        HStack {
            Color.clear.frame(width: 44, height: 28)
            Spacer()
            Text("Today").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.textDim).accessibilityIdentifier("todayTitle")
            Spacer()
            Color.clear.frame(width: 44, height: 28)
        }
    }

    /// Once, for an account that has a baby but no pronoun yet.
    @ViewBuilder private var pronounCard: some View {
        if store.shouldAskPronoun {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Lull says \"they\" for now. Which fits?").font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    Button { store.dismissPronounCard() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 44, height: 44) }
                        .accessibilityLabel("Not now").accessibilityIdentifier("pronounCard.dismiss").foregroundStyle(Theme.textDim)
                }
                PronounChips(selection: Binding(get: { nil }, set: { if let p = $0 { Task { await store.choosePronoun(p) } } }), idPrefix: "pronounCard")
                    .disabled(store.savingPronoun)
            }
            .padding(14).background(RoundedRectangle(cornerRadius: 16).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
            .accessibilityElement(children: .contain).accessibilityIdentifier("pronounCard")
        }
    }

    @ViewBuilder private func scrollingCards(_ h: HomeModel, now: Date, stale: Bool) -> some View {
        pronounCard
        if stale {
            // The model could not be reached: the times above are the last plan's.
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan not refreshed").font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.sand).accessibilityIdentifier("planStale")
                    Text("Showing the last plan, so the times say about.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                }
                Spacer(minLength: 0)
                Button("Try again") { Task { await store.refresh() } }
                    .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender).frame(minHeight: 44).accessibilityIdentifier("planRetry")
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.sand.opacity(0.5)))
        }
        if let c = store.stirCard(home: h, now: now) {
            StirCardView(text: c).transition(.opacity)
        }
        if let d = store.doctorNotice {
            DoctorLine(text: d.text) { store.dismissDoctorNotice() }
        }
        if let note = store.planNote {
            Label(note, systemImage: "flag.fill").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("planNote")
        }
        if let err = store.lastError {
            Button { store.lastError = nil } label: {
                Label(err, systemImage: "exclamationmark.triangle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).accessibilityIdentifier("lastError").accessibilityHint("Dismiss")
        }
    }

    /// The one most urgent thing, kept above the buttons: a decision, else a question, else the plan's status line.
    @ViewBuilder private func pinnedStatus(_ h: HomeModel, now: Date) -> some View {
        if let d = store.visibleDecision(store.decision, now: now) {
            DecisionBanner(decision: d) { store.choose($0) }
        } else if let q = store.question, q.expiresAt > now {
            // A new question (or a retry after a failed send) starts with no answers picked.
            QuestionCard(question: q, now: now) { answers in Task { await store.answer(q, answers: answers) } }
                .id("\(q.id)-\(store.answerAttempt)")
        } else if let headline = h.headline(now: now, calendar: store.calendar, baby: store.ref) ?? store.statusLine {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text).accessibilityIdentifier("headline")
                // the planner's own line, when it says more than the headline
                if let line = store.statusLine, line != headline {
                    Text(line).font(Theme.ui(14)).foregroundStyle(Theme.textDim).accessibilityIdentifier("statusCard")
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
        }
    }

    @ViewBuilder private func buttons(_ h: HomeModel) -> some View {
        HStack(spacing: 12) {
            switch h.phase {
            case .awake:
                Button("Asleep") { Haptics.tap(); openAsleep() }
                    .buttonStyle(BigButtonStyle()).accessibilityIdentifier("btn.asleep")
                Button("Feeding") { Haptics.tap(); openFeed() }
                    .buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("btn.feeding")
            case .asleep, .stirring:
                Button("Stirring") { Haptics.tap(); store.logStir(sleepID: h.openSleep?.id) }
                    .buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("btn.stirring")
                Button("Awake") { Haptics.tap(); openAwake() }
                    .buttonStyle(BigButtonStyle(tint: Theme.sun)).accessibilityIdentifier("btn.awake")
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
                HStack { Text(label(r)); Spacer(); Text("~" + Fmt.clock(r.likely)).foregroundStyle(Theme.textDim) }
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

struct StirCardView: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.ui(16)).foregroundStyle(Theme.text)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.cardHi))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.lavender.opacity(0.5)))
            .accessibilityIdentifier("stirCard")
    }
}

struct DecisionBanner: View {
    let decision: DecisionDTO
    var onChoose: (DecisionAction) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(decision.text).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.bg)
            HStack(spacing: 8) {
                ForEach(decision.actions) { a in
                    Button { Haptics.ok(); onChoose(a) } label: {
                        Text(a.label).font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bg.opacity(0.85)))
                    }.accessibilityIdentifier("decision.\(a.choice)")
                }
            }
        }
        .padding(14).background(RoundedRectangle(cornerRadius: 18).fill(Theme.sand))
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
        .gesture(DragGesture(minimumDistance: 20)
            .onChanged { drag = $0.translation.width }
            .onEnded { v in if abs(v.translation.width) > 100 { answer(option: nil) }; withAnimation { drag = 0 } })
        .accessibilityElement(children: .contain).accessibilityIdentifier("questionCard")
    }

    private func answer(option: String?) {
        guard index < question.items.count else { return }
        Haptics.tap()
        answers.append(QuestionAnswer(itemId: question.items[index].id, option: option, text: nil, skipped: option == nil))
        if answers.count == question.items.count { onDone(answers) }
    }
}
