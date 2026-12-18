import Foundation

/// What the Watch keeps so Now draws in well under 150 ms on a cold launch: the babies, their last events and plan, and the quick-log
/// defaults. Never chat, never a key, never a token.
nonisolated struct WatchSnapshot: Codable, Equatable, Sendable {
    static let eventsPerBaby = 60

    var activeBabyId: String?
    var babies: [BabyDTO] = []
    /// Newest events per baby id, deleted ones included (a delete has to win over an older copy).
    var events: [String: [EventDTO]] = [:]
    var plans: [String: PlanUpdate] = [:]
    var cursors: [String: String] = [:]
    var lastMl = 120
    var lastMilk = "formula"
    var lastLocation = "crib"
    var timeZone: String?
    /// LUL-34: the family's volume unit. Optional so a snapshot saved before it still decodes; nil reads as ml.
    var volumeUnit: VolumeUnit?
    var updatedAt: Date?

    /// How volumes read on the Watch.
    var unit: VolumeUnit { volumeUnit ?? .ml }

    var activeBaby: BabyDTO? { babies.first { $0.id == activeBabyId } ?? babies.first }
    func liveEvents(for babyId: String) -> [EventDTO] { (events[babyId] ?? []).filter { !$0.deleted } }

    /// Puts one event in (newest `updatedAt` wins) and keeps the list short and ordered by start, newest first.
    mutating func merge(_ event: EventDTO, babyId: String) {
        var list = events[babyId] ?? []
        if let i = list.firstIndex(where: { $0.id == event.id }) {
            if list[i].updatedAt <= event.updatedAt { list[i] = event }
        } else {
            list.append(event)
        }
        events[babyId] = Self.trimmed(list)
    }

    mutating func merge(_ incoming: [EventDTO], babyId: String) {
        for e in incoming { merge(e, babyId: babyId) }
    }

    static func trimmed(_ list: [EventDTO]) -> [EventDTO] {
        Array(list.sorted { $0.startAt > $1.startAt }.prefix(eventsPerBaby))
    }

    /// An optimistic local edit, as the queue will send it.
    mutating func apply(_ op: WatchOp, babyId: String) {
        switch op {
        case .upsert(let e): merge(e, babyId: babyId)
        case .patchEnd(let id, let end, let at): update(id, babyId: babyId) { $0.endAt = end; $0.updatedAt = at }
        case .reopenEnd(let id, let at): update(id, babyId: babyId) { $0.endAt = nil; $0.updatedAt = at }
        case .delete(let id, let at): update(id, babyId: babyId) { $0.deletedAt = at; $0.updatedAt = at }
        }
    }

    /// Takes the event out of the local list outright (an Undo that never left the Watch).
    mutating func remove(eventId: String, babyId: String) {
        events[babyId]?.removeAll { $0.id == eventId }
    }

    private mutating func update(_ id: String, babyId: String, _ change: (inout EventDTO) -> Void) {
        guard var list = events[babyId], let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i]); events[babyId] = list
    }
}

/// `snapshot.json` in the Watch's Application Support: protected until first unlock, out of backups.
nonisolated struct WatchSnapshotStore: Sendable {
    static let fileName = "snapshot.json"
    let directory: URL
    var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    func load() -> WatchSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? LullJSON.decoder.decode(WatchSnapshot.self, from: data)
    }

    @discardableResult
    func save(_ snapshot: WatchSnapshot) -> Bool {
        guard let data = try? LullJSON.encoder.encode(snapshot) else { return false }
        return ProtectedFile.write(data, to: fileURL)
    }

    func wipe() { try? FileManager.default.removeItem(at: fileURL) }

    /// The default folder: Application Support/LullWatch.
    static func defaultDirectory() -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("LullWatch", isDirectory: true)
    }
}
