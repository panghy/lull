import Foundation

/// Event types, as the server spells them (server/README.md, "Events").
nonisolated enum EventKind {
    static let sleep = "sleep", breast = "feed_breast", bottle = "feed_bottle", diaper = "diaper", cue = "cue"
    static let stir = "stir", decision = "decision", note = "note", status = "status"
    /// Back asleep after a stir (optional `sleepId`), and Up for the day: the parent ended the night (ios/API.md).
    static let settled = "settled", dayStart = "day_start"
}

/// A JSON value: event payloads are typed (numbers, lists, objects), not strings.
nonisolated enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let d):
            // 120 goes out as 120, not 120.0
            if d == d.rounded(), abs(d) < 1e15 { try c.encode(Int(d)) } else { try c.encode(d) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    var doubleValue: Double? { if case .number(let d) = self { return d }; return nil }
    var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                     ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
}

/// An event as the server stores it: `startAt`, `endAt`, `deletedAt`, a typed payload and a lower-case UUID id.
/// `start`, `end` and `deleted` are the app's names for the same fields.
nonisolated struct EventDTO: Codable, Identifiable, Hashable {
    var id: String
    var type: String
    var startAt: Date
    var endAt: Date?
    var payload: [String: JSONValue] = [:]
    var source: String = "tap"
    var updatedAt: Date
    var deletedAt: Date?
    /// A sleep's plan row as it was when the sleep started (or was linked), kept by the server after later plans drop the row. Read
    /// only: the server's field, never sent in a write.
    var plannedRow: PlanRow? = nil
    /// The family member who logged it (lower-cased), or nil: unknown, or logged without a member. Read only: never sent back.
    var memberId: String?
    /// LUL-112: "auto" when the server closed this sleep because a later one started. Read only: never sent back; editing the end removes it.
    var endedBy: String? = nil

    var start: Date { get { startAt } set { startAt = newValue } }
    var end: Date? { get { endAt } set { endAt = newValue } }
    var deleted: Bool {
        get { deletedAt != nil }
        set { deletedAt = newValue ? (deletedAt ?? updatedAt) : nil }
    }

    init(id: String = UUID().uuidString, type: String, start: Date, end: Date? = nil,
         payload: [String: JSONValue] = [:], source: String = "tap", updatedAt: Date = Date(), deleted: Bool = false, memberId: String? = nil) {
        self.id = id.lowercased(); self.type = type; self.startAt = start; self.endAt = end
        self.payload = payload; self.source = source; self.updatedAt = updatedAt
        self.deletedAt = deleted ? updatedAt : nil
        self.memberId = memberId?.lowercased()
    }

    private enum CodingKeys: String, CodingKey { case id, type, startAt, endAt, payload, source, updatedAt, deletedAt, plannedRow, memberId, endedBy }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id).lowercased()
        type = try c.decode(String.self, forKey: .type)
        startAt = try c.decode(Date.self, forKey: .startAt)
        endAt = try c.decodeIfPresent(Date.self, forKey: .endAt)
        payload = try c.decodeIfPresent([String: JSONValue].self, forKey: .payload) ?? [:]
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "tap"
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? startAt
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        plannedRow = try? c.decodeIfPresent(PlanRow.self, forKey: .plannedRow)
        memberId = (try? c.decodeIfPresent(String.self, forKey: .memberId))?.lowercased()
        endedBy = try? c.decodeIfPresent(String.self, forKey: .endedBy)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        try c.encode(startAt, forKey: .startAt)
        try c.encodeIfPresent(endAt, forKey: .endAt)
        try c.encode(payload, forKey: .payload)
        try c.encode(source, forKey: .source)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
    }

    /// A payload text field, or nil.
    func text(_ key: String) -> String? { payload[key]?.stringValue }

    /// An event saved by an older build: upper-case id, `breast`/`bottle`, string-only payloads.
    /// Safe to call on a current event; it returns the same event.
    func migratedFromLegacy() -> EventDTO {
        var e = self
        e.id = id.lowercased()
        func take(_ k: String) -> String? { let v = e.payload[k]?.stringValue; e.payload[k] = nil; return v }
        switch type {
        case "breast":
            e.type = EventKind.breast
            if let side = take("side") { e.payload["sides"] = side == "both" ? ["left", "right"] : [.string(side)] }
        case "bottle":
            e.type = EventKind.bottle
            if let ml = take("ml"), let n = Double(ml) { e.payload["offeredMl"] = .number(n); e.payload["takenMl"] = .number(n) }
            if let milk = e.payload["milk"]?.stringValue, milk == "breast milk" { e.payload["milk"] = "breast_milk" }
            if take("instant") == "1", e.endAt == nil { e.endAt = e.startAt }
        default: break
        }
        if e.type == EventKind.bottle, e.payload["instant"] != nil { _ = take("instant") }
        if e.type == EventKind.status, let s = take("status") { e.payload["kind"] = .string(s) }
        if e.type == EventKind.decision, let d = take("decisionId") { e.payload["promptId"] = .string(d) }
        return e
    }

    /// LUL-126: when the baby last woke — the later of the last non-deleted ended sleep's `end`
    /// (`<= now + clockSkew`) and any non-deleted `day_start` (`<= now + clockSkew`).
    /// Returns `nil` when `requireAwake` is true and a non-deleted sleep is still running at `now + clockSkew`.
    static func lastWake(in events: [EventDTO], now: Date, clockSkew: TimeInterval = 0, requireAwake: Bool = false) -> Date? {
        let cutoff = now.addingTimeInterval(clockSkew)
        var lastSleepEnd: Date?
        var lastDayStart: Date?
        for e in events where !e.deleted {
            if e.type == EventKind.sleep, e.startAt <= cutoff {
                if let end = e.endAt, end <= cutoff {
                    if lastSleepEnd.map({ end > $0 }) ?? true { lastSleepEnd = end }
                } else if requireAwake {
                    return nil
                }
            } else if e.type == EventKind.dayStart, e.startAt <= cutoff {
                if lastDayStart.map({ e.startAt > $0 }) ?? true { lastDayStart = e.startAt }
            }
        }
        switch (lastSleepEnd, lastDayStart) {
        case (let s?, let d?): return max(s, d)
        case (let s?, nil): return s
        case (nil, let d?): return d
        case (nil, nil): return nil
        }
    }

    /// LUL-127: whether a sleep started as night sleep, matching the server's `startedAsNight`
    /// (`server/lib/events/open-sleep.ts`) and `opensNightByClock` (`server/lib/planner/night.ts`).
    /// Judged strictly by the sleep's own plan row (or `plannedRow`) and start time — never by `now` or `home.isNight`.
    static func startedAsNight(_ sleep: EventDTO, rows: [PlanRow], calendar: Calendar) -> Bool {
        let row = rows.first {
            ($0.kind == PlanKind.nap || $0.kind == PlanKind.bedtime) && $0.sleepEventId?.lowercased() == sleep.id.lowercased()
        } ?? sleep.plannedRow.flatMap { $0.kind == PlanKind.nap || $0.kind == PlanKind.bedtime ? $0 : nil }
        if let row { return row.kind == PlanKind.bedtime }
        return opensNightByClock(start: sleep.startAt, rows: rows, calendar: calendar)
    }

    /// Server `opensNightByClock` (`server/lib/planner/night.ts`):
    /// 1. `start < 05:00` or `start >= 20:00` local time -> night regardless of plan rows.
    /// 2. With a bedtime row for tonight (`likely` in `[noon of start's day, next 05:00)`): `start >= bedtime - 75 min`.
    /// 3. Without one: `start >= 18:30` local time.
    static func opensNightByClock(start: Date, rows: [PlanRow], calendar: Calendar) -> Bool {
        let comps = calendar.dateComponents([.hour, .minute], from: start)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        if hour < 5 || hour >= 20 { return true }
        let day = calendar.startOfDay(for: start)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day.addingTimeInterval(12 * 3600)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(24 * 3600)
        let morning = calendar.date(bySettingHour: 5, minute: 0, second: 0, of: nextDay) ?? nextDay.addingTimeInterval(5 * 3600)
        let tonight = rows.filter { $0.kind == PlanKind.bedtime && $0.likely >= noon && $0.likely < morning }
        if tonight.isEmpty {
            return hour * 60 + minute >= 18 * 60 + 30
        }
        return tonight.contains { start >= $0.likely.addingTimeInterval(-75 * 60) }
    }
}

