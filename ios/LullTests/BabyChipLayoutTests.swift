import SwiftData
import SwiftUI
import XCTest
@testable import Lull

/// LUL-98: Home's baby chip at the accessibility text sizes, on the narrowest phone (the SE, 3rd generation) and the iPhone 17. The app's
/// root is rendered by LayoutHarness on the mock data (as HomeLayoutTests), and the chip's avatar and name are read by their probes.
/// The rule (BabyChip's doc comment): the chip stops growing at accessibility1, the avatar and the name never overlap, and the name is
/// one line that truncates at its tail.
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

    /// The chip stops growing at accessibility1: at AX5 it is no taller (nor wider) than at AX1.
    func testTheChipIsNoTallerAtAX5ThanAtAX1() async throws {
        for d in Self.devices {
            let ax1 = try await chip(d, .accessibility1, name: "Theo")
            let ax5 = try await chip(d, .accessibility5, name: "Theo")
            XCTAssertLessThanOrEqual(ax5.chip.height, ax1.chip.height + 0.5, "\(d.name): the chip at AX5 \(ax5.chip) vs AX1 \(ax1.chip)")
            XCTAssertLessThanOrEqual(ax5.name.height, ax1.name.height + 0.5, "\(d.name): the name at AX5 \(ax5.name) vs AX1 \(ax1.name)")
            XCTAssertEqual(ax5.name.width, ax1.name.width, accuracy: 0.5, "\(d.name): the name's text stops growing at AX1")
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
}
