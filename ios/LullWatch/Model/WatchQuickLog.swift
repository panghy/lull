import Foundation

/// The writes of the Watch. Asleep, Woke up and Stir are one tap with the last defaults; Bottle, Breast and Diaper open a quick-pick
/// card that logs with one more tap.
nonisolated enum WatchQuickAction: Hashable, Sendable {
    case asleep, wokeUp, stir
    /// The last bottle size and milk (kept for the demo and tests).
    case bottle
    /// The Bottle card's amount and milk (`"formula"` or `"breast_milk"`).
    case bottleCustom(ml: Int, milk: String)
    case breastStart(side: String)
    /// Moves a running feed to the other side (it stays open).
    case breastSwitch(to: String)
    /// Done: ends the running feed.
    case breastStop
    case diaperWet, diaperDirty, diaperBoth
}

/// The three quick-pick cards.
nonisolated enum WatchSheetKind: String, Hashable, Identifiable, Sendable {
    case diaper, bottle, breast
    var id: String { rawValue }
}

nonisolated enum WatchDiaperKind: String, CaseIterable, Sendable {
    case wet, dirty, both
    var title: String { rawValue.capitalized }
    var action: WatchQuickAction { switch self { case .wet: .diaperWet; case .dirty: .diaperDirty; case .both: .diaperBoth } }
}

/// The Bottle card's milk toggle. The iPhone stores `"formula"` and `"breast_milk"` (a space in older hints is read too).
nonisolated enum WatchMilk: CaseIterable, Sendable {
    case formula, breastMilk
    init(stored: String) { self = stored.replacingOccurrences(of: " ", with: "_") == "breast_milk" ? .breastMilk : .formula }
    var wire: String { self == .formula ? "formula" : "breast_milk" }
    var title: String { self == .formula ? "Formula" : "Breast milk" }
}

/// A tile of the bottom of Now.
nonisolated struct WatchGridSlot: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case action(WatchQuickAction), sheet(WatchSheetKind) }
    var kind: Kind
    var title: String
    var subtitle: String
    var symbol: String
    /// LUL-134: true when `subtitle` carries the sand-accented breast start side (`"Start R"` / `"Start L"`).
    var subtitleAccent: Bool = false
    /// LUL-134: expanded VoiceOver wording for `subtitle` when abbreviated (e.g. `"Start on the right side"`).
    var spokenSubtitle: String? = nil
}

/// What an Undo reverses.
nonisolated enum WatchUndoKind: Equatable, Sendable {
    /// A new event: Undo deletes it (or drops it while it is still unsent).
    case created(eventId: String)
    /// The end of a sleep or a breast feed: Undo reopens it.
    case ended(eventId: String)
}

nonisolated struct WatchPlannedLog: Equatable, Sendable {
    var ops: [WatchOp]
    /// Nil when there is nothing to undo here (a side switch): no Undo pill.
    var undo: WatchUndoKind?
    /// "Bottle saved", "Asleep", "Woke up", "Stir", "Diaper saved", "Feeding", "Breast".
    var title: String
    /// "120 ml", "Wet", "Left", "14m".
    var detail: String?
    /// LUL-112: "Already asleep since 2:10 PM": a sleep was open, so nothing is written and the Watch says so.
    var notice: String? = nil
}