nonisolated struct LadderStep: Codable, Hashable {
    var fromMin: Int
    var toMin: Int?
    var effort: String
    var steps: [String]
    var limitMin: Int?
    var then: String
}

nonisolated struct Gradient: Codable, Hashable {
    var cueFrom: Date?
    var idealDown: Date?
    var mustDownBy: Date?
    var canWakeFrom: Date?
    var shouldWakeBy: Date?
    var mustWakeBy: Date?
    var ladder: [LadderStep] = []

    init(cueFrom: Date? = nil, idealDown: Date? = nil, mustDownBy: Date? = nil, canWakeFrom: Date? = nil,
         shouldWakeBy: Date? = nil, mustWakeBy: Date? = nil, ladder: [LadderStep] = []) {
        self.cueFrom = cueFrom; self.idealDown = idealDown; self.mustDownBy = mustDownBy
        self.canWakeFrom = canWakeFrom; self.shouldWakeBy = shouldWakeBy; self.mustWakeBy = mustWakeBy
        self.ladder = ladder
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cueFrom = try c.decodeIfPresent(Date.self, forKey: .cueFrom)
        idealDown = try c.decodeIfPresent(Date.self, forKey: .idealDown)
        mustDownBy = try c.decodeIfPresent(Date.self, forKey: .mustDownBy)
        canWakeFrom = try c.decodeIfPresent(Date.self, forKey: .canWakeFrom)
        shouldWakeBy = try c.decodeIfPresent(Date.self, forKey: .shouldWakeBy)
        mustWakeBy = try c.decodeIfPresent(Date.self, forKey: .mustWakeBy)
        ladder = try c.decodeIfPresent([LadderStep].self, forKey: .ladder) ?? []
    }

    func shifted(by delta: TimeInterval) -> Gradient {
        func s(_ d: Date?) -> Date? { d?.addingTimeInterval(delta) }
        return Gradient(cueFrom: s(cueFrom), idealDown: s(idealDown), mustDownBy: s(mustDownBy),
                        canWakeFrom: s(canWakeFrom), shouldWakeBy: s(shouldWakeBy), mustWakeBy: s(mustWakeBy), ladder: ladder)
    }
}

nonisolated enum PlanKind {
    static let nap = "nap", bedtime = "bedtime", dreamFeed = "dream_feed"
    /// A predicted milk feed (day or night).
    static let feed = "feed"
}

nonisolated struct PlanRow: Codable, Identifiable, Hashable {
    var id: String
    var kind: String
    var earliest: Date
    var likely: Date
    var latest: Date
    var hardLimit: Date?
    var why: String?
    var gradient: Gradient?
    /// The logged sleep this row is, once it has started (set by the planner). Matches a sleep to its row better
    /// than the clock does when two rows are close.
    var sleepEventId: String?
    /// "low", "medium" or "high".
    var confidence: String?
    /// A dream feed's or a predicted bottle's amount, as a range.
    var volumeMl: VolumeRange?
    /// A predicted feed's method: "bottle" or "breast" (optional).
    var method: String? = nil
    /// A predicted feed whose time passed with nothing logged: the server pins `likely` to now ("Feed now").
    var dueNow: Bool? = nil
    /// LUL-64: when a predicted feed was first due, set once when the server promoted it to "Feed now" (its `likely` then moves on).
    var dueAt: Date? = nil

    var isSleep: Bool { kind == PlanKind.nap || kind == PlanKind.bedtime }
    /// When a predicted feed was due: its first due time (`dueAt`), else its likely time (the server's `feedDueOf`).
    var feedDue: Date { dueAt ?? likely }

    func shifted(by delta: TimeInterval) -> PlanRow {
        var r = self
        r.earliest = earliest.addingTimeInterval(delta)
        r.likely = likely.addingTimeInterval(delta)
        r.latest = latest.addingTimeInterval(delta)
        r.hardLimit = hardLimit?.addingTimeInterval(delta)
        r.gradient = gradient?.shifted(by: delta)
        return r
    }
}

