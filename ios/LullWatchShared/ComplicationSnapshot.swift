import Foundation

/// The one thing the Watch face may know: which phase the baby is in and when it ends or began. Nothing that names or identifies the baby
/// (no name, no birth date, no events, no tokens) ever goes into the Watch-local App Group, so a glance at the wrist, a Watch face
/// screenshot or a backup of the container tells a stranger nothing.
nonisolated struct ComplicationSnapshot: Codable, Equatable, Sendable {
    /// An SF Symbol name ("moon.zzz.fill", "sun.max.fill", "drop.fill", "moon.stars.fill").
    var phaseIcon: String
    /// A time the complication counts to (a nap soon) or from (asleep since): `Text(_, style: .timer)` does both.
    var targetDate: Date?
    /// A short, generic phase word ("Asleep", "Awake", "Nap soon", "Overdue", "Feeding").
    var phaseLabel: String
    var updatedAt: Date

    /// The only keys the snapshot may ever hold (a test keeps it so).
    static let allowedKeys: Set<String> = ["phaseIcon", "targetDate", "phaseLabel", "updatedAt"]
}

/// Reads and writes the snapshot in the Watch-local App Group `group.baby.lull.app.watch`, shared by the Watch app and its complication
/// extension. The file is protected until first unlock and kept out of backups.
nonisolated struct ComplicationStore: Sendable {
    static let groupID = "group.baby.lull.app.watch"
    static let fileName = "complication.json"

    let directory: URL?

    /// The App Group's container; nil when the group is not available (a test run without the entitlement).
    init(directory: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ComplicationStore.groupID)) {
        self.directory = directory
    }

    var fileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    func load() -> ComplicationSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(ComplicationSnapshot.self, from: data)
    }

    @discardableResult
    func save(_ snapshot: ComplicationSnapshot) -> Bool {
        guard let url = fileURL else { return false }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(snapshot) else { return false }
        return ProtectedFile.write(data, to: url)
    }

    /// Removes the snapshot (sign-out, a 401).
    func wipe() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Atomic writes with `completeUntilFirstUserAuthentication` protection and `isExcludedFromBackup`: how every Watch file is stored.
nonisolated enum ProtectedFile {
    @discardableResult
    static func write(_ data: Data, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = url
            try target.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    static func isExcludedFromBackup(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
    }
}
