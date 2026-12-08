import Foundation

enum EventKind {
    static let sleep = "sleep", breast = "breast", bottle = "bottle", diaper = "diaper", cue = "cue"
    static let stir = "stir", decision = "decision", note = "note", status = "status"
}

nonisolated struct EventDTO: Codable, Identifiable, Hashable {
    var id: String
    var type: String
    var start: Date
    var end: Date?
    var payload: [String: String] = [:]
    var source: String = "tap"
    var updatedAt: Date
    var deleted: Bool = false

    init(id: String = UUID().uuidString, type: String, start: Date, end: Date? = nil,
         payload: [String: String] = [:], source: String = "tap", updatedAt: Date = Date(), deleted: Bool = false) {
        self.id = id; self.type = type; self.start = start; self.end = end
        self.payload = payload; self.source = source; self.updatedAt = updatedAt; self.deleted = deleted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(String.self, forKey: .type)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        payload = try c.decodeIfPresent([String: String].self, forKey: .payload) ?? [:]
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "tap"
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? start
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

struct LadderStep: Codable, Hashable {
    var fromMin: Int
    var toMin: Int?
    var effort: String
    var steps: [String]
    var limitMin: Int?
    var then: String
}

struct Gradient: Codable, Hashable {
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

enum PlanKind {
    static let nap = "nap", bedtime = "bedtime", dreamFeed = "dream_feed"
}

struct PlanRow: Codable, Identifiable, Hashable {
    var id: String
    var kind: String
    var earliest: Date
    var likely: Date
    var latest: Date
    var hardLimit: Date?
    var why: String?
    var gradient: Gradient?

    var isSleep: Bool { kind == PlanKind.nap || kind == PlanKind.bedtime }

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

struct PlanDTO: Codable, Hashable {
    var rows: [PlanRow]
    var dayStart: Date?
    /// fresh, shifted or flagged
    var status: String = "fresh"
    var createdAt: Date

    init(rows: [PlanRow], dayStart: Date? = nil, status: String = "fresh", createdAt: Date = Date()) {
        self.rows = rows; self.dayStart = dayStart; self.status = status; self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = try c.decode([PlanRow].self, forKey: .rows)
        dayStart = try c.decodeIfPresent(Date.self, forKey: .dayStart)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "fresh"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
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

/// What the server returns after an event, a chat turn or a question answer.
struct PlanUpdate: Codable, Hashable {
    var plan: PlanDTO?
    var statusLine: String?
    var decision: DecisionDTO?
    var question: QuestionDTO?
    var activeStatuses: [String]?
}

struct SnapshotDTO: Codable {
    var events: [EventDTO]
    var update: PlanUpdate
    var serverTime: Date?
}

struct UndoOp: Codable, Hashable {
    /// "delete" removes `eventId`; "restore" puts `event` back.
    var op: String
    var eventId: String?
    var event: EventDTO?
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

    init(id: String = UUID().uuidString, kind: String, text: String, createdAt: Date = Date(),
         undo: UndoOp? = nil, question: QuestionDTO? = nil, undone: Bool = false) {
        self.id = id; self.kind = kind; self.text = text; self.createdAt = createdAt
        self.undo = undo; self.question = question; self.undone = undone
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
    }
}

struct ChatTurn: Codable {
    var messages: [ChatMessageDTO]
    var update: PlanUpdate?
    /// Events the model wrote in this turn, so the cache matches the server at once.
    var events: [EventDTO]?
}

struct ModelChoice: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

struct SettingsDTO: Codable, Hashable {
    var keyMasked: String?
    var creditLeftUsd: Double?
    var model: String
    var reasoning: String
    var todayCostUsd: Double?
    var toolSupport: Bool?
    var shortlist: [ModelChoice]
}

struct DebugCall: Codable, Identifiable, Hashable {
    var id: String
    var createdAt: Date
    var purpose: String
    var model: String
    var totalTokens: Int?
    var costUsd: Double?
    var latencyMs: Int?
    var outcome: String
    var tools: [String]?
}

struct SessionDTO: Codable {
    var token: String
    var memberId: String?
}

enum LullJSON {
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
