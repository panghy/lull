import Foundation

/// What the Home Screen and Lock Screen widgets may know, written by the app into the App Group `group.baby.lull.app` and read by the
/// widget extension, which has no token, no network and no database. A baby's first name and its phase, the times its phase ends and a few
/// short words made only from structured values: never an auth token, an OpenRouter key, a chat message, a note, a caregiver's name or
/// email, or a birth date. A test keeps the keys to the allow-lists below.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let schemaVersion = 1

    var schemaVersion: Int = WidgetSnapshot.schemaVersion
    /// Unix seconds: when the app wrote it. Widgets stop trusting it after a while (`WidgetDisplay.staleDate`).
    var updatedAt: Double
    /// The baby on screen in the app (lower-cased id): what a widget set to "Active Baby" follows.
    var activeBabyId: String?
    var babies: [WidgetBabySnapshot]
    /// LUL-34: the family's volume unit ("ml" / "oz"). Absent in a file written before it, and read as ml; an unknown value reads as ml too.
    var volumeUnit: String? = nil

    /// How the widgets word a volume.
    var unit: VolumeUnit { VolumeUnit.parse(volumeUnit) ?? .ml }

    /// The only keys the file may ever hold at the top (a test keeps it so, and a file with any other key is not read).
    static let allowedTopKeys: Set<String> = ["schemaVersion", "updatedAt", "activeBabyId", "babies", "volumeUnit"]
    static let allowedBabyKeys: Set<String> = WidgetBabySnapshot.allowedKeys

    var updated: Date { Date(timeIntervalSince1970: updatedAt) }

    /// The same content, ignoring when it was written: a write of this over the same payload changes nothing a widget could show.
    func sameContent(as other: WidgetSnapshot) -> Bool {
        var a = self, b = other
        a.updatedAt = 0; b.updatedAt = 0
        return a == b
    }

    /// The lapsed-plan version: no plan-derived dates or labels on any baby (`billing.onBecameFree`).
    func clearingPlanDerived() -> WidgetSnapshot {
        var s = self
        s.babies = babies.map { $0.clearingPlanDerived() }
        return s
    }
}

/// What a baby's widget shows. Times are Unix seconds, as in the Live Activity's content state.
nonisolated struct WidgetBabySnapshot: Codable, Equatable, Sendable, Identifiable {
    /// The baby's phase as a widget draws it: the rest comes from the dates below.
    enum Phase: String, Codable, Sendable { case awake, asleep, feeding }

    /// The baby's id, lower-cased.
    var id: String
    /// The first name, or "Baby". Shown only under `.privacySensitive()`, and never on the circular or inline Lock Screen widgets.
    var name: String
    var colorIndex: Int
    /// A `Phase` raw value; text, so a phase from a newer app still decodes (and shows as awake).
    var phase: String
    /// Awake: it is past `cueFromAt` ("Nap soon") as the app saw it.
    var inCueZone: Bool = false
    var isBedtime: Bool = false
    var isNight: Bool = false
    /// Asleep or feeding: since when. Awake: since when the baby woke.
    var startedAt: Double?
    /// Awake: the put-down cue zone opens, the ideal time, and the must-be-down-by time.
    var cueFromAt: Double?
    var idealAt: Double?
    var downByAt: Double?
    /// Asleep: the time to wake by.
    var wakeByAt: Double?
    var windowStartAt: Double?
    var windowEndAt: Double?
    /// "Bottle 120 ml", "Breast feed", "Feed": made from the feed's kind and amount only.
    var lastFeedLabel: String?
    /// "2:10p": the clock time of the last feed, in the phone's 12- or 24-hour style when it was written.
    var lastFeedTime: String?
    /// "Next ~5:00p": the next predicted feed.
    var nextFeedLabel: String?
    /// LUL-40: Unix seconds of the next active predicted feed or dream feed's likely time (nil: none, or the plan lapsed).
    var nextFeedAt: Double?
    /// LUL-40: when a due feed expires: an hour after it was due (`LiveActivityProjection.feedEnd`, LUL-64).
    var nextFeedWindowEndAt: Double?
    /// LUL-64: Unix seconds of the next feed's first due time, only when the server promoted it to "Feed now" (`PlanRow.dueAt`): its
    /// overdue time is anchored there. Nil: its likely time (`nextFeedAt`).
    var nextFeedDueAt: Double?
    /// LUL-40: true when `nextFeedAt` is the plan's dream feed (nil for a regular feed).
    var nextFeedIsDream: Bool?
    /// "2 naps today · 2h 15m".
    var daySummary: String?

    static let allowedKeys: Set<String> = [
        "id", "name", "colorIndex", "phase", "inCueZone", "isBedtime", "isNight", "startedAt", "cueFromAt", "idealAt", "downByAt", "wakeByAt",
        "windowStartAt", "windowEndAt", "lastFeedLabel", "lastFeedTime", "nextFeedLabel", "nextFeedAt", "nextFeedWindowEndAt", "nextFeedIsDream", "nextFeedDueAt",
        "daySummary",
    ]

    var phaseKind: Phase { Phase(rawValue: phase) ?? .awake }

    static func date(_ t: Double?) -> Date? { t.map { Date(timeIntervalSince1970: $0) } }
    var started: Date? { Self.date(startedAt) }
    var cueFrom: Date? { Self.date(cueFromAt) }
    var ideal: Date? { Self.date(idealAt) }
    var downBy: Date? { Self.date(downByAt) }
    var wakeBy: Date? { Self.date(wakeByAt) }
    var windowStart: Date? { Self.date(windowStartAt) }
    var windowEnd: Date? { Self.date(windowEndAt) }
    var nextFeed: Date? { Self.date(nextFeedAt) }
    var nextFeedWindowEnd: Date? { Self.date(nextFeedWindowEndAt) }
    var nextFeedDue: Date? { Self.date(nextFeedDueAt) }

    /// The same baby without what the plan said (the family's plan lapsed): the phase and the logged facts stay.
    func clearingPlanDerived() -> WidgetBabySnapshot {
        var b = self
        b.cueFromAt = nil; b.idealAt = nil; b.downByAt = nil; b.wakeByAt = nil
        b.windowStartAt = nil; b.windowEndAt = nil; b.nextFeedLabel = nil
        b.nextFeedAt = nil; b.nextFeedWindowEndAt = nil; b.nextFeedIsDream = nil; b.nextFeedDueAt = nil
        b.inCueZone = false
        return b
    }
}

