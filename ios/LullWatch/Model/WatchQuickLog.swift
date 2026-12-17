import Foundation

/// The one-tap writes of the Watch. Nothing here asks a question: every action logs with the last bottle size, the last milk and the
/// last sleep place the iPhone told the Watch about.
nonisolated enum WatchQuickAction: String, Hashable, Sendable {
    case asleep, wokeUp, bottle, breastStart, breastStop, diaperWet, diaperDirty, stir, cue, bottlePlus, bottleMinus
}

/// A tile of the 2×2 grid.
nonisolated struct WatchGridSlot: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case action(WatchQuickAction), more }
    var kind: Kind
    var title: String
    var subtitle: String
    var symbol: String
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
    var undo: WatchUndoKind
    /// "Bottle saved", "Asleep", "Woke up", "Stir", "Diaper".
    var title: String
    /// "120 ml".
    var detail: String?
}

nonisolated enum WatchQuickLog {
    /// How long Undo stays on screen after a log.
    static let undoWindow: TimeInterval = 10
    static let bottleStepMl = 30

    /// The primary pill above the grid: Asleep while awake, Woke up while asleep.
    static func primary(for state: WatchNowState) -> WatchQuickAction { state.isAsleep ? .wokeUp : .asleep }

    /// The 2×2 grid. Slot 3 is Diaper while awake and Stir while asleep (Diaper then lives in More); the slots never jump otherwise.
    static func slots(for state: WatchNowState, snapshot: WatchSnapshot, now: Date) -> [WatchGridSlot] {
        let bottle = WatchGridSlot(kind: .action(.bottle), title: "Bottle", subtitle: "\(snapshot.lastMl) ml", symbol: "waterbottle.fill")
        let breast: WatchGridSlot
        if let id = state.openFeedId, case .countUp(let from) = state.clock, state.mode == .nursing, !id.isEmpty {
            breast = WatchGridSlot(kind: .action(.breastStop), title: "Breast", subtitle: "Stop · \(WatchFmt.duration(now.timeIntervalSince(from)))", symbol: "heart.fill")
        } else {
            breast = WatchGridSlot(kind: .action(.breastStart), title: "Breast", subtitle: "Start timer", symbol: "heart.fill")
        }
        let third = state.isAsleep
            ? WatchGridSlot(kind: .action(.stir), title: "Stir", subtitle: "Stirring", symbol: "waveform")
            : WatchGridSlot(kind: .action(.diaperWet), title: "Diaper", subtitle: "Wet", symbol: "drop.fill")
        let more = WatchGridSlot(kind: .more, title: "More", subtitle: state.isAsleep ? "Diaper · Cue · ±ml" : "Stir · Cue · ±ml", symbol: "plus")
        return [bottle, breast, third, more]
    }

    /// The + More sheet: one tap each. Whatever the grid's third slot is not (Stir awake, Diaper asleep) is here.
    static func moreActions(for state: WatchNowState) -> [WatchQuickAction] {
        state.isAsleep ? [.diaperWet, .diaperDirty, .cue, .bottlePlus, .bottleMinus] : [.stir, .cue, .diaperDirty, .bottlePlus, .bottleMinus]
    }

    static func title(of a: WatchQuickAction, snapshot: WatchSnapshot) -> String {
        switch a {
        case .asleep: "Asleep"
        case .wokeUp: "Woke up"
        case .bottle: "Bottle"
        case .bottlePlus: "Bottle +\(bottleStepMl) ml"
        case .bottleMinus: "Bottle −\(bottleStepMl) ml"
        case .breastStart: "Breast"
        case .breastStop: "Stop feed"
        case .diaperWet: "Diaper (Wet)"
        case .diaperDirty: "Dirty diaper"
        case .stir: "Stir"
        case .cue: "Cue"
        }
    }

    static func symbol(of a: WatchQuickAction) -> String {
        switch a {
        case .asleep: "moon.fill"
        case .wokeUp: "sun.max.fill"
        case .bottle, .bottlePlus, .bottleMinus: "waterbottle.fill"
        case .breastStart, .breastStop: "heart.fill"
        case .diaperWet, .diaperDirty: "drop.fill"
        case .stir: "waveform"
        case .cue: "eye.fill"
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
        func bottle(_ ml: Int) -> WatchPlannedLog {
            let milk = snapshot.lastMilk.replacingOccurrences(of: " ", with: "_")
            let e = event(EventKind.bottle, end: now, payload: ["milk": .string(milk), "takenMl": .number(Double(ml)), "offeredMl": .number(Double(ml))])
            return created(e, "Bottle saved", "\(ml) ml")
        }
        switch a {
        case .asleep:
            return created(event(EventKind.sleep, payload: ["location": .string(snapshot.lastLocation)]), "Asleep")
        case .wokeUp:
            guard let id = state.openSleepId else { return nil }
            return WatchPlannedLog(ops: [.patchEnd(eventId: id, endAt: now, updatedAt: now)], undo: .ended(eventId: id), title: "Woke up", detail: nil)
        case .bottle: return bottle(snapshot.lastMl)
        case .bottlePlus: return bottle(snapshot.lastMl + bottleStepMl)
        case .bottleMinus: return bottle(max(bottleStepMl, snapshot.lastMl - bottleStepMl))
        case .breastStart: return created(event(EventKind.breast), "Breast started")
        case .breastStop:
            guard let id = state.openFeedId else { return nil }
            return WatchPlannedLog(ops: [.patchEnd(eventId: id, endAt: now, updatedAt: now)], undo: .ended(eventId: id), title: "Breast stopped", detail: nil)
        case .diaperWet: return created(event(EventKind.diaper, end: now, payload: ["kind": "wet"]), "Diaper", "Wet")
        case .diaperDirty: return created(event(EventKind.diaper, end: now, payload: ["kind": "dirty"]), "Diaper", "Dirty")
        case .stir:
            var p: [String: JSONValue] = ["level": "stirring"]
            if let id = state.openSleepId { p["sleepId"] = .string(id) }
            return created(event(EventKind.stir, payload: p), "Stir")
        case .cue: return created(event(EventKind.cue, payload: ["kind": "sleepy"]), "Cue")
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
