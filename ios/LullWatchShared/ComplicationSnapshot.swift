import Foundation

/// The one thing the Watch face may know: which phase the baby is in and when it ends or began. Nothing that names or identifies the baby
/// (no name, no birth date, no events, no tokens) ever goes into the Watch-local App Group, so a glance at the wrist, a Watch face
/// screenshot or a backup of the container tells a stranger nothing.
nonisolated struct ComplicationSnapshot: Codable, Equatable, Sendable {
    /// An SF Symbol name ("moon.zzz.fill", "sun.max.fill", "drop.fill", "moon.stars.fill").
    var phaseIcon: String
    /// A time the complication counts to (a nap soon) or from (asleep since): `Text(_, style: .timer)` does both.
    var targetDate: Date?
    /// A short, generic phase word ("Asleep", "Awake", "Nap soon", "Overdue", "Feeding"): no number beside it, so "… soon" (LUL-79).
    var phaseLabel: String
    var updatedAt: Date
    /// The phase colour family (additive: a snapshot written before it decodes as nil and draws the neutral look).
    var tint: ComplicationTint?
    /// The bounds of the current wake window or sleep track, for the progress arc (nil when the phase has no bounded end).
    var trackStart: Date?
    var trackEnd: Date?
    /// LUL-70 (additive): when the phase began, for the rectangular face's "Awake 2 hr, 5 min" (awake since the wake, asleep since the
    /// sleep began), and its generic word ("Awake", "Asleep"). Nil while nursing or with no wake known.
    var elapsedSince: Date?
    var elapsedWord: String?
    /// LUL-70 (additive): the baby's colour slot, for the rectangular face's dot. A colour, never a name.
    var babyColorIndex: Int?

    init(phaseIcon: String, targetDate: Date?, phaseLabel: String, updatedAt: Date,
         tint: ComplicationTint? = nil, trackStart: Date? = nil, trackEnd: Date? = nil,
         elapsedSince: Date? = nil, elapsedWord: String? = nil, babyColorIndex: Int? = nil) {
        self.phaseIcon = phaseIcon; self.targetDate = targetDate; self.phaseLabel = phaseLabel; self.updatedAt = updatedAt
        self.tint = tint; self.trackStart = trackStart; self.trackEnd = trackEnd
        self.elapsedSince = elapsedSince; self.elapsedWord = elapsedWord; self.babyColorIndex = babyColorIndex
    }

    /// The only keys the snapshot may ever hold (a test keeps it so).
    static let allowedKeys: Set<String> = ["phaseIcon", "targetDate", "phaseLabel", "updatedAt", "tint", "trackStart", "trackEnd",
                                           "elapsedSince", "elapsedWord", "babyColorIndex"]
}

/// The generic phase colour family; raw values are the wire format.
nonisolated enum ComplicationTint: String, Codable, Equatable, Sendable {
    case awake, cue, asleep, overdue, feeding
}

/// One baby on the Watch face: its id and name (only for the Watch face editor's "Baby" choice, never drawn on the dial or spoken by the
/// complication) and the visual fields of `ComplicationSnapshot`.
nonisolated struct ComplicationBabyEntry: Codable, Equatable, Sendable {
    /// The baby's id (a lower-cased UUID). Empty only for the synthetic entry a legacy v1 file decodes into.
    var id: String
    /// Only for `WatchBabyEntityQuery` (the picker's row): never on `LullComplicationEntry`, never on the dial, never in an accessibility label.
    var name: String
    var phaseIcon: String
    var targetDate: Date?
    var phaseLabel: String
    var updatedAt: Date
    var tint: ComplicationTint?
    var trackStart: Date?
    var trackEnd: Date?
    var elapsedSince: Date?
    var elapsedWord: String?
    var babyColorIndex: Int?

    init(id: String, name: String, snapshot s: ComplicationSnapshot) {
        self.id = id.lowercased(); self.name = name
        phaseIcon = s.phaseIcon; targetDate = s.targetDate; phaseLabel = s.phaseLabel; updatedAt = s.updatedAt
        tint = s.tint; trackStart = s.trackStart; trackEnd = s.trackEnd
        elapsedSince = s.elapsedSince; elapsedWord = s.elapsedWord; babyColorIndex = s.babyColorIndex
    }

    /// What the face draws: the name-free fields.
    var snapshot: ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: phaseIcon, targetDate: targetDate, phaseLabel: phaseLabel, updatedAt: updatedAt,
                             tint: tint, trackStart: trackStart, trackEnd: trackEnd,
                             elapsedSince: elapsedSince, elapsedWord: elapsedWord, babyColorIndex: babyColorIndex)
    }

    /// True when the id, the name or anything the face draws differs (everything but `updatedAt`).
    func differsInContent(from other: ComplicationBabyEntry?) -> Bool {
        guard let other else { return true }
        return id != other.id || name != other.name || snapshot.differsInContent(from: other.snapshot)
    }

    /// The only keys an entry may hold: an id, a name and the snapshot's.
    static let allowedKeys: Set<String> = ComplicationSnapshot.allowedKeys.union(["id", "name"])
}

