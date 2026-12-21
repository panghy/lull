import Foundation
import SwiftData

@Model
final class CachedEvent {
    @Attribute(.unique) var id: String
    var type: String
    var start: Date
    var end: Date?
    var payloadData: Data
    var source: String
    var updatedAt: Date
    var tombstone: Bool
    /// Logged on this phone and not yet accepted by the server. Deleting it then needs no request.
    /// Defaults to false so rows cached before this field existed are treated as known to the server.
    var localOnly: Bool = false
    /// A PUT for this event was put on the wire. Once true, the server may have it (a timeout or a 5xx proves
    /// nothing), so a delete must be sent. Defaults to false for rows cached before this field existed.
    var maybeOnServer: Bool = false
    /// The baby this event belongs to. "" for a row cached before there were several babies (or before the baby is
    /// known): it is given the account's first baby as soon as the app knows it.
    var babyId: String = ""
    /// A sleep's plan row as it was planned (`EventDTO.plannedRow`), as JSON. Nil for rows cached before this field existed.
    var plannedRowData: Data? = nil
    /// Who logged it (the server's `memberId`). Nil for rows cached before this field, and until the server has answered.
    var memberId: String?
    /// LUL-112: "auto" when the server closed this sleep (`EventDTO.endedBy`). Nil for older rows.
    var endedBy: String?
    /// LUL-81: when a bottle was logged, or its amounts or time edited, on this phone (the follow-up card's window runs from it, within
    /// an hour of the bottle). Local only: a sync, a server re-save or another phone's edit never sets it (`apply` leaves it).
    var loggedHereAt: Date? = nil

    init(_ e: EventDTO, localOnly: Bool = false, babyId: String = "") {
        self.babyId = babyId
        id = e.id; type = e.type; start = e.start; end = e.end; memberId = e.memberId; endedBy = e.endedBy
        payloadData = (try? JSONEncoder().encode(e.payload)) ?? Data()
        source = e.source; updatedAt = e.updatedAt; tombstone = e.deleted
        self.localOnly = localOnly
        plannedRowData = e.plannedRow.flatMap { try? JSONEncoder().encode($0) }
    }

    func apply(_ e: EventDTO) {
        type = e.type; start = e.start; end = e.end
        // a local edit does not know who logged the event: it keeps what the server said
        if let m = e.memberId { memberId = m }
        endedBy = e.endedBy   // the server owns the mark; an edit built from a draft has none
        payloadData = (try? JSONEncoder().encode(e.payload)) ?? Data()
        source = e.source; updatedAt = e.updatedAt; tombstone = e.deleted
        // an edit made on this phone carries no snapshot: keep the server's
        if let r = e.plannedRow { plannedRowData = try? JSONEncoder().encode(r) }
    }

    var dto: EventDTO {
        // Old rows hold string-only payloads: they decode as JSON strings.
        let p = (try? JSONDecoder().decode([String: JSONValue].self, from: payloadData)) ?? [:]
        var e = EventDTO(id: id, type: type, start: start, end: end, payload: p, source: source, updatedAt: updatedAt, memberId: memberId)
        e.deletedAt = tombstone ? updatedAt : nil
        e.endedBy = endedBy
        e.plannedRow = plannedRowData.flatMap { try? JSONDecoder().decode(PlanRow.self, from: $0) }
        return e
    }
}

/// One queued write. The event is read from the cache when the op is sent, so the latest edit wins.
@Model
final class PendingOp {
    var id: UUID
    /// "put" (POST /api/events: a new event, or a restore), "patch" (PATCH /api/events/:id: an edit of an event the server has) or "delete"
    var kind: String
    var eventID: String
    var createdAt: Date
    /// For a delete: the clock of the delete itself, kept when it is queued. An edit or a restore that follows
    /// gets a later clock, and the DELETE still goes out with this one.
    var clock: Date?
    /// The baby of the event: the write goes out with this baby's `X-Lull-Baby`, whichever baby is on screen. "" as for `CachedEvent`.
    var babyId: String = ""
    /// "commit" or "undo" for a write made by a Lock Screen button or its Undo: sent as `X-Lull-Widget-Action`. Nil for every other write.
    var widgetAction: String? = nil

    init(kind: String, eventID: String, createdAt: Date, clock: Date? = nil, babyId: String = "", widgetAction: String? = nil) {
        id = UUID(); self.kind = kind; self.eventID = eventID; self.createdAt = createdAt; self.clock = clock; self.babyId = babyId
        self.widgetAction = widgetAction
    }
}

/// Small JSON blobs: plan, home extras, chat.
@Model
final class CacheBlob {
    @Attribute(.unique) var key: String
    var data: Data
    var updatedAt: Date
    init(key: String, data: Data, updatedAt: Date) { self.key = key; self.data = data; self.updatedAt = updatedAt }
}

enum LullSchema {
    static var all: Schema { Schema([CachedEvent.self, PendingOp.self, CacheBlob.self]) }
    static func container(inMemory: Bool) throws -> ModelContainer {
        try ModelContainer(for: all, configurations: ModelConfiguration(isStoredInMemoryOnly: inMemory))
    }

    /// The on-disk cache, or an in-memory one if it cannot be opened (before first unlock, or a schema the
    /// store cannot migrate). The cache is rebuilt from the server; only writes queued offline are lost.
    static func openOrFallback(inMemory: Bool) -> (ModelContainer, fellBack: Bool) {
        if let c = try? container(inMemory: inMemory) { return (c, false) }
        // An in-memory store with this schema can always be created.
        return (try! container(inMemory: true), true)
    }
}
