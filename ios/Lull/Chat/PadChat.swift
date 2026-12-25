import SwiftUI
import UIKit

/// LUL-157: pure classifier for iPadOS's minimized residual keyboard strip (e.g. the 81 pt full-width frame
/// iPadOS 27 posts after Hide Keyboard while keeping the composer as first responder, which leaves SwiftUI's
/// default keyboard safe area stuck ~61 pt above the home indicator).
nonisolated enum PadMinimizedKeyboard {
    static let maxMinimizedHeight: CGFloat = 120
    static let minVisibleHeight: CGFloat = 0.5

    enum Event: Sendable, Equatable {
        case willShow
        case willChangeFrame
        case willHide
    }

    static func isMinimized(
        keyboardFrameInWindow: CGRect,
        windowBounds: CGRect,
        event: Event
    ) -> Bool {
        guard event != .willHide else { return false }
        guard !windowBounds.isNull, !windowBounds.isEmpty,
              !keyboardFrameInWindow.isNull, !keyboardFrameInWindow.isEmpty
        else {
            return false
        }
        let overlap = keyboardFrameInWindow.intersection(windowBounds)
        return !overlap.isNull
            && overlap.height > minVisibleHeight
            && overlap.height <= maxMinimizedHeight
    }
}

/// Holds a weak reference to the owning `UIWindow` for multi-window / Stage Manager iPad coordinate conversion.
private final class PadWindowBox {
    weak var window: UIWindow?
}

private struct PadWindowAnchor: UIViewRepresentable {
    let box: PadWindowBox

    final class AnchorView: UIView {
        weak var box: PadWindowBox?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            box?.window = window
        }
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        view.box = box
        box.window = view.window
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.box = box
        if let window = view.window { box.window = window }
    }
}

/// LUL-157: iPad-only Chat column modifier. Keeps SwiftUI's native keyboard avoidance whenever the full software
/// keyboard is up, and ignores `.keyboard` safe area ONLY while UIKit reports the minimized residual strip.
/// Pass-through on iPhone so compact / Duo behavior is completely unchanged.
private struct PadChatKeyboardAvoidance: ViewModifier {
    let enabled: Bool
    @State private var minimized = false
    @State private var windowBox = PadWindowBox()
    @Environment(\.tabActive) private var tabActive

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .background {
                    PadWindowAnchor(box: windowBox)
                        .allowsHitTesting(false)
                }
                .ignoresSafeArea(minimized ? .keyboard : [])
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                    handle(note, event: .willChangeFrame)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                    handle(note, event: .willShow)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                    handle(note, event: .willHide)
                }
                .onChange(of: tabActive) { _, active in
                    if !active { setMinimized(false) }
                }
        } else {
            content
        }
    }

    private var resolvedWindow: UIWindow? {
        windowBox.window ?? UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
    }

    private func handle(_ notification: Notification, event: PadMinimizedKeyboard.Event) {
        guard tabActive else { return }
        guard event != .willHide else {
            setMinimized(false)
            return
        }
        guard let screenFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = resolvedWindow
        else {
            setMinimized(false)
            return
        }
        let frameInWindow = window.convert(screenFrame, from: nil)
        let next = PadMinimizedKeyboard.isMinimized(
            keyboardFrameInWindow: frameInWindow,
            windowBounds: window.bounds,
            event: event
        )
        setMinimized(next)
    }

    private func setMinimized(_ next: Bool) {
        guard next != minimized else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            minimized = next
        }
    }
}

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
            // LUL-157: on iPad, keep native keyboard avoidance for the real keyboard and ignore `.keyboard` only for the minimized residual strip.
            chat()
                .frame(maxWidth: .infinity)
                .modifier(PadChatKeyboardAvoidance(enabled: UIDevice.current.userInterfaceIdiom == .pad))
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
                    if let line = store.headlineLine(h, now: now) {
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