nonisolated enum WatchQuickLog {
    /// How long Undo stays on screen after a log.
    static let undoWindow: TimeInterval = 10
    /// The same step and floor as the iPhone's `BottleAmount.step`; 500 ml is the Watch card's ceiling.
    static let bottleStepMl = 5
    static let bottleRange = 5...500
    /// The top of the Bottle card in ounces: 17 oz would be 503 ml, over the 500 ml ceiling, so the card stops at 16.5 oz (488 ml).
    static let bottleMaxOz = 16.5

    /// The primary pill above the tiles: Asleep while awake, Woke up while asleep.
    static func primary(for state: WatchNowState) -> WatchQuickAction { state.isAsleep ? .wokeUp : .asleep }

    static func steppedBottle(_ ml: Int, by steps: Int) -> Int { min(bottleRange.upperBound, max(bottleRange.lowerBound, ml + steps * bottleStepMl)) }

    /// LUL-34: the Bottle card's range in `unit`: 5...500 ml, or 0.5...17 oz (0.5 oz is 15 ml; 17 oz would be 503 ml, so the top stops at 16.5 oz).
    static func bottleRange(_ unit: VolumeUnit) -> ClosedRange<Int> { unit == .ml ? bottleRange : VolumeUnit.oz.stepMl...VolumeUnit.toMl(oz: bottleMaxOz) }

    /// One step in `unit` (`direction` ±1): 5 ml, or 0.5 oz, on the unit's own grid and inside its range.
    static func steppedBottle(_ ml: Int, direction: Int, unit: VolumeUnit) -> Int {
        let r = bottleRange(unit)
        let next = unit.stepped(ml, by: unit == .ml ? Double(direction * 5) : Double(direction) * 0.5, maxMl: r.upperBound)
        return min(r.upperBound, max(r.lowerBound, next))
    }

    /// The Bottle card opens on the last amount, on the unit's grid (5 ml, or the nearest 0.5 oz).
    static func initialBottleMl(_ snapshot: WatchSnapshot) -> Int {
        let unit = snapshot.unit
        let r = bottleRange(unit)
        if unit == .oz { return min(r.upperBound, max(r.lowerBound, unit.snapped(snapshot.lastMl, maxMl: r.upperBound))) }
        let snapped = Int((Double(snapshot.lastMl) / Double(bottleStepMl)).rounded()) * bottleStepMl
        return min(r.upperBound, max(r.lowerBound, snapped))
    }

    /// What a one-tap Bottle logs: the last amount as it was (ml), or on the 0.5 oz grid (oz), so the tile, the pill and History read the same.
    static func quickBottleMl(_ snapshot: WatchSnapshot) -> Int {
        snapshot.unit == .ml ? snapshot.lastMl : initialBottleMl(snapshot)
    }

    /// The side a feed ended on (or is on now): its last entry in `sides`.
    static func currentSide(of e: EventDTO) -> String? {
        if let last = e.payload["sides"]?.arrayValue?.last?.stringValue { return last }
        return e.text("side")
    }

    static func otherSide(_ side: String) -> String { side == "left" ? "right" : "left" }

    /// The side to start on: the opposite of the newest finished breast feed's starting side, within 24 hours of `now` (LUL-136).
    static func suggestedSide(events: [EventDTO], now: Date = Date()) -> String? {
        WatchNowState.suggestedStartSide(events: events, now: now)
    }

    /// The tiles under the primary pill. Bottle and Breast never move: awake the bottom row is a full-width Diaper, asleep it is Stir | Diaper.
    static func slots(for state: WatchNowState, snapshot: WatchSnapshot, now: Date) -> [WatchGridSlot] {
        let bottle = WatchGridSlot(kind: .sheet(.bottle), title: "Bottle", subtitle: snapshot.unit.format(quickBottleMl(snapshot)), symbol: "waterbottle.fill")
        let breast: WatchGridSlot
        if state.mode == .nursing, case .countUp(let from) = state.clock {
            breast = WatchGridSlot(kind: .sheet(.breast), title: "Breast", subtitle: "Feeding · \(WatchFmt.duration(now.timeIntervalSince(from)))", symbol: "heart.fill")
        } else if let side = state.suggestedStartSide {
            // LUL-134: start side ("Start R" / "Start L", sand) lives on the Breast tile across all feed states, never in the hero
            let short = side == "left" ? "L" : "R"
            breast = WatchGridSlot(kind: .sheet(.breast), title: "Breast", subtitle: "Start \(short)", symbol: "heart.fill",
                                   subtitleAccent: true, spokenSubtitle: "Start on the \(side) side")
        } else {
            breast = WatchGridSlot(kind: .sheet(.breast), title: "Breast", subtitle: "Start", symbol: "heart.fill")
        }
        guard state.isAsleep else {
            return [bottle, breast, WatchGridSlot(kind: .sheet(.diaper), title: "Diaper", subtitle: "Wet · Dirty · Both ›", symbol: "drop.fill",
                                                  spokenSubtitle: "wet, dirty or both")]
        }
        let stir = WatchGridSlot(kind: .action(.stir), title: "Stir", subtitle: "1-tap log", symbol: "waveform")
        return [bottle, breast, stir, WatchGridSlot(kind: .sheet(.diaper), title: "Diaper", subtitle: "3 types", symbol: "drop.fill")]
    }

    static func title(of a: WatchQuickAction, snapshot: WatchSnapshot) -> String {
        switch a {
        case .asleep: "Asleep"
        case .wokeUp: "Woke up"
        case .bottle, .bottleCustom: "Bottle"
        case .breastStart, .breastSwitch: "Breast"
        case .breastStop: "Done"
        case .diaperWet, .diaperDirty, .diaperBoth: "Diaper"
        case .stir: "Stir"
        }
    }

    static func symbol(of a: WatchQuickAction) -> String {
        switch a {
        case .asleep: "moon.fill"
        case .wokeUp: "sun.max.fill"
        case .bottle, .bottleCustom: "waterbottle.fill"
        case .breastStart, .breastSwitch, .breastStop: "heart.fill"
        case .diaperWet, .diaperDirty, .diaperBoth: "drop.fill"
        case .stir: "waveform"
        }
    }

    /// The write for one tap, or nil when it makes no sense (Woke up with no open sleep).
    static func plan(_ a: WatchQuickAction, now: Date, state: WatchNowState, snapshot: WatchSnapshot, newId: () -> String = { UUID().uuidString.lowercased() }) -> WatchPlannedLog? {
        func event(_ type: String, end: Date? = nil, payload: [String: JSONValue] = [:]) -> EventDTO {
            EventDTO(id: newId(), type: type, start: now, end: end, payload: payload, source: "watch", updatedAt: now)
        }
        func created(_ e: EventDTO, _ title: String, _ detail: String? = nil) -> WatchPlannedLog {
            WatchPlannedLog(ops: [.upsert(e)], undo: .created(eventId: e.id), title: title, detail: detail)
        }
        func bottle(_ ml: Int, milk: String) -> WatchPlannedLog {
            let wire = WatchMilk(stored: milk).wire
            let e = event(EventKind.bottle, end: now, payload: ["milk": .string(wire), "takenMl": .number(Double(ml)), "offeredMl": .number(Double(ml))])
            return created(e, "Bottle saved", snapshot.unit.format(ml))
        }
        func diaper(_ kind: WatchDiaperKind) -> WatchPlannedLog {
            created(event(EventKind.diaper, end: now, payload: ["kind": .string(kind.rawValue)]), "Diaper saved", kind.title)
        }
        func openFeed() -> EventDTO? {
            guard let id = state.openFeedId else { return nil }
            return snapshot.events.values.joined().first { $0.id == id && !$0.deleted }
        }
        switch a {
        case .asleep:
            // LUL-112: a sleep is open: nothing is written; the Watch says since when
            if let id = state.openSleepId {
                let since = snapshot.events.values.joined().first { $0.id == id }?.startAt
                return WatchPlannedLog(ops: [], undo: nil, title: "Already asleep", detail: nil,
                                       notice: since.map { "Asleep since \(WatchFmt.short($0))" } ?? "Already asleep")
            }
            return created(event(EventKind.sleep, payload: ["location": .string(snapshot.lastLocation)]), "Asleep")
        case .wokeUp:
            guard let id = state.openSleepId else { return nil }
            return WatchPlannedLog(ops: [.patchEnd(eventId: id, endAt: now, updatedAt: now)], undo: .ended(eventId: id), title: "Woke up", detail: nil)
        case .bottle: return bottle(quickBottleMl(snapshot), milk: snapshot.lastMilk)
        case .bottleCustom(let ml, let milk): return bottle(min(bottleRange.upperBound, max(bottleRange(snapshot.unit).lowerBound, ml)), milk: milk)
        case .breastStart(let side):
            return created(event(EventKind.breast, payload: ["sides": .array([.string(side)])]), "Feeding", side.capitalized)
        case .breastSwitch(let side):
            guard var feed = openFeed() else { return nil }
            var sides = feed.payload["sides"]?.arrayValue ?? []
            if sides.last?.stringValue != side { sides.append(.string(side)) }
            feed.payload["sides"] = .array(sides); feed.updatedAt = now
            return WatchPlannedLog(ops: [.upsert(feed)], undo: nil, title: "Breast", detail: side.capitalized)
        case .breastStop:
            guard let id = state.openFeedId else { return nil }
            var minutes: String?
            if case .countUp(let from) = state.clock { minutes = WatchFmt.duration(now.timeIntervalSince(from)) }
            return WatchPlannedLog(ops: [.patchEnd(eventId: id, endAt: now, updatedAt: now)], undo: .ended(eventId: id), title: "Breast", detail: minutes)
        case .diaperWet: return diaper(.wet)
        case .diaperDirty: return diaper(.dirty)
        case .diaperBoth: return diaper(.both)
        case .stir:
            var p: [String: JSONValue] = ["level": "stirring"]
            if let id = state.openSleepId { p["sleepId"] = .string(id) }
            return created(event(EventKind.stir, payload: p), "Stir")
        }
    }
}

/// The 10-second Undo pill: pure Undo, nothing else.
nonisolated struct WatchUndoPill: Equatable, Sendable {
    var title: String
    var detail: String?
    var undo: WatchUndoKind
    var babyId: String
    var expiresAt: Date

    func isActive(at now: Date) -> Bool { now < expiresAt }
    func secondsLeft(at now: Date) -> Int { max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up))) }
    var accessibilityLabel: String { "\(title). Undo" }
}