/// `volumeMl` of a plan row: `{ min, max }` in millilitres.
nonisolated struct VolumeRange: Codable, Hashable {
    var min: Double
    var max: Double

    init(min: Double, max: Double) { self.min = min; self.max = max }

    /// A bad shape is not an error here: the caller reads it with `try?` and shows no amount.
    init(from decoder: Decoder) throws {
        if let n = try? decoder.singleValueContainer().decode(Double.self) { min = n; max = n; return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lo = try c.decode(Double.self, forKey: .min), hi = try c.decode(Double.self, forKey: .max)
        min = Swift.min(lo, hi); max = Swift.max(lo, hi)
    }
    private enum CodingKeys: String, CodingKey { case min, max }
}

nonisolated extension PlanRow {
    /// The times and the kind must be there. Every other field is optional and read leniently: a field with an
    /// unexpected shape is dropped, not an error, so one odd field never loses a whole update.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        earliest = try c.decode(Date.self, forKey: .earliest)
        likely = try c.decode(Date.self, forKey: .likely)
        latest = try c.decode(Date.self, forKey: .latest)
        hardLimit = try? c.decodeIfPresent(Date.self, forKey: .hardLimit)
        why = try? c.decodeIfPresent(String.self, forKey: .why)
        gradient = try? c.decodeIfPresent(Gradient.self, forKey: .gradient)
        sleepEventId = try? c.decodeIfPresent(String.self, forKey: .sleepEventId)
        confidence = try? c.decodeIfPresent(String.self, forKey: .confidence)
        volumeMl = try? c.decodeIfPresent(VolumeRange.self, forKey: .volumeMl)
        method = try? c.decodeIfPresent(String.self, forKey: .method)
        dueNow = try? c.decodeIfPresent(Bool.self, forKey: .dueNow)
        dueAt = try? c.decodeIfPresent(Date.self, forKey: .dueAt)
    }
}

/// Decodes to `nil` instead of throwing, so a row that does not decode is left out of its list.
private struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T.init(from: decoder) }
}

struct PlanDTO: Codable, Hashable {
    var rows: [PlanRow]
    var dayStart: Date?
    /// fresh, shifted or flagged
    var status: String = "fresh"
    /// Why the plan is flagged (only when `status` is "flagged").
    var note: String?
    var createdAt: Date
    /// The night, as the model and the server decided it: open while it has no `endedAt`. `nightKnown` is false for a server
    /// that does not send the field (it is always present, as an object or null, on a server that does).
    var night: NightDTO?
    var nightKnown = false
    /// The event-log revision the planner had seen when it made this plan; nil from a server that does not send it.
    var logRev: Int?
    /// LUL-110: the server thinks a sleep was not logged since `lastWakeAt`. Absent from an older server, or when the time is unreadable.
    var likelyUnloggedSleep: LikelyUnloggedSleepDTO?

    init(rows: [PlanRow], dayStart: Date? = nil, status: String = "fresh", note: String? = nil, createdAt: Date = Date(),
         night: NightDTO? = nil, nightKnown: Bool = false) {
        self.rows = rows; self.dayStart = dayStart; self.status = status; self.note = note; self.createdAt = createdAt
        self.night = night; self.nightKnown = nightKnown || night != nil
    }

    private enum CodingKeys: String, CodingKey { case rows, dayStart, status, note, createdAt, night, nightKnown, logRev, likelyUnloggedSleep }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = try c.decode([Lossy<PlanRow>].self, forKey: .rows).compactMap(\.value)
        dayStart = try? c.decodeIfPresent(Date.self, forKey: .dayStart)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "fresh"
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        // present (an object or null) on a server that has the night; the phone's own copy also says so with `nightKnown`
        night = try? c.decodeIfPresent(NightDTO.self, forKey: .night)
        let nullNight = c.contains(.night) && ((try? c.decodeNil(forKey: .night)) ?? false)   // an unreadable object is not a statement
        logRev = try? c.decodeIfPresent(Int.self, forKey: .logRev)
        likelyUnloggedSleep = try? c.decodeIfPresent(LikelyUnloggedSleepDTO.self, forKey: .likelyUnloggedSleep)   // unreadable = absent
        nightKnown = night != nil || nullNight || ((try? c.decodeIfPresent(Bool.self, forKey: .nightKnown)) ?? false)
    }
}

/// `plan.likelyUnloggedSleep`: `{ lastWakeAt }`.
struct LikelyUnloggedSleepDTO: Codable, Hashable {
    var lastWakeAt: Date
}

/// `plan.night`: the sleep that opened the night, when it began, and when the night ended (absent while it is open).
nonisolated struct NightDTO: Codable, Hashable {
    var sleepEventId: String
    var startedAt: Date
    var endedAt: Date?
    var isOpen: Bool { endedAt == nil }
}

struct DecisionAction: Codable, Hashable, Identifiable {
    var id: String
    var label: String
    /// waking_now, ten_more, let_sleep, putting_down, not_tired, feeding, skip
    var choice: String
}

struct DecisionDTO: Codable, Hashable, Identifiable {
    var id: String
    var text: String
    var actions: [DecisionAction]
    var deadline: Date?
    /// LUL-74/75: the plan time the card is about, when it has one. The server writes the times of `text` in the hour cycle the app
    /// sends; a time the app draws itself goes through `pointAtText`.
    var pointAt: Date?

    /// The card's time, by the shared helper: "4:55 PM", or "16:55" on a 24-hour device.
    func pointAtText(calendar: Calendar = .current) -> String? { pointAt.map { Fmt.time($0, calendar: calendar) } }
}

struct QuestionItem: Codable, Hashable, Identifiable {
    var id: String
    var text: String
    var options: [String]
    var allowText: Bool = false

    init(id: String, text: String, options: [String], allowText: Bool = false) {
        self.id = id; self.text = text; self.options = options; self.allowText = allowText
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        options = try c.decodeIfPresent([String].self, forKey: .options) ?? []
        allowText = try c.decodeIfPresent(Bool.self, forKey: .allowText) ?? false
    }
}

struct QuestionDTO: Codable, Hashable, Identifiable {
    var id: String
    var items: [QuestionItem]
    var askedAt: Date
    var expiresAt: Date
}

struct QuestionAnswer: Codable, Hashable {
    var itemId: String
    var option: String?
    var text: String?
    var skipped: Bool
}

/// LUL-83: what an update says about the Home status line. The server sends `"statusLine": null` when it clears the line
/// (LUL-82), so a key that is there and null is not the same as a key that is missing.
nonisolated enum StatusLineChange: Hashable, Sendable {
    /// The key is missing (or has an unexpected shape): the line on screen stays.
    case unchanged
    /// `"statusLine": null`: no line.
    case clear
    case set(String)

    /// The line after this change, from the one shown now.
    func applied(to current: String?) -> String? {
        switch self {
        case .unchanged: current
        case .clear: nil
        case .set(let s): s
        }
    }
}

/// What the server returns after an event, a chat turn or a question answer.
struct PlanUpdate: Codable, Hashable {
    var plan: PlanDTO?
    /// What this update does to the status line (missing key, null, or a line).
    var statusLineChange: StatusLineChange
    var decision: DecisionDTO?
    var question: QuestionDTO?
    var activeStatuses: [String]?
    /// Set while one more model call is scheduled or running (the server's debounce window): a pull of
    /// `GET /api/plan` a few seconds after this time gets that plan.
    var replanAt: Date?

