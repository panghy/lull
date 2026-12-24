import SwiftUI

/// Chat on the iPad: the conversation in a column, and in wide landscape a Today-at-a-glance panel beside it (a small ring, the status and
/// the actions). On the iPhone it is the plain page.
struct PadChatPage<Chat: View>: View {
    @Bindable var store: AppStore
    var openAsleep: () -> Void
    var openAwake: () -> Void
    var openFeed: () -> Void
    var openStir: () -> Void
    @ViewBuilder var chat: () -> Chat
    @Environment(\.layoutMode) private var mode

    var body: some View {
        // The conversation is one view in one place in every layout (the glance panel comes and goes beside it), so a draft survives a rotation.
        let layout = PadChat.layout(mode)
        HStack(spacing: 0) {
            chat().frame(maxWidth: .infinity)
            if layout == .columnWithGlance {
                // LUL-155: keep the divider and Today-at-a-glance pinned to the full window height while only the Chat column avoids the keyboard.
                Rectangle().fill(Theme.line).frame(width: 1)
                    .ignoresSafeArea(.keyboard)
                TodayGlance(store: store, openAsleep: openAsleep, openAwake: openAwake, openFeed: openFeed, openStir: openStir)
                    .frame(width: PadChat.glanceWidth)
                    .ignoresSafeArea(.keyboard)
            }
        }
    }
}

/// A small ring, the status line and the actions: the day at a glance while talking to Lull.
struct TodayGlance: View {
    @Bindable var store: AppStore
    var openAsleep: () -> Void
    var openAwake: () -> Void
    var openFeed: () -> Void
    var openStir: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The glance is on the Chat page: its planning light runs only while Chat is showing.
    @Environment(\.tabActive) private var tabActive
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let now = store.now, h = store.home, stale = store.planStaleShown
            let metrics = RingMetrics(side: 300)
            let ring = DayRingModel.make(events: store.events, plan: store.plan, now: now, calendar: store.calendar, home: h,
                                         feedPaused: store.feed?.isPaused ?? false, planIsStale: stale, loggedPredictions: store.loggedPredictions, feedKnowledge: store.feedKnowledge, dreamFeedOn: store.dreamFeedOn, unit: store.volumeUnit, feedingTypes: store.baby?.feedingTypes ?? [], baby: store.baby)
            let palette: RingPalette = h.isNight ? .night : .day
            ScrollView {
                VStack(spacing: 14) {
                    ZStack {
                        HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), paused: scenePhase != .active || !tabActive, layer: .water)
                        DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side))
                        HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), paused: scenePhase != .active || !tabActive, layer: .celestials)
                        let planning = PlanningIndicator.mode(planning: store.isPlanning, reduceMotion: reduceMotion,
                                                              visible: PlanningIndicator.isVisible(tabActive: tabActive, scene: scenePhase))
                        HorizonQuoteView(boxWidth: CGFloat(metrics.side), isNight: ring.isNight, now: now, palette: palette, planningMode: planning, calendar: store.calendar)
                        PlanningLightView(boxWidth: CGFloat(metrics.side), mode: planning, palette: palette, paused: scenePhase != .active)
                        DayRingCenter(home: h, ring: ring, palette: palette, now: now, stale: stale, metrics: metrics, baby: store.ref, calendar: store.calendar, plan: store.plan)
                            .position(metrics.layout.centerBlockPosition)
                    }
                    .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("glanceRing")
                    if let line = h.headlineLine(now: now, calendar: store.calendar, baby: store.ref, plan: store.plan, feeds: store.feedPredictions)
                        ?? store.statusLine.map(HomeModel.HeadlineLine.init) {
                        Text(line.text).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.statusCard))
                            .accessibilityLabel(line.spoken)
                    }
                    // the same buttons as Home, locked the same way while the plan for a sleep change is on its way
                    let locked = store.sleepControlsLocked(now: store.now, tick: store.lockTick)
                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            switch h.phase {
                            case .awake:
                                GlassActionButton(title: "Asleep", action: .asleep, phase: h.phase, locked: locked, id: "glance.asleep") { Haptics.tap(); openAsleep() }
                                GlassActionButton(title: "Feeding", action: .feeding, phase: h.phase, id: "glance.feeding") { Haptics.tap(); openFeed() }
                            case .asleep:
                                GlassActionButton(title: "Stirring", action: .stirring, phase: h.phase, locked: locked, id: "glance.stirring") { Haptics.tap(); openStir() }
                                GlassActionButton(title: WakeKind.of(h, now: store.now).title, action: .awake, phase: h.phase, locked: locked, id: "glance.awake") { Haptics.tap(); openAwake() }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("chatGlance")
    }
}
