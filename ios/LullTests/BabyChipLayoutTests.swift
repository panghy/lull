import SwiftData
import SwiftUI
import XCTest
@testable import Lull

/// LUL-98 / LUL-140: Home's baby chip at the accessibility text sizes, on the narrowest phone (the SE, 3rd generation) and the iPhone 17.
/// The app's root is rendered by LayoutHarness on the mock data (as HomeLayoutTests), and the chip's avatar and name are read by their probes.
/// The rule (BabyChip's doc comment): the chip scales smoothly all the way to AX5 (uncapped), the avatar and the name never overlap, and
/// the name on Home is one line that truncates at its tail inside the screen.
@MainActor final class BabyChipLayoutTests: XCTestCase {
    var harness: LayoutHarness?

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    /// The mock store the UI tests launch with (LULL_MOCK=1, LULL_NOW 2026-12-08T14:10), its baby named `name`, pulled.
    func mockStore(name: String?) async throws -> AppStore {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(f.date(from: "2026-12-08T14:10"))
        let clock: () -> Date = { base }
        let mock = MockAPIClient(clock: clock)
        mock.baby = BabyDTO(id: mock.baby.id, name: name, birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast", "formula"], pronoun: "he")
        let c = try LullSchema.container(inMemory: true)
        HomeLayoutTests.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: clock)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.chip.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    struct Chip {
        let chip, avatar, initial, name: CGRect
        /// What the avatar draws: its circle and its initial, which can run outside the circle.
        var avatarDrawn: CGRect { avatar.union(initial) }
    }

    /// The chip's frames on `device` at `size`, for a baby named `name`; the window comes down before it returns.
    func chip(_ device: LayoutHarness.Device, _ size: DynamicTypeSize, name: String?) async throws -> Chip {
        let store = try await mockStore(name: name)
        let h = try LayoutHarness(RootView(store: store) { _, _ in .done }, device: device, typeSize: size)
        harness = h
        let ids = ["babyChip", "babyChip.avatar", "babyChip.initial", "babyChip.name"]
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "\(device.name) at \(size): the layout settled with \(ids) measured: \(h.frames)")
        let c = Chip(chip: h.frame("babyChip"), avatar: h.frame("babyChip.avatar"), initial: h.frame("babyChip.initial"), name: h.frame("babyChip.name"))
        print("LUL-98 layout: \(device.name) \(size) name=\(name ?? "nil") chip=\(c.chip) avatar=\(c.avatar) initial=\(c.initial) name=\(c.name)")
        await h.close()
        harness = nil
        return c
    }

    static let devices: [LayoutHarness.Device] = [.iPhoneSE, .iPhone17Pro]
    static let long = "Maximiliana Wolfeschlegelsteinhausen"

    /// At AX5 the avatar and the name share no point, for a short name and for one too long for the row.
    func testTheAvatarAndTheNameNeverOverlapAtAX5() async throws {
        for d in Self.devices {
            for name in ["Theo", Self.long] {
                let c = try await chip(d, .accessibility5, name: name)
                let both = c.avatarDrawn.intersection(c.name)
                XCTAssertTrue(both.isNull || both.width <= 0.5 || both.height <= 0.5,
                              "\(d.name), \(name): the avatar as drawn \(c.avatarDrawn) and the name \(c.name) overlap by \(both)")
                XCTAssertLessThanOrEqual(c.avatarDrawn.maxX, c.name.minX + 0.5, "\(d.name), \(name): the name starts after the avatar")
                XCTAssertTrue(c.avatar.insetBy(dx: -0.5, dy: -0.5).contains(c.initial), "\(d.name), \(name): the initial \(c.initial) is inside its circle \(c.avatar)")
            }
        }
    }