    /// The line this update carries, if any: nil both when the key is missing and when it clears the line (see `statusLineChange`).
    /// Setting nil means "unchanged".
    var statusLine: String? {
        get { if case .set(let s) = statusLineChange { s } else { nil } }
        set { statusLineChange = newValue.map(StatusLineChange.set) ?? .unchanged }
    }

    init(plan: PlanDTO? = nil, statusLine: String? = nil, decision: DecisionDTO? = nil, question: QuestionDTO? = nil,
         activeStatuses: [String]? = nil, replanAt: Date? = nil) {
        self.plan = plan; self.statusLineChange = statusLine.map(StatusLineChange.set) ?? .unchanged
        self.decision = decision; self.question = question
        self.activeStatuses = activeStatuses; self.replanAt = replanAt
    }

    enum CodingKeys: String, CodingKey { case plan, statusLine, decision, question, activeStatuses, replanAt }

    /// Every field is optional and read leniently: one field with an unexpected shape is dropped, the rest is kept.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan = try? c.decodeIfPresent(PlanDTO.self, forKey: .plan)
        if !c.contains(.statusLine) { statusLineChange = .unchanged }
        else if (try? c.decodeNil(forKey: .statusLine)) == true { statusLineChange = .clear }
        else { statusLineChange = (try? c.decode(String.self, forKey: .statusLine)).map(StatusLineChange.set) ?? .unchanged }
        decision = try? c.decodeIfPresent(DecisionDTO.self, forKey: .decision)
        question = try? c.decodeIfPresent(QuestionDTO.self, forKey: .question)
        activeStatuses = try? c.decodeIfPresent([String].self, forKey: .activeStatuses)
        replanAt = try? c.decodeIfPresent(Date.self, forKey: .replanAt)
    }

    /// A cleared line is written as an explicit null, so it stays a clear when read back (the watch's snapshot, the phone's cache).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(plan, forKey: .plan)
        switch statusLineChange {
        case .unchanged: break
        case .clear: try c.encodeNil(forKey: .statusLine)
        case .set(let s): try c.encode(s, forKey: .statusLine)
        }
        try c.encodeIfPresent(decision, forKey: .decision)
        try c.encodeIfPresent(question, forKey: .question)
        try c.encodeIfPresent(activeStatuses, forKey: .activeStatuses)
        try c.encodeIfPresent(replanAt, forKey: .replanAt)
    }
}

/// One page of `GET /api/sync`. `update` and `serverTime` are the planner's proposed additions (ios/API.md):
/// the server does not send them yet, and the app then shows events with no plan.
struct SyncPage: Decodable {
    var events: [EventDTO]
    var cursor: String
    var hasMore: Bool
    var update: PlanUpdate?
    var serverTime: Date?
    var baby: BabyDTO?
    /// LUL-34: the family block of the answer (only its volume unit is read). Absent on an older server.
    var family: FamilyInfoDTO?

    init(events: [EventDTO], cursor: String, hasMore: Bool, update: PlanUpdate? = nil, serverTime: Date? = nil, baby: BabyDTO? = nil, family: FamilyInfoDTO? = nil) {
        self.events = events; self.cursor = cursor; self.hasMore = hasMore; self.update = update; self.serverTime = serverTime; self.baby = baby; self.family = family
    }
}

/// LUL-34: the `family` block of `POST /api/auth/apple` and `GET /api/sync`. Only the volume unit is read; an unknown or missing
/// value is nil (the family keeps what it had, `ml` at first).
struct FamilyInfoDTO: Decodable, Equatable {
    var volumeUnit: VolumeUnit?
    init(volumeUnit: VolumeUnit? = nil) { self.volumeUnit = volumeUnit }
    private enum CodingKeys: String, CodingKey { case volumeUnit }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volumeUnit = VolumeUnit.parse(try? c.decodeIfPresent(String.self, forKey: .volumeUnit))
    }
}

/// The result for one event of `POST /api/events`.
struct PushResult: Decodable {
    /// `unknown` is a status this build does not know: the write is kept, not treated as stored.
    enum Status: String, Decodable {
        case created, unchanged, updated, stale, rejected, unknown
        init(from decoder: Decoder) throws {
            let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
            self = Status(rawValue: raw) ?? .unknown
        }
    }
    struct Failure: Decodable, Equatable { var code: String; var message: String? }
    var id: String
    var status: Status
    /// The stored event, for every status except `rejected`.
    var event: EventDTO?
    var error: Failure?
    /// The event-log revision this write produced.
    var rev: Int?

    init(id: String, status: Status, event: EventDTO? = nil, error: Failure? = nil, rev: Int? = nil) {
        self.id = id.lowercased(); self.status = status; self.event = event; self.error = error; self.rev = rev
    }

    private enum CodingKeys: String, CodingKey { case id, status, event, error }
    private struct Rev: Decodable { var rev: Int? }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id).lowercased()
        status = try c.decode(Status.self, forKey: .status)
        event = try? c.decodeIfPresent(EventDTO.self, forKey: .event)
        error = try? c.decodeIfPresent(Failure.self, forKey: .error)
        rev = (try? c.decode(Rev.self, forKey: .event))?.rev
    }
}

struct PushResponse: Decodable {
    var results: [PushResult]
    /// The planner's proposed addition: the plan after these events.
    var update: PlanUpdate?
    /// Whether a follow-up re-plan is still pending.
    var replanPending: Bool?
}

/// `DELETE /api/events/:id` and `PATCH /api/events/:id` answer `{ event }`.
struct EventResponse: Decodable {
    var event: EventDTO
    var update: PlanUpdate?
    /// The event-log revision this write produced: `event.rev` (absent from a server that does not send it).
    var rev: Int?
    /// PATCH and DELETE: whether a follow-up re-plan is still pending.
    var replanPending: Bool?

    init(event: EventDTO, update: PlanUpdate? = nil, rev: Int? = nil, replanPending: Bool? = nil) {
        self.event = event; self.update = update; self.rev = rev; self.replanPending = replanPending
    }
    private enum CodingKeys: String, CodingKey { case event, update, replanPending }
    private struct Rev: Decodable { var rev: Int? }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        event = try c.decode(EventDTO.self, forKey: .event)
        update = try c.decodeIfPresent(PlanUpdate.self, forKey: .update)
        replanPending = try? c.decodeIfPresent(Bool.self, forKey: .replanPending)
        rev = (try? c.decode(Rev.self, forKey: .event))?.rev
    }
}
typealias DeleteResponse = EventResponse

