import Foundation

/// Settings of removed features that older builds left in `UserDefaults`.
enum LegacyDefaults {
    /// Night mode (the Sleep Focus filter, its override and the plain switch before it) is gone.
    static let nightModeKeys = ["nightModeFocus", "nightModeOverride", "nightMode"]
    static func removeNightMode(_ defaults: UserDefaults = .standard) {
        for k in nightModeKeys { defaults.removeObject(forKey: k) }
    }
}