    /// LUL-140: the chip scales smoothly all the way to AX5 (uncapped, so Apple's accessibility audit never flags partial Dynamic Type support)
    /// while staying compact, single-line, inside the screen, and clear of its avatar.
    func testTheChipIsNoTallerAtAX5ThanAtAX1() async throws {
        for d in Self.devices {
            let def = try await chip(d, .large, name: "Theo")
            let ax1 = try await chip(d, .accessibility1, name: "Theo")
            let ax5 = try await chip(d, .accessibility5, name: "Theo")
            XCTAssertGreaterThan(ax1.name.height, def.name.height, "\(d.name): the name scales up from .large (\(def.name)) to AX1 (\(ax1.name))")
            XCTAssertGreaterThan(ax5.name.height, ax1.name.height, "\(d.name): the name continues scaling from AX1 (\(ax1.name)) to AX5 (\(ax5.name))")
            XCTAssertLessThanOrEqual(ax5.chip.maxX, d.size.width, "\(d.name): the AX5 chip stays inside the screen \(ax5.chip)")
            XCTAssertLessThanOrEqual(ax5.avatarDrawn.maxX, ax5.name.minX + 0.5, "\(d.name): the avatar and name stay clear at AX5")
        }
    }

    /// A name too long for the row is one line (as tall as a short one) cut at its tail, inside the chip and the screen.
    func testALongNameIsOneLineInsideTheChip() async throws {
        for d in Self.devices {
            let short = try await chip(d, .accessibility5, name: "Theo")
            let long = try await chip(d, .accessibility5, name: Self.long)
            XCTAssertEqual(long.name.height, short.name.height, accuracy: 0.5, "\(d.name): the long name is one line (\(long.name) vs \(short.name))")
            XCTAssertLessThanOrEqual(long.name.maxX, long.chip.maxX + 0.5, "\(d.name): the name ends inside the chip \(long.chip)")
            XCTAssertLessThanOrEqual(long.chip.maxX, d.size.width, "\(d.name): the chip ends on the screen")
            XCTAssertGreaterThanOrEqual(long.avatar.minX, long.chip.minX - 0.5, "\(d.name): the avatar starts inside the chip")
            XCTAssertLessThanOrEqual(long.avatar.maxY, long.chip.maxY + 0.5, "\(d.name): the avatar is inside the chip")
            XCTAssertLessThanOrEqual(long.name.maxY, long.chip.maxY + 0.5, "\(d.name): the name is inside the chip")
            XCTAssertGreaterThanOrEqual(long.name.minY, long.chip.minY - 0.5, "\(d.name): the name is inside the chip")
        }
    }

    /// At the default size the chip is unchanged: the 24 pt avatar, one line of name, a 44 pt tap target.
    func testTheDefaultSizeIsUnchanged() async throws {
        for d in Self.devices {
            let c = try await chip(d, .large, name: "Theo")
            XCTAssertEqual(c.avatar.width, 24, accuracy: 0.5)
            XCTAssertEqual(c.avatar.height, 24, accuracy: 0.5)
            XCTAssertEqual(c.chip.height, 44, accuracy: 0.5, "\(d.name): the chip's tap target")
            XCTAssertTrue(c.avatar.intersection(c.name).isNull || c.avatar.intersection(c.name).width <= 0.5)
        }
    }

