import Foundation

/// One write the Watch has not finished: kept on disk until the server has it.
nonisolated enum WatchOp: Codable, Equatable, Sendable {
    /// `POST /api/events` with the client's own UUID, so every retry is the same event.
    case upsert(EventDTO)
    /// `PATCH /api/events/:id { endAt, updatedAt }`: Woke up, Stop feed.
    case patchEnd(eventId: String, endAt: Date, updatedAt: Date)
    /// `PATCH /api/events/:id { endAt: null, updatedAt }`: the Undo of Woke up and Stop feed.
    case reopenEnd(eventId: String, updatedAt: Date)
    /// `DELETE /api/events/:id`: the Undo of a log, or Delete in History. The server snaps its plan back when the delete is a tip.
    case delete(eventId: String, updatedAt: Date)

    var eventId: String {
        switch self {
        case .upsert(let e): e.id
        case .patchEnd(let id, _, _), .reopenEnd(let id, _), .delete(let id, _): id
        }
    }
}

nonisolated struct PendingOp: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var babyId: String
    var op: WatchOp
    /// The op was handed to the network at least once: the server may have it, so an Undo must go over the wire.
    var sent = false
    var attempts = 0
}

/// How an Undo was carried out.
nonisolated enum WatchUndoOutcome: Equatable, Sendable {
    /// The write was still queued and never left the Watch: it is removed, with no network call.
    case removedLocally
    /// The server may have it: the opposite write is queued (`delete`, or `reopenEnd`).
    case enqueued(WatchOp)
}

/// The Watch's persistent, strictly ordered write queue. Survives relaunch (`pending-ops.json`, protected until first unlock and left out
/// of backups) and holds no chat and no key, only events.
nonisolated final class WatchPendingOpQueue: @unchecked Sendable {
    static let fileName = "pending-ops.json"

    private let url: URL
    private let lock = NSLock()
    private var ops: [PendingOp] = []
    private var nextId = 1

    init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName)
        if let data = try? Data(contentsOf: url), let stored = try? LullJSON.decoder.decode([PendingOp].self, from: data) {
            ops = stored
            nextId = (stored.map(\.id).max() ?? 0) + 1
        }
    }

    var fileURL: URL { url }
    var all: [PendingOp] { lock.withLock { ops } }
    var count: Int { lock.withLock { ops.count } }
    var head: PendingOp? { lock.withLock { ops.first } }

    @discardableResult
    func enqueue(_ op: WatchOp, babyId: String) -> PendingOp {
        lock.withLock {
            let p = PendingOp(id: nextId, babyId: babyId, op: op)
            nextId += 1
            ops.append(p)
            persist()
            return p
        }
    }

    /// Marks the op as handed to the network (before the call, so a crash in flight still counts as maybe-on-server).
    func markSent(_ id: Int) {
        lock.withLock {
            guard let i = ops.firstIndex(where: { $0.id == id }) else { return }
            ops[i].sent = true; ops[i].attempts += 1
            persist()
        }
    }

    /// The server has it (or refused it for good): out of the queue.
    func complete(_ id: Int) {
        lock.withLock { ops.removeAll { $0.id == id }; persist() }
    }

    /// Undo of a log: the unsent `upsert` (and anything queued after it for that event) just goes away; otherwise the server may have the
    /// event, and a `delete` is queued, which it treats as a tip-snap Undo.
    @discardableResult
    func undoCreated(eventId: String, babyId: String, now: Date) -> WatchUndoOutcome {
        lock.withLock {
            if ops.contains(where: { $0.op.eventId == eventId && !$0.sent && isUpsert($0.op) }) {
                ops.removeAll { $0.op.eventId == eventId && !$0.sent }
                persist()
                return .removedLocally
            }
            let op = WatchOp.delete(eventId: eventId, updatedAt: now)
            append(op, babyId: babyId)
            return .enqueued(op)
        }
    }

    /// Undo of Woke up or Stop feed: an unsent `patchEnd` is dropped; otherwise `reopenEnd` is queued.
    @discardableResult
    func undoEnded(eventId: String, babyId: String, now: Date) -> WatchUndoOutcome {
        lock.withLock {
            if let i = ops.lastIndex(where: { $0.op.eventId == eventId && !$0.sent && isPatchEnd($0.op) }) {
                ops.remove(at: i)
                persist()
                return .removedLocally
            }
            let op = WatchOp.reopenEnd(eventId: eventId, updatedAt: now)
            append(op, babyId: babyId)
            return .enqueued(op)
        }
    }

    /// Everything for a signed-out Watch: the queue and its file.
    func wipe() {
        lock.withLock {
            ops = []; nextId = 1
            try? FileManager.default.removeItem(at: url)
        }
    }

    // The lock is held by every caller.
    private func append(_ op: WatchOp, babyId: String) {
        ops.append(PendingOp(id: nextId, babyId: babyId, op: op)); nextId += 1
        persist()
    }

    private func isUpsert(_ op: WatchOp) -> Bool { if case .upsert = op { true } else { false } }
    private func isPatchEnd(_ op: WatchOp) -> Bool { if case .patchEnd = op { true } else { false } }

    private func persist() {
        guard let data = try? LullJSON.encoder.encode(ops) else { return }
        ProtectedFile.write(data, to: url)
    }
}