struct UndoOp: Codable, Hashable {
    /// "delete" removes `eventId`; "restore" puts `event` back.
    var op: String
    var eventId: String?
    var event: EventDTO?
}

/// Where the words that triggered a doctor line were given (LUL-86, `safetyOrigin`), and where the app shows a question it answers
/// (`X-Lull-Surface`, `home` or `chat`). Home shows a doctor banner only for `home`, onboarding only for `onboarding`; the chat shows
/// every doctor line.
enum DoctorLineOrigin: String, Codable, Hashable {
    case home, chat, onboarding
}

struct ChatMessageDTO: Codable, Identifiable, Hashable {
    var id: String
    /// parent, model, work, receipt, question
    var kind: String
    var text: String
    var createdAt: Date
    var undo: UndoOp?
    var question: QuestionDTO?
    var undone: Bool = false
    /// "doctor" marks the "call your doctor" line the planner adds when what the parent wrote or answered matches an
    /// escalation rule (fever, not feeding, fewer wet diapers, hard to wake).
    var safety: String?
    /// On a doctor line: where its trigger was given, as the server sent it (`home`, `chat`, `onboarding`); nil on a line stored
    /// before LUL-86. Kept as a string so the cache keeps a value this build does not know.
    var safetyOrigin: String? = nil
    /// On a reply: the follow-up the server suggested with it (see `ChatTurn.suggestion`).
    var suggestion: String?
    /// On a parent message: who sent it (lower-cased, as `EventDTO.memberId`); nil on an older server.
    var memberId: String? = nil

    var isDoctorLine: Bool { safety == "doctor" }
    /// Where this doctor line's trigger was given; nil for any other message, an untagged line or an unknown value (chat only).
    var doctorOrigin: DoctorLineOrigin? { isDoctorLine ? safetyOrigin.flatMap(DoctorLineOrigin.init(rawValue:)) : nil }

    init(id: String = UUID().uuidString, kind: String, text: String, createdAt: Date = Date(),
         undo: UndoOp? = nil, question: QuestionDTO? = nil, undone: Bool = false, safety: String? = nil, safetyOrigin: String? = nil, memberId: String? = nil) {
        self.memberId = memberId; self.safetyOrigin = safetyOrigin
        self.id = id; self.kind = kind; self.text = text; self.createdAt = createdAt
        self.undo = undo; self.question = question; self.undone = undone; self.safety = safety
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        undo = try c.decodeIfPresent(UndoOp.self, forKey: .undo)
        question = try c.decodeIfPresent(QuestionDTO.self, forKey: .question)
        undone = try c.decodeIfPresent(Bool.self, forKey: .undone) ?? false
        safety = try c.decodeIfPresent(String.self, forKey: .safety)
        safetyOrigin = try c.decodeIfPresent(String.self, forKey: .safetyOrigin)
        suggestion = try c.decodeIfPresent(String.self, forKey: .suggestion)
        memberId = try c.decodeIfPresent(String.self, forKey: .memberId)?.lowercased()
    }
}

struct ChatTurn: Codable {
    var messages: [ChatMessageDTO]
    var update: PlanUpdate?
    /// Events the model wrote in this turn, so the cache matches the server at once.
    var events: [EventDTO]?
    /// One follow-up the parent may want to ask next, shown as a chip above the composer; absent on an older server.
    var suggestion: String?
}

/// `GET /chat`: the thread (a bare `ChatMessage[]`, or `{ messages, suggestion? }`) and the latest suggestion.
struct ChatHistoryDTO: Decodable {
    var messages: [ChatMessageDTO]
    var suggestion: String?

    init(messages: [ChatMessageDTO], suggestion: String? = nil) {
        self.messages = messages
        self.suggestion = suggestion ?? Self.latest(in: messages)
    }
    init(from decoder: Decoder) throws {
        struct Object: Decodable { var messages: [ChatMessageDTO]; var suggestion: String? }
        if let list = try? [ChatMessageDTO](from: decoder) { self.init(messages: list); return }
        let o = try Object(from: decoder)
        self.init(messages: o.messages, suggestion: o.suggestion)
    }

    /// The last turn's suggestion: the server keeps it on that turn's model row, so a question card after it (same turn) changes
    /// nothing. The last turn is what follows the last parent message (all of `messages` when there is none, as in a `ChatTurn`); its
    /// newest model row decides, so a later reply without one means none (never an older turn's).
    static func latest(in messages: [ChatMessageDTO]) -> String? {
        let turn = messages.lastIndex { $0.kind == "parent" }.map { messages[($0 + 1)...] } ?? messages[...]
        return turn.last { $0.kind == "model" }?.suggestion
    }
}

struct ModelChoice: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

/// One row of `GET /api/models`: a model that can call tools. Prices are USD per million tokens (0 is free, null is not known).
struct ModelInfo: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var provider: String
    var contextLength: Int?
    var promptUsdPerMillion: Double?
    var completionUsdPerMillion: Double?
    var recommended: Bool

    init(id: String, name: String, provider: String, contextLength: Int? = nil, promptUsdPerMillion: Double? = nil,
         completionUsdPerMillion: Double? = nil, recommended: Bool = false) {
        self.id = id; self.name = name; self.provider = provider; self.contextLength = contextLength
        self.promptUsdPerMillion = promptUsdPerMillion; self.completionUsdPerMillion = completionUsdPerMillion; self.recommended = recommended
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? id
        provider = (try? c.decode(String.self, forKey: .provider)) ?? String(id.split(separator: "/").first ?? "")
        contextLength = try? c.decodeIfPresent(Int.self, forKey: .contextLength)
        promptUsdPerMillion = try? c.decodeIfPresent(Double.self, forKey: .promptUsdPerMillion)
        completionUsdPerMillion = try? c.decodeIfPresent(Double.self, forKey: .completionUsdPerMillion)
        recommended = (try? c.decodeIfPresent(Bool.self, forKey: .recommended)) ?? false
    }
}

struct ModelsResponse: Decodable {
    var models: [ModelInfo]
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try c.decode([Lossy<ModelInfo>].self, forKey: .models).compactMap(\.value)
    }
    private enum CodingKeys: String, CodingKey { case models }
}

