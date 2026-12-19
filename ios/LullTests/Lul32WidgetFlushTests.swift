import XCTest
@testable import Lull

/// LUL-32: Lock Screen Circular and Rectangular widgets use the system SF sans-serif; background pushes and notification actions
/// flush the widget snapshot at once, not after the 1.5 s debounce.
@MainActor final class Lul32WidgetFlushTests: XCTestCase {
    let base = WidgetSnapshotTests()
    var dirs: [URL] = []
    override func tearDown() async throws { for d in dirs { try? FileManager.default.removeItem(at: d) }; dirs = [] }

    func src(_ rel: String) throws -> String {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul32WidgetFlushTests.swift", with: "")
        return try String(contentsOfFile: root + rel, encoding: .utf8)
    }
    func body(_ s: String, from a: String, to b: String) throws -> String {
        let lo = try XCTUnwrap(s.range(of: a)), hi = try XCTUnwrap(s.range(of: b, range: lo.upperBound..<s.endIndex))
        return String(s[lo.lowerBound..<hi.lowerBound])
    }

    // MARK: typography

    func testLockScreenCircularAndRectangularUseSystemSansOnly() throws {
        let s = try src("LullWidgetShared/LullWidgetViews.swift")
        let lock = try body(s, from: "struct LullLockCircularView", to: "struct LullLockInlineView")
        XCTAssertFalse(lock.contains("LullActivityFont"))
        XCTAssertFalse(lock.contains("Fraunces"))
        XCTAssertFalse(lock.contains("Inter"))
        XCTAssertTrue(lock.contains(".system(size: 9, weight: .semibold, design: .default)"))
        XCTAssertTrue(lock.contains(".system(size: 20, weight: .bold, design: .default)"))
        XCTAssertTrue(lock.contains(".privacySensitive()"))
        XCTAssertTrue(lock.contains(".padding(.horizontal, 4)"))
        XCTAssertTrue(lock.contains(".multilineTextAlignment(.center)"))
    }

    func testInlineStaysNativeAndHomeWidgetsKeepFraunces() throws {
        let s = try src("LullWidgetShared/LullWidgetViews.swift")
        let inline = String(s[try XCTUnwrap(s.range(of: "struct LullLockInlineView")).lowerBound...])
        XCTAssertFalse(inline.contains(".font("))
        let home = try body(s, from: "struct LullWidgetHero", to: "// MARK: Lock Screen")
        XCTAssertTrue(home.contains("LullActivityFont.display"))
    }

    // MARK: flush wiring

    func testPushAndActionHandlersFlushRightAfterTheirWork() throws {
        let n = try src("Lull/Notifications/Notifications.swift")
        let push = try body(n, from: "func application(_ application: UIApplication, didReceiveRemoteNotification", to: "func userNotificationCenter")
        let r = try XCTUnwrap(push.range(of: "liveActivities.reconcile()")), f = try XCTUnwrap(push.range(of: "if ok { env.widgets.publishNow() }")), w = try XCTUnwrap(push.range(of: "watchBridge.publishComplication()")), ret = try XCTUnwrap(push.range(of: "return ok ?"))
        XCTAssertTrue(r.lowerBound < f.lowerBound && f.lowerBound < ret.lowerBound)
        XCTAssertTrue(w.lowerBound < ret.lowerBound, "LUL-31's Watch push is kept")
        let act = try body(n, from: "func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive", to: "willPresent")
        XCTAssertEqual(act.components(separatedBy: "env.widgets.publishNow()").count - 1, 2)
        XCTAssertFalse(act.contains("MainActor.run { env.widgets"))
        let prep = try XCTUnwrap(act.range(of: "handlePrepareAction")), p1 = try XCTUnwrap(act.range(of: "publishNow()")), fl = try XCTUnwrap(act.range(of: "store.flush()")), p2 = try XCTUnwrap(act.range(of: "publishNow()", range: fl.upperBound..<act.endIndex))
        XCTAssertTrue(prep.lowerBound < p1.lowerBound && p1.lowerBound < fl.lowerBound && fl.upperBound < p2.lowerBound)
    }

    // MARK: publisher

    func pub(_ spy: WidgetSnapshotTests.Spy) -> WidgetSnapshotPublisher {
        let s = WidgetSnapshotStore.isolated(); if let d = s.directory { dirs.append(d) }
        return WidgetSnapshotPublisher(store: s, build: { spy.builds += 1; return spy.current }, reload: { spy.reloads.append($0) }, wait: { _ in try? await Task.sleep(for: .seconds(30)) })
    }

    func testPublishNowWritesImmediatelyAndCancelsPendingDebounce() async {
        let spy = WidgetSnapshotTests.Spy(); spy.current = base.snapshot([base.awake()])
        let p = pub(spy)
        p.schedule()
        p.publishNow()
        XCTAssertNotNil(p.store.load())
        XCTAssertEqual(spy.reloads, [.widgets])
        XCTAssertEqual(spy.builds, 1)
        spy.current = base.snapshot([base.awake(), base.asleep()])
        await p.settle()
        XCTAssertEqual(spy.builds, 1, "the cancelled debounce never built again")
        XCTAssertEqual(spy.reloads, [.widgets])
        XCTAssertEqual(p.store.load()?.babies.count, 1)
    }

    func testPendingDebounceIsCancelledEvenWhenSignedOutOrEmpty() async {
        let spy = WidgetSnapshotTests.Spy(); spy.current = nil
        let p = pub(spy)
        p.schedule()
        p.publishNow()
        XCTAssertEqual(spy.builds, 1)
        spy.current = base.snapshot([base.awake()])
        await p.settle()
        XCTAssertEqual(spy.builds, 1, "signed out: the pending debounce was cancelled, so it never ran")
        XCTAssertNil(p.store.load())
        XCTAssertTrue(spy.reloads.isEmpty, "nothing to wipe, nothing to reload")
        spy.current = base.snapshot([])
        p.schedule(); p.publishNow()
        spy.current = base.snapshot([base.awake()])
        await p.settle()
        XCTAssertEqual(spy.builds, 2)
        XCTAssertNil(p.store.load())
        XCTAssertTrue(spy.reloads.isEmpty)
    }

    func testUnchangedFreshSnapshotIsNotReloadedAgain() {
        let spy = WidgetSnapshotTests.Spy(); spy.current = base.snapshot([base.awake()])
        let p = pub(spy)
        p.publishNow(); p.publishNow(); p.publishNow()
        XCTAssertEqual(spy.reloads, [.widgets])
    }

    func testSignOutAndEmptyStillWipeImmediately() {
        let spy = WidgetSnapshotTests.Spy(); spy.current = base.snapshot([base.awake()])
        let p = pub(spy)
        p.publishNow(); spy.reloads = []
        spy.current = nil
        p.publishNow()
        XCTAssertNil(p.store.load())
        XCTAssertEqual(spy.reloads, [.all])
        spy.current = base.snapshot([base.awake()]); p.publishNow(); spy.reloads = []
        spy.current = base.snapshot([])
        p.publishNow()
        XCTAssertNil(p.store.load())
        XCTAssertEqual(spy.reloads, [.all])
    }

    func testFreeLapseStillRewritesAtOnce() {
        let spy = WidgetSnapshotTests.Spy(); spy.current = base.snapshot([base.awake()])
        let p = pub(spy)
        p.publishNow(); spy.reloads = []
        p.becameFree()
        XCTAssertEqual(spy.reloads, [.all])
    }
}
