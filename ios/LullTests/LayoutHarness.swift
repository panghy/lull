import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-84 step 6: an app view rendered in a window of a real iPhone's size and safe area, at a given text size, and the frames of its
/// named views (`.layoutProbe`, debug builds) in the window's space: what a layout UI test reads from accessibility frames, in a fraction
/// of a second, with no app launch. The unit suite runs on the iPhone 17 Pro, the UI suite's phone.
/// Not the device's: what the app reads from the key window (the test host's), not from SwiftUI: LogSheet.windowBottomInset
/// (LogSheet:100) and the log sheet's size (LayoutMode:415). A log-sheet layout test would need care there.
@MainActor final class LayoutHarness {
    struct Device {
        let name: String
        let size: CGSize
        let safeArea: UIEdgeInsets
        static var iPhone17Pro: Device {
            Device(name: "iPhone 17 Pro", size: CGSize(width: 402, height: 874), safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0))
        }
        /// The 4.7" iPhone SE, the narrowest phone (375 pt) and the shortest (667), with no Dynamic Island: the gate's phone never runs
        /// the layouts' narrow branches.
        static var iPhoneSE: Device {
            Device(name: "iPhone SE", size: CGSize(width: 375, height: 667), safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
        }
        /// The 6.9" iPhone, the widest (LUL-71's bug showed only here).
        static var iPhone17ProMax: Device {
            Device(name: "iPhone 17 Pro Max", size: CGSize(width: 440, height: 956), safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0))
        }
        /// The 13" iPad Pro in portrait (LUL-98's sidebar): 1032 × 1376, the status bar and the home indicator's insets.
        static var iPadPro13: Device {
            Device(name: "iPad Pro 13-inch", size: CGSize(width: 1032, height: 1376), safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0))
        }
        /// The folded iPhone Duo's outer display (LUL-166): 466 × 678 on iOS 27.3 with a ~100 pt vertical-bar inset on one horizontal edge
        /// and a 34 pt bottom home-indicator inset. Pass `topInset: 62` to exercise UIKit's `additionalSafeAreaInsets` path on an iPhone 17 Pro host.
        static func foldedDuo(trailingInset: CGFloat = 100, leadingInset: CGFloat = 0, topInset: CGFloat = 0, bottomInset: CGFloat = 34, height: CGFloat = 678) -> Device {
            Device(name: "Folded iPhone Duo", size: CGSize(width: 466, height: height),
                   safeArea: UIEdgeInsets(top: topInset, left: leadingInset, bottom: bottomInset, right: trailingInset))
        }
    }

    /// The probes' frames, by name, as last reported.
    private(set) var frames: [String: CGRect] = [:]
    /// How many reports changed a frame: a layout that has settled stops changing them.
    private(set) var changes = 0
    let window: UIWindow
    /// Weak: once the window lets go of it, the rendered view must go too (close() waits for it).
    private weak var host: UIViewController?
    let device: Device
    /// The safe area SwiftUI is given instead of the window's, for a device with less room at the top than the host's screen (the SE);
    /// nil: the window's own, topped up (the 17 Pro and the Pro Max).
    private var setSafeArea: UIEdgeInsets?
    /// The probe id under which the root reports the safe area SwiftUI sees (as a CGRect: x leading, y top, width trailing, height bottom).
    static let safeAreaProbe = "harness.safeArea"
    private static let safeAreaInstance = UUID()

    /// `typeSize`: the Dynamic Type size, as the UI tests' -UIPreferredContentSizeCategoryName (nil: the simulator's own).
    init(_ view: some View, device: Device = .iPhone17Pro, typeSize: DynamicTypeSize? = nil) throws {
        self.device = device
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "the test host's window scene")
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: device.size)
        let sink: (String, CGRect, UUID) -> Void = { [weak self] id, frame, instance in self?.record(id, frame, instance) }
        let root: AnyView
        if let typeSize {
            root = AnyView(view.environment(\.dynamicTypeSize, typeSize).environment(\.layoutProbe, sink))
        } else {
            root = AnyView(view.environment(\.layoutProbe, sink))
        }
        // the host's screen first (a plain controller), so the root is decided before it is built: it renders once, under its
        // final safe area, and its onAppear and .task run once
        window.rootViewController = UIViewController()
        window.isHidden = false
        window.layoutIfNeeded()
        let host: UIHostingController<AnyView>
        if window.safeAreaInsets.top > device.safeArea.top {
            // A device with less room at the top than the host's screen (the SE's 20 pt status bar under the 17 Pro's 62 pt island).
            // UIKit's safe area can be added to, not taken away (NoMac, Dec 21: a window moved down, or a view offset in its window, both
            // kept 62). So SwiftUI gets none of UIKit's (safeAreaRegions = []) and the device's own instead (safeAreaPadding). The app
            // reads its safe area through SwiftUI's geometry (RootView's windowSafeInsets, HomeView's pages); the root reports what it
            // sees under `safeAreaProbe`, measured as RootView measures it, and settle() checks it before any test reads a frame.
            let d = device.safeArea
            setSafeArea = d
            host = UIHostingController(rootView: AnyView(ZStack { root }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { e in
                    sink(Self.safeAreaProbe, CGRect(x: e.leading, y: e.top, width: e.trailing, height: e.bottom), Self.safeAreaInstance)
                }
                .safeAreaPadding(EdgeInsets(top: d.top, leading: d.left, bottom: d.bottom, trailing: d.right))))
            host.safeAreaRegions = []
            self.host = host
            window.rootViewController = host
        } else {
            host = UIHostingController(rootView: root)
            self.host = host
            window.rootViewController = host
            window.layoutIfNeeded()
            // the device's safe area: what the window does not already get from the screen it is on
            let has = window.safeAreaInsets
            host.additionalSafeAreaInsets = UIEdgeInsets(top: max(0, device.safeArea.top - has.top), left: max(0, device.safeArea.left - has.left),
                                                         bottom: max(0, device.safeArea.bottom - has.bottom), right: max(0, device.safeArea.right - has.right))
        }
        window.layoutIfNeeded()
    }

    /// The rendered root view, to read its accessibility tree.
    var rootView: UIView? { host?.view }

    /// The rendered view's size: the device's.
    var viewSize: CGSize { host?.view.bounds.size ?? .zero }

    /// The safe area the rendered view got: for the SE the one SwiftUI sees (as the root reported it), else the hosting view's (a window
    /// taller than the screen, the Pro Max's on the 17 Pro, may get another bottom inset: the tests that need it print or check it).
    var safeArea: UIEdgeInsets {
        if setSafeArea != nil {
            guard let r = frames[Self.safeAreaProbe] else { return .zero }
            return UIEdgeInsets(top: r.origin.y, left: r.origin.x, bottom: r.size.height, right: r.size.width)
        }
        return host?.view.safeAreaInsets ?? .zero
    }

    /// Which view instance last reported each frame.
    private var reporters: [String: UUID] = [:]
    /// The view instances that have left the hierarchy: a frame one of them delivers late is ignored. The instance is the probe's
    /// @State, so a view that leaves and comes back with the same identity (a tab switched away and back) stays ignored: a test that
    /// measures across that must give the view a new identity (an .id) or read its frames before it leaves.
    private var gone: Set<UUID> = []

    /// `.null`: that view instance left the hierarchy; its frame is forgotten, unless a newer instance of the same name has reported
    /// since (a section laid out again: the new instance's frame stays). A frame from an instance that has already left is ignored.
    func record(_ id: String, _ frame: CGRect, _ instance: UUID) {
        if frame.isNull {
            gone.insert(instance)
            guard frames[id] != nil, reporters[id] == instance else { return }
            frames[id] = nil
            reporters[id] = nil
        } else {
            guard !gone.contains(instance) else { return }
            reporters[id] = instance
            guard frames[id] != frame else { return }
            frames[id] = frame
        }
        changes += 1
    }

    /// Waits (the main actor free meanwhile: SwiftUI lays out, the view's tasks run) until every one of `ids` has a frame and no frame
    /// has changed for `quiet` seconds (the layout, its measurements and its transitions have settled), or `timeout` passes. True if it
    /// settled.
    /// For the SE it also waits for the safe area SwiftUI sees, and fails (false, with the numbers) unless it is the device's: no test
    /// reads a frame laid out under the wrong one.
    @discardableResult func settle(_ ids: [String], quiet: TimeInterval = 0.6, timeout: TimeInterval = 10) async -> Bool {
        let settled = await settleFrames(setSafeArea == nil ? ids : ids + [Self.safeAreaProbe], quiet: quiet, timeout: timeout)
        if let want = setSafeArea {
            let got = safeArea
            guard abs(got.top - want.top) < 0.5, abs(got.bottom - want.bottom) < 0.5, abs(got.left - want.left) < 0.5,
                  abs(got.right - want.right) < 0.5 else {
                XCTFail("\(device.name): SwiftUI's safe area is \(got), not the device's \(want)\(frames[Self.safeAreaProbe] == nil ? " (never reported)" : "")")
                return false
            }
        }
        return settled
    }

    private func settleFrames(_ ids: [String], quiet: TimeInterval, timeout: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        var seen = -1
        var quietSince = Date()
        while Date() < end {
            try? await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            if changes != seen {
                seen = changes
                quietSince = Date()
            } else if ids.allSatisfy({ frames[$0] != nil }) && Date().timeIntervalSince(quietSince) >= quiet {
                return true
            }
        }
        return false
    }

    /// A probe's frame; fails the test (and returns .zero) if the view never reported one.
    func frame(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> CGRect {
        guard let f = frames[id] else {
            XCTFail("no frame for \(id) (probes seen: \(frames.keys.sorted()))", file: file, line: line)
            return .zero
        }
        return f
    }

    /// Takes the window down and waits until the rendered view is gone (call at the end of each test, before the view's data is
    /// released): off the scene, no root, then the run loop turned until the hosting controller is freed (at most 2 s; a test fails if not).
    func close(file: StaticString = #filePath, line: UInt = #line) async {
        window.isHidden = true
        window.rootViewController = nil
        window.windowScene = nil
        let end = Date().addingTimeInterval(2)
        while host != nil && Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(host, "the rendered view is still alive after its window came down", file: file, line: line)
    }
}
