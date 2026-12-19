import XCTest
import SwiftData
@testable import Lull

/// The Ask page: the scroll key and the state pill in the header. (A sync push pulls the chat through `AppStore.refresh()`.)
@MainActor final class ChatPageTests: XCTestCase {
    var cal = Calendar.current
    var clockNow = Date()

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    // MARK: Scroll key

    func testTheScrollKeyChangesWithEveryNewLastRow() {
        let t = clockNow
        let a = [ChatMessageDTO(id: "1", kind: "parent", text: "hi", createdAt: t),
                 ChatMessageDTO(id: "2", kind: "work", text: "Lull updated the plan", createdAt: t)]
        // a second work row replaces the first in the collapsed list: the count stays, the key must still change
        let b = a + [ChatMessageDTO(id: "3", kind: "work", text: "Lull updated the plan", createdAt: t)]
        XCTAssertEqual(ChatView.collapsed(a).count, ChatView.collapsed(b).count)
        XCTAssertNotEqual(ChatScroll.key(ChatView.collapsed(a), busy: false), ChatScroll.key(ChatView.collapsed(b), busy: false))
        XCTAssertNotEqual(ChatScroll.key(a, busy: false), ChatScroll.key(a, busy: true), "the typing indicator is a row too")
        XCTAssertEqual(ChatScroll.key(a, busy: false), ChatScroll.key(a, busy: false))
        XCTAssertNotEqual(ChatScroll.key([], busy: false), ChatScroll.key(a, busy: false))
    }

    // MARK: State pill

    func testThePillSaysTheStateAndHowLong() {
        let asleep = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-46 * 60))
        let h = HomeModel.make(events: [asleep], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(ChatHeader.pillText(h, now: clockNow), "Asleep 46 min")
        let long = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-(2 * 3600 + 12 * 60)))
        XCTAssertEqual(ChatHeader.pillText(HomeModel.make(events: [long], plan: nil, now: clockNow, calendar: cal), now: clockNow), "Asleep 2 h 12 min")
    }

    func testThePillWithoutAKnownStartIsTheStateAlone() {
        let h = HomeModel.make(events: [], plan: nil, now: clockNow, calendar: cal)
        XCTAssertFalse(h.sinceKnown)
        XCTAssertEqual(ChatHeader.pillText(h, now: clockNow), "Awake")
    }

    func testThePillWhileStirringIsAsleepAndHowLong() {
        let s = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-52 * 60))
        let stir = EventDTO(type: EventKind.stir, start: clockNow.addingTimeInterval(-60), payload: ["level": "stirring"])
        let h = HomeModel.make(events: [s, stir], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(h.phase, .asleep, "a stir is a moment")
        XCTAssertEqual(ChatHeader.pillText(h, now: clockNow), "Asleep 52 min", "as asleep")
    }

    // MARK: Header pill placement (LUL-48)

    func testThePillPairsWithTheChipOnTheRailLayouts() {
        XCTAssertTrue(ChatHeader.pairsStatePillLeading(mode: .rail), "unfolded Duo, iPad portrait: beside the chip, top right clear")
        XCTAssertTrue(ChatHeader.pairsStatePillLeading(mode: .wide), "iPad landscape: beside the chip")
        XCTAssertFalse(ChatHeader.pairsStatePillLeading(mode: .compact), "the phone keeps the pill trailing")
    }

    func testThePillTextIsTheSameWhereverItSits() {
        // awake, with a known start: the nap ended at 1:00 PM, it is 2:10 PM
        let nap = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-130 * 60), end: clockNow.addingTimeInterval(-70 * 60))
        let awake = HomeModel.make(events: [nap], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(awake.phase, .awake)
        XCTAssertFalse(awake.isNight)
        // asleep in the day
        let napping = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-46 * 60))
        let asleep = HomeModel.make(events: [napping], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(asleep.phase, .asleep)
        XCTAssertFalse(asleep.isNight)
        // the night: down at 8:00 PM, it is 11:15 PM
        let bedtime = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 20, minute: 0))!
        let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 23, minute: 15))!
        let night = HomeModel.make(events: [EventDTO(type: EventKind.sleep, start: bedtime)], plan: nil, now: late, calendar: cal)
        XCTAssertTrue(night.isNight)
        // the placement never changes the words
        for mode in [LayoutMode.compact, .rail, .wide] {
            _ = ChatHeader.pairsStatePillLeading(mode: mode)
            XCTAssertEqual(ChatHeader.pillText(awake, now: clockNow), "Awake 1 h 10 min", "\(mode): awake")
            XCTAssertEqual(ChatHeader.pillText(asleep, now: clockNow), "Asleep 46 min", "\(mode): asleep")
            XCTAssertEqual(ChatHeader.pillText(night, now: late), "Asleep 3 h 15 min", "\(mode): night")
        }
    }

    // MARK: Colours follow the state tint

    func testTheAskPagesColoursFollowTheStateTint() {
        defer { TintState.shared.set(.asleep, animated: false) }
        for tint in [StateTint.awake, .asleep, .night] {
            TintState.shared.set(tint, animated: false)
            let p = tint.palette
            XCTAssertEqual(ChatColors.sent, p.accent, "\(tint): sent bubble")
            XCTAssertEqual(ChatColors.onSent, p.onAccent, "\(tint): text on it")
            XCTAssertEqual(ChatColors.send, p.accent, "\(tint): Send button")
            XCTAssertEqual(ChatColors.onSend, p.onAccent)
            XCTAssertEqual(ChatColors.action, p.accent, "\(tint): Done and Undo")
            XCTAssertEqual(ChatColors.pillDot, p.accent, "\(tint): the state pill")
            XCTAssertEqual(ChatColors.pill, p.status)
        }
    }
}
