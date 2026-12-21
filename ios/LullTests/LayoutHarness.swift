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
    /// Where the rendered view sits in the window: .zero, except for a device with less room at the top than the host's screen (below).
    private var viewOrigin = CGPoint.zero

    struct SafeAreaError: Error, CustomStringConvertible { let description: String }

    /// `typeSize`: the Dynamic Type size, as the UI tests' -UIPreferredContentSizeCategoryName (nil: the simulator's own).
    init(_ view: some View, device: Device = .iPhone17Pro, typeSize: DynamicTypeSize? = nil) throws {
        self.device = device
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "the test host's window scene")
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: device.size)
        // the probes report in the window's space; the tests read the rendered view's (the same, unless it is offset: below)
        let sink: (String, CGRect) -> Void = { [weak self] id, frame in
            guard let self else { return }
            record(id, frame.isNull ? .null : frame.offsetBy(dx: -viewOrigin.x, dy: -viewOrigin.y))
        }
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
        let offset = window.safeAreaInsets.top - device.safeArea.top
        if offset > 0 {
            // A device with less room at the top than the host's screen (the SE's 20 pt status bar under the 17 Pro's 62 pt island). A
            // safe area can be added to, not taken away, and a window keeps the screen's top inset wherever it sits (NoMac, Dec 21: an
            // SE window moved 42 pt down still had 62). A view's safe area is its overlap with its window's: so the window stays at the
            // top, `offset` taller, and the rendered view sits `offset` down in it, in a container, overlapping only the device's inset.
            // Frames are reported in the rendered view's space.
            let container = UIViewController()
            window.rootViewController = container
            window.frame = CGRect(x: 0, y: 0, width: device.size.width, height: offset + device.size.height)
            container.addChild(host)
            host.view.autoresizingMask = []
            host.view.frame = CGRect(origin: CGPoint(x: 0, y: offset), size: device.size)
            container.view.addSubview(host.view)
            host.didMove(toParent: container)
            viewOrigin = host.view.frame.origin
            window.layoutIfNeeded()
        }
        // the device's safe area: what the rendered view does not already get from the window it is in
        let has = offset > 0 ? host.view.safeAreaInsets : window.safeAreaInsets
        host.additionalSafeAreaInsets = UIEdgeInsets(top: max(0, device.safeArea.top - has.top), left: max(0, device.safeArea.left - has.left),
                                                     bottom: max(0, device.safeArea.bottom - has.bottom), right: max(0, device.safeArea.right - has.right))
        window.layoutIfNeeded()
        if offset > 0 {
            // before any layout check: the device's own safe area, or no render at all
            let got = host.view.safeAreaInsets
            guard abs(got.top - device.safeArea.top) < 0.5, abs(got.bottom - device.safeArea.bottom) < 0.5 else {
                window.isHidden = true
                window.rootViewController = nil
                throw SafeAreaError(description: "\(device.name): the rendered view's safe area is \(got), not the device's \(device.safeArea) (host screen top \(device.safeArea.top + offset))")
            }
        }
    }

    /// The rendered view's size: the device's.
    var viewSize: CGSize { host?.view.bounds.size ?? .zero }

    /// The safe area the rendered view got: the device's, if the host's screen allowed it (the SE test checks it; a window taller than
    /// the screen, the Pro Max's on the 17 Pro, may get another bottom inset: the tests that need it print or check it).
    var safeArea: UIEdgeInsets { host?.view.safeAreaInsets ?? .zero }

    /// `.null`: the view left the hierarchy, so its frame is forgotten.
    private func record(_ id: String, _ frame: CGRect) {
        if frame.isNull {
            guard frames[id] != nil else { return }
            frames[id] = nil
        } else {
            guard frames[id] != frame else { return }
            frames[id] = frame
        }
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
