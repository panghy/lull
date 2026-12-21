import SwiftUI

// LUL-84 step 6: LullTests' layout harness (LayoutHarness) reads the frames of named views, in the window's space, through these probes:
// what a UI test reads from accessibility frames, without launching the app. Debug builds only: the harness puts a sink in the
// environment; with none (the app itself) a probe adds nothing, and a release build has neither.

#if DEBUG
private struct LayoutProbeKey: EnvironmentKey { static let defaultValue: ((String, CGRect, UUID) -> Void)? = nil }

extension EnvironmentValues {
    /// Where the probes report: (the view's name, its frame in the window, which view instance reports). nil: no harness, the probes
    /// add nothing.
    var layoutProbe: ((String, CGRect, UUID) -> Void)? {
        get { self[LayoutProbeKey.self] }
        set { self[LayoutProbeKey.self] = newValue }
    }
}

// Where the harness starts a page (LUL-84 step 6b). Set only by LullTests' layout harness, never by the app: nil, the app's own start.
private struct LayoutInitialTabKey: EnvironmentKey { static let defaultValue: RootView.Tab? = nil }
private struct LayoutInitialBabyToastKey: EnvironmentKey { static let defaultValue: BabySwitcher.Toast? = nil }

extension EnvironmentValues {
    /// The tab the hosted RootView starts on (Chat, for its title's margin).
    var layoutInitialTab: RootView.Tab? {
        get { self[LayoutInitialTabKey.self] }
        set { self[LayoutInitialTabKey.self] = newValue }
    }
    /// A baby toast Home shows from its start ("Now showing Mia · Undo"), as if the baby had just been switched.
    var layoutInitialBabyToast: BabySwitcher.Toast? {
        get { self[LayoutInitialBabyToastKey.self] }
        set { self[LayoutInitialBabyToastKey.self] = newValue }
    }
}

private struct LayoutProbeModifier: ViewModifier {
    let id: String
    @Environment(\.layoutProbe) private var sink
    /// This view instance: a view rebuilt under the same name (a pinned section laid out again, an id swap) is a new instance.
    @State private var instance = UUID()

    @ViewBuilder func body(content: Content) -> some View {
        if let sink, !id.isEmpty {   // an empty name: no probe (BabyAvatar's, unless it is given one)
            // gone from the hierarchy: .null, with the instance, so the harness forgets the frame only if no newer instance has
            // reported since (SwiftUI does not order the old instance's onDisappear before the new one's first frame: NoMac, Dec 21,
            // the SE's pinned zone bar and banner, laid out again once measured, were forgotten that way)
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sink(id, $0, instance) }
                .onDisappear { sink(id, .null, instance) }
        } else {
            content
        }
    }
}
#endif

extension View {
    /// For a hidden copy laid out only to be measured (HomeView's zone bar): its probes report nothing, as a UI test cannot see it
    /// either. Nothing in a release build. (NoMac, Dec 21: the zone bar's measuring copy reported "zoneBar" and "zoneLeft" with no bar
    /// on screen.)
    func layoutProbesOff() -> some View {
        #if DEBUG
        environment(\.layoutProbe, nil)
        #else
        self
        #endif
    }

    /// Names this view's frame for LullTests' layout harness (LUL-84). Nothing in a release build, nor in the app.
    func layoutProbe(_ id: String) -> some View {
        #if DEBUG
        modifier(LayoutProbeModifier(id: id))
        #else
        self
        #endif
    }
}