struct SettingsDTO: Codable, Hashable {
    var keyMasked: String?
    var hasOpenRouterKey: Bool? = nil
    var creditLeftUsd: Double?
    var model: String?
    var reasoning: String?
    var todayCostUsd: Double?
    var toolSupport: Bool?
    var shortlist: [ModelChoice]
    /// true: OpenRouter lists the model; false: it dropped it; absent: the server does not know yet.
    var modelListed: Bool?
    /// LUL-7: Standard / Pro owner opted in to the family's own OpenRouter key. Absent on older servers.
    var preferByok: Bool? = nil
    /// LUL-34: the family's volume unit. Absent on an older server.
    var volumeUnit: VolumeUnit? = nil

    init(keyMasked: String? = nil, hasOpenRouterKey: Bool? = nil, creditLeftUsd: Double? = nil, model: String? = nil,
         reasoning: String? = nil, todayCostUsd: Double? = nil, toolSupport: Bool? = nil,
         shortlist: [ModelChoice] = [], modelListed: Bool? = nil, preferByok: Bool? = nil, volumeUnit: VolumeUnit? = nil) {
        self.keyMasked = keyMasked
        self.hasOpenRouterKey = hasOpenRouterKey
        self.creditLeftUsd = creditLeftUsd
        self.model = model
        self.reasoning = reasoning
        self.todayCostUsd = todayCostUsd
        self.toolSupport = toolSupport
        self.shortlist = shortlist
        self.modelListed = modelListed
        self.preferByok = preferByok
        self.volumeUnit = volumeUnit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyMasked = try c.decodeIfPresent(String.self, forKey: .keyMasked)
        hasOpenRouterKey = try c.decodeIfPresent(Bool.self, forKey: .hasOpenRouterKey)
        creditLeftUsd = try c.decodeIfPresent(Double.self, forKey: .creditLeftUsd)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        todayCostUsd = try c.decodeIfPresent(Double.self, forKey: .todayCostUsd)
        toolSupport = try c.decodeIfPresent(Bool.self, forKey: .toolSupport)
        shortlist = (try? c.decodeIfPresent([ModelChoice].self, forKey: .shortlist)) ?? []
        modelListed = try c.decodeIfPresent(Bool.self, forKey: .modelListed)
        preferByok = try c.decodeIfPresent(Bool.self, forKey: .preferByok)
        volumeUnit = VolumeUnit.parse(try? c.decodeIfPresent(String.self, forKey: .volumeUnit))
    }

    /// What to tell the parent about the model in use, or nothing. A dropped model is not described as one that cannot call tools.
    var modelNote: String? {
        if modelListed == false { return "This model is no longer offered. Choose another one." }
        if toolSupport == false { return "This model may not support tool calls. Plans can fail." }
        return nil
    }
}

struct DebugCall: Codable, Identifiable, Hashable {
    var id: String
    var createdAt: Date
    var purpose: String
    var model: String?
    var reasoning: String? = nil
    var totalTokens: Int?
    var costUsd: Double?
    var latencyMs: Int?
    var outcome: String
    var tools: [String]?
    /// The server's validation notes ("idle_timeout" or "total_timeout" on a timeout, dropped rows, ...; "; " between notes). Nil on older calls.
    var validation: String? = nil
    /// Prompt tokens read from the provider's cache, and written to it (server #174); nil on older servers and providers that do not say.
    var cachedTokens: Int? = nil
    var cacheWriteTokens: Int? = nil
    var billingMode: String? = nil
    /// LUL-68: the planner turn the call belongs to, its step in that turn (1, 2, ...) and why it was retried ("bounds", "repair",
    /// "leak", "read", "unknown_tool"). Nil on older servers and on calls logged before turn ids.
    var turnId: String? = nil
    var step: Int? = nil
    var retryReason: String? = nil
}

/// One planner turn of `GET /debug/calls?group=turn` (LUL-68): its calls, with their tokens, cost and time summed by the server.
/// `label` is ready to show ("Plan", or "Plan · 2 model calls (correction: feed inside nap)"). The sums are nil when no call has
/// them; `costUsd` and `estimated` are absent on a redacted (managed) turn.
struct DebugTurn: Codable, Identifiable, Hashable {
    var turnId: String
    var createdAt: Date
    var purpose: String
    var label: String
    var callCount: Int
    var retryReasons: [String]?
    var totalTokens: Int?
    var cachedTokens: Int?
    var cacheWriteTokens: Int?
    var costUsd: Double?
    var estimated: Bool?
    var latencyMs: Int?
    var outcome: String
    var calls: [DebugCall]
    var id: String { turnId }
}

/// The answer of `GET /debug/calls?group=turn`: newest turn first.
struct DebugTurns: Codable {
    var turns: [DebugTurn]
}

/// The baby's profile (`baby` in the sign-in and sync answers, and the answer of `PATCH /api/baby`).
/// `birthDate` and `dueDate` are calendar days, `YYYY-MM-DD`. A new account has an empty profile (`name` is nil).
/// Whether the parent is up for a dream feed: "open" (Lull may plan one if it helps), "off" (no), or not set (nil).
enum DreamFeed: String, Codable, CaseIterable, Hashable { case open, off }

struct BabyDTO: Codable, Equatable, Hashable {
    var id: String
    var name: String?
    var birthDate: String?
    var dueDate: String?
    var feedingTypes: [String]
    /// "he", "she" or "they"; nil until chosen (the text then says "they").
    var pronoun: String?
    /// The baby's colour slot (0–7): given when the baby is made and kept when a sibling is removed. Nil from an older server.
    var colorIndex: Int?
    /// The dream feed setting (`PATCH /baby`): nil when not set, and from an older server.
    var dreamFeed: DreamFeed?

    init(id: String, name: String?, birthDate: String?, dueDate: String?, feedingTypes: [String], pronoun: String? = nil, colorIndex: Int? = nil,
         dreamFeed: DreamFeed? = nil) {
        self.id = id; self.name = name; self.birthDate = birthDate; self.dueDate = dueDate; self.feedingTypes = feedingTypes; self.pronoun = pronoun
        self.colorIndex = colorIndex; self.dreamFeed = dreamFeed
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        birthDate = try c.decodeIfPresent(String.self, forKey: .birthDate)
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
        feedingTypes = try c.decodeIfPresent([String].self, forKey: .feedingTypes) ?? []
        pronoun = (try? c.decodeIfPresent(String.self, forKey: .pronoun)).flatMap { Pronoun(raw: $0) }?.rawValue
        colorIndex = try? c.decodeIfPresent(Int.self, forKey: .colorIndex)
        dreamFeed = (try? c.decodeIfPresent(String.self, forKey: .dreamFeed)).flatMap { DreamFeed(rawValue: $0) }
    }
}

