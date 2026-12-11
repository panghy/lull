import SwiftUI

struct HomeView: View {
    @Bindable var store: AppStore
    var openLog: () -> Void
    var openFeed: () -> Void
    var openAsleep: () -> Void
    var openAwake: () -> Void
    var openChat: () -> Void
    var openSettings: () -> Void
    var openLogList: () -> Void
    @State private var showUpcoming = false

    private let cues: [(String, String)] = [("yawning", "Yawning"), ("rubbing_eyes", "Rubbing eyes"), ("grumpy", "Grumpy"),
                                            ("hungry", "Hungry"), ("happy_alert", "Happy and alert")]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = store.now
            let h = store.home
            VStack(spacing: 14) {
                topBar
                ZStack {
                    RingView(events: store.events, plan: store.plan, now: now, phase: h.phase, zone: h.zone)
                    VStack(spacing: 2) {
                        Text(h.title).font(Theme.display(34, weight: .medium)).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("stateTitle")
                        Text(Fmt.timer(now.timeIntervalSince(h.since))).font(Theme.ui(22, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textDim).accessibilityIdentifier("stateTimer")
                    }
                }
                .frame(height: 280)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.height > 70 { openLogList() } })

                zoneBlock(h)
                statusArea(h, now: now)
                Spacer(minLength: 0)
                buttons(h)
                cueChips
                bottomRow
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
            .overlay(alignment: .top) { savedLine(now: now) }
        }
        .sheet(isPresented: $showUpcoming) { UpcomingSheet(rows: store.home.upcoming) .presentationDetents([.medium]) }
    }

    private var topBar: some View {
        HStack {
            Button(action: openSettings) { Image(systemName: "gearshape").font(.system(size: 20)).frame(width: 44, height: 44) }
                .accessibilityIdentifier("settingsButton").accessibilityLabel("Settings")
            Spacer()
            Button(action: openLogList) {
                HStack(spacing: 6) { Text("Today"); Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold)) }
                    .font(Theme.ui(15, weight: .medium)).padding(.horizontal, 14).frame(minHeight: 44)
            }
            .accessibilityIdentifier("logListButton")
            Spacer()
            Group {
                if store.planNotRefreshed { Label("Plan not refreshed", systemImage: "exclamationmark.circle").labelStyle(.iconOnly).foregroundStyle(Theme.sand) }
                else if store.updating { ProgressView().controlSize(.small) }
                else { Color.clear }
            }.frame(width: 44, height: 44)
        }
        .foregroundStyle(Theme.textDim)
        .overlay(alignment: .bottom) {
            if store.planNotRefreshed { Text("Plan not refreshed").font(Theme.ui(12)).foregroundStyle(Theme.sand).offset(y: 14).accessibilityIdentifier("planStale") }
            else if store.updating { Text("updating").font(Theme.ui(12)).foregroundStyle(Theme.textDim).offset(y: 14).accessibilityIdentifier("updating") }
        }
    }

    @ViewBuilder private func zoneBlock(_ h: HomeModel) -> some View {
        VStack(spacing: 8) {
            if let z = h.zone {
                ZoneBar(zone: z)
                if let label = z.label {
                    Text(label).font(Theme.display(24, weight: .medium))
                        .foregroundStyle(z.intensity > 0.6 ? Theme.coral : Theme.text).accessibilityIdentifier("zoneLabel")
                }
            }
            if let next = h.nextLine {
                Button { showUpcoming = true } label: {
                    Text(next).font(Theme.ui(16)).foregroundStyle(Theme.textDim).frame(minHeight: 36)
                }.accessibilityIdentifier("nextLine")
            }
        }
    }

    @ViewBuilder private func statusArea(_ h: HomeModel, now: Date) -> some View {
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
        if let d = store.visibleDecision(store.decision, now: now) {
            DecisionBanner(decision: d) { store.choose($0) }
        } else if let q = store.question, q.expiresAt > now {
            // A new question (or a retry after a failed send) starts with no answers picked.
            QuestionCard(question: q, now: now) { answers in Task { await store.answer(q, answers: answers) } }
                .id("\(q.id)-\(store.answerAttempt)")
        } else if let line = store.statusLine {
            Text(line).font(Theme.ui(15)).foregroundStyle(Theme.text)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.lavender.opacity(0.12)))
                .accessibilityIdentifier("statusCard")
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
            case .feeding:
                Button("Done") { Haptics.tap(); if store.feed != nil { store.finishFeed() } else if let f = h.openFeed { store.endOpen(f) } }
                    .buttonStyle(BigButtonStyle(tint: Theme.sand)).accessibilityIdentifier("btn.done")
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
            .background(Capsule().fill(Theme.cardHi)).overlay(Capsule().stroke(Theme.line)).padding(.horizontal, 8).padding(.top, 58)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var cueChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(cues, id: \.0) { c in
                    Button { Haptics.tap(); store.cue(c.0) } label: { Text(c.1).chip() }
                        .accessibilityIdentifier("cue.\(c.0)")
                }
            }
        }
    }

    private var bottomRow: some View {
        HStack {
            Button { openLog() } label: { Label("Log", systemImage: "plus").chip() }.accessibilityIdentifier("logButton")
            Spacer()
            Button { openChat() } label: { Label("Ask", systemImage: "bubble.left").chip() }.accessibilityIdentifier("askButton")
        }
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