/// The v2 Watch-local complication file (and the iPhone's push): every baby's phase, so a complication pinned to a sibling stays current.
nonisolated struct ComplicationPayload: Codable, Equatable, Sendable {
    static let currentVersion = 2
    /// The only top-level keys the payload may hold.
    static let allowedKeys: Set<String> = ["version", "activeBabyId", "updatedAt", "babies"]

    var version: Int
    /// The baby open in Lull (a lower-cased UUID), followed by a complication with no baby chosen.
    var activeBabyId: String?
    var updatedAt: Date
    var babies: [ComplicationBabyEntry]

    init(version: Int = ComplicationPayload.currentVersion, activeBabyId: String?, updatedAt: Date, babies: [ComplicationBabyEntry]) {
        self.version = version; self.activeBabyId = activeBabyId?.lowercased(); self.updatedAt = updatedAt; self.babies = babies
    }

    /// No baby: the explicit wipe (sign-out, the last baby removed).
    static func empty(at date: Date) -> ComplicationPayload { ComplicationPayload(activeBabyId: nil, updatedAt: date, babies: []) }

    /// True when the active baby or any baby's id, name or face differs (`updatedAt` timestamps are ignored); nil counts as different.
    func differsInContent(from other: ComplicationPayload?) -> Bool {
        guard let other else { return true }
        guard activeBabyId?.lowercased() == other.activeBabyId?.lowercased(), babies.count == other.babies.count else { return true }
        return zip(babies, other.babies).contains { $0.differsInContent(from: $1) }
    }

    /// The babies a picker may offer changed (added, removed, renamed).
    func rosterDiffers(from other: ComplicationPayload?) -> Bool {
        babies.map { [$0.id, $0.name] } != (other?.babies ?? []).map { [$0.id, $0.name] }
    }

    /// Version 2, and every id a UUID.
    var isValid: Bool {
        guard version == Self.currentVersion else { return false }
        if let a = activeBabyId, UUID(uuidString: a) == nil { return false }
        return babies.allSatisfy { UUID(uuidString: $0.id) != nil }
    }
}

/// Which baby a complication shows. The configuration only ever carries an id; WidgetKit's remembered entity is never trusted.
nonisolated enum ComplicationBabyResolver {
    /// Nil with no payload or no baby (signed out, wiped): the calm "Lull" face, whatever the configuration says. A pinned id (any case) the
    /// payload still has wins; else the active baby; else the first.
    static func resolve(payload: ComplicationPayload?, configuredId: String?) -> ComplicationBabyEntry? {
        guard let payload, !payload.babies.isEmpty else { return nil }
        if let cid = configuredId?.lowercased(), let pinned = payload.babies.first(where: { $0.id.lowercased() == cid }) { return pinned }
        if let active = payload.activeBabyId?.lowercased(), let b = payload.babies.first(where: { $0.id.lowercased() == active }) { return b }
        return payload.babies.first
    }
}

/// The babies the Watch face editor's "Baby" choice may offer: only those in the live payload, none when signed out, never a made-up one.
nonisolated enum WatchBabyDirectory {
    struct Entry: Equatable, Sendable { var id: String; var name: String }

    static func all(_ payload: ComplicationPayload?) -> [Entry] {
        (payload?.babies ?? []).filter { UUID(uuidString: $0.id) != nil }.map { Entry(id: $0.id.lowercased(), name: $0.name) }
    }

    /// The entries for `ids` (any case), in the payload's order; an id the payload does not have gives nothing.
    static func entries(for ids: [String], in payload: ComplicationPayload?) -> [Entry] {
        let wanted = Set(ids.map { $0.lowercased() })
        return all(payload).filter { wanted.contains($0.id) }
    }
}

