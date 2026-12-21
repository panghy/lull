import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-84 step 6: an app view rendered in a window of a real iPhone's size and safe area, at a given text size, and the frames of its
/// named views (`.layoutProbe`, debug builds) in the window's space: what a layout UI test reads from accessibility frames, in a fraction
/// of a second, with no app launch. The unit suite runs on the iPhone 17 Pro, the UI suite's phone.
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
    }

    /// The probes' frames, by name, as last reported.
    private(set) var frames: [String: CGRect] = [:]
    /// How many reports changed a frame: a layout that has settled stops changing them.
    private(set) var changes = 0
    let window: UIWindow
    /// Weak: once the window lets go of it, the rendered view must go too (close() waits for it).
    private weak var host: UIViewController?
    let device: Device

    /// `typeSize`: the Dynamic Type size, as the UI tests' -UIPreferredContentSizeCategoryName (nil: the simulator's own).
    init(_ view: some View, device: Device = .iPhone17Pro, typeSize: DynamicTypeSize? = nil) throws {
        self.device = device
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "the test host's window scene")
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: device.size)
        let sink: (String, CGRect) -> Void = { [weak self] id, frame in self?.record(id, frame) }
        let root: AnyView
        if let typeSize {
            root = AnyView(view.environment(\.dynamicTypeSize, typeSize).environment(\.layoutProbe, sink))
        } else {
            root = AnyView(view.environment(\.layoutProbe, sink))
        }
        let host = UIHostingController(rootView: root)
        self.host = host
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        // a device with less room at the top than the host's screen (the SE's 20 pt status bar under the 17 Pro's 62 pt island): the
        // window starts lower on the screen, so it overlaps only as much of the screen's top inset as the device has (a safe area can
        // be added to, not taken away)
        if window.safeAreaInsets.top > device.safeArea.top {
            window.frame.origin.y = window.safeAreaInsets.top - device.safeArea.top
            window.layoutIfNeeded()
        }
        // the device's safe area: what the window does not already get from the screen it is on
        let has = window.safeAreaInsets
        host.additionalSafeAreaInsets = UIEdgeInsets(top: max(0, device.safeArea.top - has.top), left: max(0, device.safeArea.left - has.left),
                                                     bottom: max(0, device.safeArea.bottom - has.bottom), right: max(0, device.safeArea.right - has.right))
        window.layoutIfNeeded()
    }

    /// The safe area the rendered view got: the device's, if the host's screen allowed it (the SE test checks it; a window taller than
    /// the screen, the Pro Max's on the 17 Pro, may get another bottom inset: the tests that need it print or check it).
    var safeArea: UIEdgeInsets { host?.view.safeAreaInsets ?? .zero }

    private func record(_ id: String, _ frame: CGRect) {
        guard frames[id] != frame else { return }
        frames[id] = frame
        changes += 1
    }

    /// Waits (the main actor free meanwhile: SwiftUI lays out, the view's tasks run) until every one of `ids` has a frame and no frame
    /// has changed for `quiet` seconds (the layout, its measurements and its transitions have settled), or `timeout` passes. True if it
    /// settled.
    @discardableResult func settle(_ ids: [String], quiet: TimeInterval = 0.6, timeout: TimeInterval = 10) async -> Bool {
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
