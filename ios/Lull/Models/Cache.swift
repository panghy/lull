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

    init(_ e: EventDTO) {
        id = e.id; type = e.type; start = e.start; end = e.end
        payloadData = (try? JSONEncoder().encode(e.payload)) ?? Data()
        source = e.source; updatedAt = e.updatedAt; tombstone = e.deleted
    }

    func apply(_ e: EventDTO) {
        type = e.type; start = e.start; end = e.end
        payloadData = (try? JSONEncoder().encode(e.payload)) ?? Data()
        source = e.source; updatedAt = e.updatedAt; tombstone = e.deleted
    }

    var dto: EventDTO {
        let p = (try? JSONDecoder().decode([String: String].self, from: payloadData)) ?? [:]
        return EventDTO(id: id, type: type, start: start, end: end, payload: p, source: source, updatedAt: updatedAt, deleted: tombstone)
    }
}

/// One queued write. The event is read from the cache when the op is sent, so the latest edit wins.
@Model
final class PendingOp {
    var id: UUID
    /// "put" or "delete"
    var kind: String
    var eventID: String
    var createdAt: Date

    init(kind: String, eventID: String, createdAt: Date) {
        id = UUID(); self.kind = kind; self.eventID = eventID; self.createdAt = createdAt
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
}