/// The complication's tap: that baby's Now for a real UUID, else the Watch's Now.
nonisolated enum ComplicationLinks {
    static let now = URL(string: "lull://watch/now")!

    static func url(resolvedBabyId: String?) -> URL {
        guard let id = resolvedBabyId, UUID(uuidString: id) != nil, let url = URL(string: "lull://baby/\(id.lowercased())") else { return now }
        return url
    }
}

/// What VoiceOver says for a complication: the generic phase, never a name.
nonisolated enum ComplicationAccessibility {
    static func label(_ snapshot: ComplicationSnapshot?) -> String {
        guard let snapshot else { return "Lull" }
        return "Lull, " + snapshot.phaseLabel
    }
}

/// Reads and writes the payload in the Watch-local App Group `group.baby.lull.app.watch`, shared by the Watch app and its complication
/// extension. The file is protected until first unlock and kept out of backups (`ProtectedFile`, shared with the iPhone's widget snapshot).
///
/// The iPhone compiles this file for the pure codec (`encodePayload`, `decodePayload`, `hasOnlyAllowedKeys`) only: it never makes a
/// `ComplicationStore()` (it has no Watch App Group).
nonisolated struct ComplicationStore: Sendable {
    static let groupID = "group.baby.lull.app.watch"
    static let fileName = "complication.json"
    /// The complication's WidgetKit kind (`LullComplication.kind`): the Watch app reloads only it.
    static let complicationKind = "baby.lull.app.watch.phase"

    let directory: URL?

    /// The App Group's container; nil when the group is not available (a test run without the entitlement).
    init(directory: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ComplicationStore.groupID)) {
        self.directory = directory
    }

    var fileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    // MARK: Codec (pure: the iPhone uses these)

    /// True when `data` is a JSON object holding only allowed keys: a v2 payload (top-level and every baby), or a legacy v1 snapshot bounded
    /// to `ComplicationSnapshot.allowedKeys`.
    static func hasOnlyAllowedKeys(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let keys = Set(object.keys)
        if keys.contains("version") || keys.contains("babies") {
            guard keys.isSubset(of: ComplicationPayload.allowedKeys), let babies = object["babies"] as? [Any] else { return false }
            return babies.allSatisfy { ($0 as? [String: Any]).map { Set($0.keys).isSubset(of: ComplicationBabyEntry.allowedKeys) } ?? false }
        }
        return keys.isSubset(of: ComplicationSnapshot.allowedKeys)
    }

    /// The wire and file bytes of a valid v2 payload; nil when it is not valid or would hold a key outside the allowlist.
    static func encodePayload(_ payload: ComplicationPayload) -> Data? {
        guard payload.isValid else { return nil }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(payload), hasOnlyAllowedKeys(data) else { return nil }
        return data
    }

    /// A v2 payload from bytes (the file, or the iPhone's push): allowlisted keys, version 2 and UUID ids only, else nil. With
    /// `allowLegacy` (the file only), a v1 single snapshot decodes into one synthetic active entry with no id.
    static func decodePayload(_ data: Data, allowLegacy: Bool = false) -> ComplicationPayload? {
        guard hasOnlyAllowedKeys(data) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        if var payload = try? decoder.decode(ComplicationPayload.self, from: data) {
            guard payload.isValid else { return nil }
            payload.activeBabyId = payload.activeBabyId?.lowercased()
            for i in payload.babies.indices { payload.babies[i].id = payload.babies[i].id.lowercased() }
            return payload
        }
        guard allowLegacy, let legacy = try? decoder.decode(ComplicationSnapshot.self, from: data) else { return nil }
        return ComplicationPayload(activeBabyId: nil, updatedAt: legacy.updatedAt, babies: [ComplicationBabyEntry(id: "", name: "", snapshot: legacy)])
    }

    // MARK: File (the Watch and its complication only)

    func loadPayload() -> ComplicationPayload? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return Self.decodePayload(data, allowLegacy: true)
    }

    /// The face of the active baby (a complication that follows it).
    func load() -> ComplicationSnapshot? { ComplicationBabyResolver.resolve(payload: loadPayload(), configuredId: nil)?.snapshot }

    @discardableResult
    func savePayload(_ payload: ComplicationPayload) -> Bool {
        guard let url = fileURL, let data = Self.encodePayload(payload) else { return false }
        return ProtectedFile.write(data, to: url)
    }

    /// Removes the payload (sign-out, a 401, no baby left).
    @discardableResult
    func wipe() -> Bool {
        guard let url = fileURL else { return true }
        return ProtectedFile.remove(url)
    }
}
