import Foundation

/// Atomic writes with `completeUntilFirstUserAuthentication` protection and `isExcludedFromBackup`: how every file Lull shares with an
/// extension is stored (the Watch complication snapshot, the iPhone's Home Screen and Lock Screen widget snapshot). One copy, compiled
/// into the app, its widget extension, the Watch app and its complication, so the rules cannot drift apart.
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

    /// Deletes the file; true when nothing is left at `url`.
    @discardableResult
    static func remove(_ url: URL) -> Bool {
        try? FileManager.default.removeItem(at: url)
        return !FileManager.default.fileExists(atPath: url.path)
    }
}