/// Body of `PATCH /api/baby`. `dueDate` is null when there is none.
struct BabyFields: Encodable, Equatable {
    var name: String
    var birthDate: String
    var dueDate: String?
    var feedingTypes: [String]
    var pronoun: Pronoun?
    /// Sent only when the dream feed switch was changed ("open" or "off"); left out otherwise: an older server would refuse the key.
    var dreamFeed: DreamFeed? = nil

    private enum CodingKeys: String, CodingKey { case name, birthDate, dueDate, feedingTypes, pronoun, dreamFeed }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name); try c.encode(birthDate, forKey: .birthDate)
        // Null clears a due date saved earlier; the server's schema takes it.
        try c.encode(dueDate, forKey: .dueDate); try c.encode(feedingTypes, forKey: .feedingTypes)
        try c.encodeIfPresent(pronoun, forKey: .pronoun)
        if let dreamFeed { try c.encode(dreamFeed, forKey: .dreamFeed) }
    }
}

/// A baby PATCH's answer: the baby, and `replanAt` when the change makes the server plan again (the Dream feed switch, server #180; an
/// older server never sends it).
struct BabyResponse: Decodable {
    var baby: BabyDTO
    var replanAt: Date? = nil
}

/// A saved baby, and when the plan the change asked for will be ready (`replanAt`), if it asked for one.
struct BabySaved: Equatable {
    var baby: BabyDTO
    var replanAt: Date? = nil
}

/// The part of the `POST /api/auth/apple` answer the app uses: the device token, `member.id`, and the baby
/// (an empty profile means the account is new and onboarding starts).
struct SessionDTO: Decodable {
    var token: String
    var memberId: String?
    var created: Bool?
    var baby: BabyDTO?
    var family: FamilyInfoDTO?

    init(token: String, memberId: String?, created: Bool? = nil, baby: BabyDTO? = nil, family: FamilyInfoDTO? = nil) {
        self.token = token; self.memberId = memberId; self.created = created; self.baby = baby; self.family = family
    }

    private enum CodingKeys: String, CodingKey { case token, member, created, baby, family }
    private struct Member: Decodable { var id: String }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(String.self, forKey: .token)
        memberId = try c.decodeIfPresent(Member.self, forKey: .member)?.id
        created = try c.decodeIfPresent(Bool.self, forKey: .created)
        baby = try c.decodeIfPresent(BabyDTO.self, forKey: .baby)
        family = try? c.decodeIfPresent(FamilyInfoDTO.self, forKey: .family)
    }
}

enum LullJSON {
    /// A time as the server wants it: ISO 8601 with milliseconds, so two edits in one second do not tie.
    static func string(_ d: Date) -> String { isoFrac.string(from: d) }
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { d, enc in
            var c = enc.singleValueContainer()
            try c.encode(isoFrac.string(from: d))
        }
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let d = isoFrac.date(from: s) ?? iso.date(from: s) { return d }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date \(s)"))
        }
        return d
    }()
    nonisolated(unsafe) private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
}

/// `GET /api/babies`: the family's babies, and how many it may have (`maxBabies`; absent on an older server).
struct BabyList: Decodable, Equatable {
    var babies: [BabyDTO]
    var maxBabies: Int? = nil
}

extension PlanDTO {
    /// The bedtime row that is the night in progress, else the last bedtime row. With a night going the plan holds two: this one (the
    /// morning wake in its gradient) and tonight's, a day later. The ring, the morning window, the centre's wake and the plan-ready line
    /// all read this one. The server ties the night's row to the sleep IN PROGRESS (server/lib/planner/night-plan.ts), which after a
    /// waking and a re-settle is a later sleep than the one that began the night: so a row tied to the night's own sleep wins, else the
    /// first row tied to any sleep that began inside the night (from 90 minutes before it began, as the model may plan a later sleep a little early, to before the next evening). An ended night, or no
    /// match, is the last bedtime row, as before.
    var nightBedtimeRow: PlanRow? {
        let bedtimes = rows.filter { $0.kind == PlanKind.bedtime }
        if let night, night.isOpen {
            if let r = bedtimes.first(where: { $0.sleepEventId == night.sleepEventId }) { return r }
            let end = night.startedAt.addingTimeInterval(24 * 3600)
            if let r = bedtimes.first(where: { $0.sleepEventId != nil && $0.likely >= night.startedAt.addingTimeInterval(-90 * 60) && $0.likely < end }) { return r }
        }
        return bedtimes.last
    }
}