    /// Every avatar keeps its initial in its circle, not only the chip's: the switcher's 36 pt avatar at AX5 (its row is not capped).
    func testTheSwitchersAvatarKeepsItsInitialInItsCircleAtAX5() async throws {
        let store = try await mockStore(name: "Theo")
        let id = try XCTUnwrap(store.babies.first?.id)
        let h = try LayoutHarness(BabyMenu(store: store, onPick: { _ in }, onManage: {}), device: .iPhoneSE, typeSize: .accessibility5)
        harness = h
        let ids = ["babyMenu.avatar.\(id)", "babyMenu.initial.\(id)"]
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "the menu settled with \(ids) measured: \(h.frames)")
        let avatar = h.frame(ids[0]), initial = h.frame(ids[1])
        print("LUL-98 layout: menu AX5 avatar=\(avatar) initial=\(initial)")
        XCTAssertEqual(avatar.width, 36, accuracy: 0.5, "the avatar keeps its size")
        XCTAssertTrue(avatar.insetBy(dx: -0.5, dy: -0.5).contains(initial), "the initial \(initial) is inside its circle \(avatar)")
    }

    /// The navigation bar's title label showing `text` in `window` (UIKit draws it, so it has no probe): its frame in the window's space,
    /// and whether it is drawn (UIKit hides a title its bar items leave no room for).
    static func title(_ text: String, in window: UIWindow) -> (frame: CGRect, shown: Bool)? {
        var views: [UIView] = [window]
        while !views.isEmpty {
            let v = views.removeFirst()
            if let l = v as? UILabel, l.text == text {
                var shown = true
                var a: UIView? = l
                while let x = a { if x.isHidden || x.alpha < 0.01 { shown = false }; a = x.superview }
                return (l.convert(l.bounds, to: window), shown && l.bounds.width > 1)
            }
            views.append(contentsOf: v.subviews)
        }
        return nil
    }

    /// History's chip, in the bar beside the inline "History" title: a long name truncates like Home's and never runs into the title,
    /// at AX1 (where the chip stops growing) and at AX5, on the SE.
    func testHistorysChipTruncatesBeforeTheTitle() async throws {
        for size in [DynamicTypeSize.accessibility1, .accessibility5] {
            let store = try await mockStore(name: Self.long)
            let root = RootView(store: store) { _, _ in .done }.environment(\.layoutInitialTab, .history)
            let h = try LayoutHarness(root, device: .iPhoneSE, typeSize: size)
            harness = h
            let ids = ["historyChip", "historyChip.avatar", "historyChip.name"]
            let settled = await h.settle(ids)
            XCTAssertTrue(settled, "History at \(size) settled with \(ids) measured: \(h.frames)")
            let chip = h.frame("historyChip"), name = h.frame("historyChip.name"), avatar = h.frame("historyChip.avatar")
            let t = try XCTUnwrap(Self.title("History", in: h.window), "History's title label")
            let title = t.frame
            print("LUL-98 layout: History SE \(size) chip=\(chip) avatar=\(avatar) name=\(name) title=\(title) shown=\(t.shown)")
            XCTAssertTrue(t.shown, "\(size): the title is drawn (\(title))")
            XCTAssertLessThanOrEqual(chip.maxX, title.minX + 0.5, "\(size): the chip \(chip) ends before the title \(title)")
            XCTAssertLessThanOrEqual(name.maxX, chip.maxX + 0.5, "\(size): the name \(name) ends inside the chip \(chip)")
            XCTAssertGreaterThan(name.width, 20, "\(size): some of the name shows (the bar did not squeeze it away)")
            XCTAssertLessThanOrEqual(name.maxX, title.minX + 0.5, "\(size): the name \(name) ends before the title \(title)")
            XCTAssertLessThanOrEqual(avatar.maxX, name.minX + 0.5, "\(size): the avatar and the name do not overlap")
            await h.close()
            harness = nil
        }
    }

    /// A short name in History's bar is not cut: "Theo" at AX1 is at least as wide as at the default size on Home (37 pt; the bar's text
    /// is never smaller than that), and the chip leaves the title alone. (The bar draws its text smaller than Home at AX1: 22 pt tall,
    /// not 28, so the two chips cannot be compared size for size.)
    func testHistorysChipShowsAShortNameWhole() async throws {
        let home = try await chip(.iPhoneSE, .large, name: "Theo")
        let store = try await mockStore(name: "Theo")
        let root = RootView(store: store) { _, _ in .done }.environment(\.layoutInitialTab, .history)
        let h = try LayoutHarness(root, device: .iPhoneSE, typeSize: .accessibility1)
        harness = h
        let settled = await h.settle(["historyChip", "historyChip.name"])
        XCTAssertTrue(settled, "History settled: \(h.frames)")
        let name = h.frame("historyChip.name"), chip = h.frame("historyChip")
        let t = try XCTUnwrap(Self.title("History", in: h.window))
        print("LUL-98 layout: History SE AX1 short chip=\(chip) name=\(name) title=\(t)")
        XCTAssertGreaterThanOrEqual(name.width, home.name.width - 0.5, "History's \(name) vs Home's at the default size \(home.name)")
        XCTAssertTrue(t.shown)
        XCTAssertLessThanOrEqual(chip.maxX, t.frame.minX + 0.5)
        await h.close()
        harness = nil
    }
}