/// The two widgets' kinds, for `WidgetCenter.reloadTimelines(ofKind:)`.
nonisolated enum LullWidgetKind {
    static let home = "baby.lull.app.widget.home"
    static let lockScreen = "baby.lull.app.widget.lockscreen"
}

/// Reads and writes `widget-snapshot.json` in the App Group, shared by the app (writes) and the widget extension (reads). The file is
/// protected until first unlock and kept out of backups (`ProtectedFile`).
nonisolated struct WidgetSnapshotStore: Sendable {
    static let groupID = "group.baby.lull.app"
    static let fileName = "widget-snapshot.json"

    let directory: URL?

    init(directory: URL?) { self.directory = directory }

    /// The App Group's container; its store has no directory when the group is not available (a build without the entitlement).
    static func appGroup() -> WidgetSnapshotStore {
        WidgetSnapshotStore(directory: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID))
    }

    /// A private, empty temporary directory: where the mock build and every unit test keep their snapshot, never the real container.
    static func isolated() -> WidgetSnapshotStore {
        WidgetSnapshotStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("lull-widget-snapshot-\(UUID().uuidString)", isDirectory: true))
    }

    /// The real container for a real run; a private temporary directory under the mock server or a test.
    static func forRun(isMock: Bool, underTest: Bool) -> WidgetSnapshotStore {
        (isMock || underTest) ? isolated() : appGroup()
    }

    var fileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    /// The snapshot, or nil: no file, unreadable, a key outside the allow-lists, or a schema this build does not know.
    func load() -> WidgetSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return Self.decode(data)
    }

    static func decode(_ data: Data) -> WidgetSnapshot? {
        guard hasOnlyAllowedKeys(data),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              snapshot.schemaVersion == WidgetSnapshot.schemaVersion else { return nil }
        return snapshot
    }

    /// True when the JSON's top level and every baby use only the allow-listed keys.
    static func hasOnlyAllowedKeys(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: WidgetSnapshot.allowedTopKeys),
              let babies = object["babies"] as? [[String: Any]] else { return false }
        return babies.allSatisfy { Set($0.keys).isSubset(of: WidgetSnapshot.allowedBabyKeys) }
    }

    /// The file's bytes, or nil: a key outside the allow-lists is refused on the way out as it is on the way in.
    static func encode(_ snapshot: WidgetSnapshot) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(snapshot), hasOnlyAllowedKeys(data) else { return nil }
        return data
    }

    @discardableResult
    func save(_ snapshot: WidgetSnapshot) -> Bool {
        guard let url = fileURL, let data = Self.encode(snapshot) else { return false }
        return ProtectedFile.write(data, to: url)
    }

    /// Deletes the snapshot (sign-out, a 401, leaving the family, a deleted account): every widget falls back to "Open Lull".
    @discardableResult
    func wipe() -> Bool {
        guard let url = fileURL else { return true }
        return ProtectedFile.remove(url)
    }
}