/// LUL-111: under-8w segmented night ring display rule (client display only; planner keeps one bedtime/morning row).
/// Compiled into both `Lull` and `LullWatch` so Home, Watch, and Live Activity share one source of truth.
nonisolated enum SegmentedNight {
    /// Under 8 weeks corrected age (`< 56` days): always segmented night mode.
    static let ageThresholdDays = 56
    /// Matches `server/lib/planner/age.ts` (`CORRECTED_AGE_FROM_DAYS_EARLY = 21`): use corrected age only when born > 21 days early.
    static let correctedAgeMinDaysEarly = 21
    /// From 8 weeks corrected age (`>= 56` days), transitions to one solid block only once a completed night sleep stretch
    /// of at least 4 hours (`240 min`) exists in the prior 3 nights before tonight's bedtime.
    static let minLongStretchSeconds: TimeInterval = 4 * 3600
    static let priorNightCount = 3

    /// Parses a calendar date `YYYY-MM-DD` as midnight in `calendar`.
    static func parseDay(_ raw: String?, calendar: Calendar) -> Date? {
        guard let raw else { return nil }
        let parts = raw.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        var dc = DateComponents()
        dc.year = y; dc.month = m; dc.day = d
        guard let date = calendar.date(from: dc) else { return nil }
        let round = calendar.dateComponents([.year, .month, .day], from: date)
        guard round.year == y, round.month == m, round.day == d else { return nil }
        return calendar.startOfDay(for: date)
    }

    /// Corrected reference age in days as of `date`, matching `server/lib/planner/age.ts` (`babyAge().referenceAgeDays`).
    /// Nil when `birthDate` is absent or unreadable.
    static func referenceAgeDays(birthDate: String?, dueDate: String?, on date: Date, calendar: Calendar) -> Int? {
        guard let born = parseDay(birthDate, calendar: calendar) else { return nil }
        let today = calendar.startOfDay(for: date)
        let chronological = max(0, calendar.dateComponents([.day], from: born, to: today).day ?? 0)
        if let due = parseDay(dueDate, calendar: calendar) {
            let daysEarly = calendar.dateComponents([.day], from: born, to: due).day ?? 0
            if daysEarly > correctedAgeMinDaysEarly {
                return max(0, calendar.dateComponents([.day], from: due, to: today).day ?? 0)
            }
        }
        return chronological
    }

    /// Tonight's bedtime anchor (same rule as `DayRingGeometry.make` at night) so eligibility never flips mid-night.
    static func nightStart(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> Date {
        let bed = plan?.rows.last(where: { $0.kind == PlanKind.bedtime && $0.likely <= now && now.timeIntervalSince($0.likely) < 18 * 3600 })?.likely
        let planNight = plan.flatMap { $0.nightKnown ? $0.night : nil }
            .flatMap { $0.endedAt == nil && now.timeIntervalSince($0.startedAt) < 18 * 3600 ? $0 : nil }
        let nowHour = calendar.component(.hour, from: now)
        let liveSleeps = events.filter { !$0.deleted && $0.type == EventKind.sleep && $0.startAt <= now }
        let recentNightStarts = liveSleeps.filter { s in
            guard now.timeIntervalSince(s.startAt) < (s.endAt == nil ? 24 : 14) * 3600 else { return false }
            let h = calendar.component(.hour, from: s.startAt)
            if h >= 18 { return true }
            if h < 5 && nowHour < 12 { return true }
            if let bed, s.startAt >= bed.addingTimeInterval(-75 * 60) { return true }
            return false
        }.map(\.startAt).min()
        let down = planNight?.startedAt ?? recentNightStarts
        var guess = calendar.date(bySettingHour: 19, minute: 30, second: 0, of: now) ?? now
        if guess > now { guess = calendar.date(byAdding: .day, value: -1, to: guess) ?? guess }
        let evening = [down, bed].compactMap { $0 }.min()
        return evening ?? guess
    }

    /// Tonight's ring end: 7:00 AM after `nightStart`, or the plan's morning window close if later (matching `DayRingGeometry.make`).
    static func nightEnd(nightStart start: Date, plan: PlanDTO?, calendar: Calendar) -> Date {
        let morning = calendar.nextDate(after: start.addingTimeInterval(6 * 3600), matching: DateComponents(hour: 7, minute: 0), matchingPolicy: .nextTime)
            ?? start.addingTimeInterval(11.5 * 3600)
        let bedRow: PlanRow? = {
            let bedtimes = (plan?.rows ?? []).filter { $0.kind == PlanKind.bedtime }
            if let n = plan?.night, n.isOpen {
                if let r = bedtimes.first(where: { $0.sleepEventId == n.sleepEventId }) { return r }
                let limit = n.startedAt.addingTimeInterval(24 * 3600)
                if let r = bedtimes.first(where: { $0.sleepEventId != nil && $0.likely >= n.startedAt.addingTimeInterval(-90 * 60) && $0.likely < limit }) { return r }
            }
            return bedtimes.last
        }()
        let wakeClose = bedRow?.gradient.flatMap { g in g.canWakeFrom != nil ? (g.mustWakeBy ?? g.shouldWakeBy) : nil }
        return wakeClose.flatMap { $0 > morning && $0.timeIntervalSince(start) < 18 * 3600 ? $0 : nil } ?? morning
    }

    /// True when at least one completed night sleep stretch of `>= 4 hours` (`>= 240 min`) exists in the 3 nights prior to
    /// `nightStart` (strictly completed before `nightStart`, so a stretch finishing mid-night tonight never flips tonight).
    static func hasFourHourStretchInPriorNights(events: [EventDTO], nightStart: Date, now: Date, calendar: Calendar) -> Bool {
        let startDay = calendar.startOfDay(for: nightStart)
        let bedtimeEveningDay = calendar.component(.hour, from: nightStart) < 5
            ? (calendar.date(byAdding: .day, value: -1, to: startDay) ?? startDay)
            : startDay
        let cutoff = min(nightStart, now)
        let priorEvenings: [(eveningStart: Date, nextMidnight: Date, coreStart: Date, coreEnd: Date)] = (1...priorNightCount).compactMap { offset in
            guard let eveningDay = calendar.date(byAdding: .day, value: -offset, to: bedtimeEveningDay),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: eveningDay),
                  let eveningStart = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: eveningDay),
                  let coreStart = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: eveningDay),
                  let coreEnd = calendar.date(bySettingHour: 5, minute: 0, second: 0, of: nextDay)
            else { return nil }
            return (eveningStart, nextDay, coreStart, coreEnd)
        }
        guard !priorEvenings.isEmpty else { return false }
        for e in events where e.type == EventKind.sleep && !e.deleted {
            guard let end = e.endAt, end > e.startAt, end <= cutoff else { continue }
            guard end.timeIntervalSince(e.startAt) >= minLongStretchSeconds else { continue }
            for w in priorEvenings {
                let overlapsCore = e.startAt < w.coreEnd && end > w.coreStart
                let startedInEvening = e.startAt >= w.eveningStart && e.startAt < w.nextMidnight
                if overlapsCore || startedInEvening { return true }
            }
        }
        return false
    }

    /// Master segmented-night rule (LUL-111):
    /// - Unknown `birthDate` -> `false` (preserves standard solid night).
    /// - `< 56` days corrected age (evaluated at `nightStart`) -> `true`.
    /// - `>= 56` days corrected age -> `true` until a `>= 4h` completed night sleep stretch exists in the prior 3 nights before `nightStart`.
    static func isSegmented(birthDate: String?, dueDate: String?, events: [EventDTO], nightStart: Date, now: Date, calendar: Calendar) -> Bool {
        guard let ageDays = referenceAgeDays(birthDate: birthDate, dueDate: dueDate, on: nightStart, calendar: calendar) else { return false }
        if ageDays < ageThresholdDays { return true }
        return !hasFourHourStretchInPriorNights(events: events, nightStart: nightStart, now: now, calendar: calendar)
    }

    /// Night countdown text when in segmented mode and a next planned night feed exists: `"Next feed ~1:30 AM"` / `"Next feed ~01:30"`.
    static func nextFeedText(at date: Date, calendar: Calendar) -> String {
        "Next feed ~\(Fmt.time(date, calendar: calendar))"
    }

    /// VoiceOver wording for `nextFeedText`: `"Next feed around 1:30 AM"` / `"Next feed around 01:30"`.
    static func nextFeedSpoken(at date: Date, calendar: Calendar) -> String {
        "Next feed around \(Fmt.time(date, calendar: calendar))"
    }
}
