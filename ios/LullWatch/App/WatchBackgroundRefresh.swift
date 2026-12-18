import Foundation

/// The Watch's own background refresh (`.backgroundTask(.appRefresh(WatchBackgroundRefresh.identifier))`): with the iPhone away, the Watch
/// pulls over its own Wi-Fi or cellular and every complication's payload is rebuilt.
///
/// Signed out, demo, or the Keychain still locked before first unlock (no token readable): it returns at once, with no network call, no
/// `requestAuth`, no wipe and no new schedule. It reschedules only after a refresh that leaves the Watch signed in (a 401 during it stops the chain).
@MainActor
enum WatchBackgroundRefresh {
    nonisolated static let identifier = "baby.lull.app.watch.refresh"
    /// How far out the next refresh is asked for (watchOS may run it later).
    nonisolated static let interval: TimeInterval = 35 * 60

    /// Returns true when a next refresh was scheduled.
    @discardableResult
    static func run(store: WatchStore, isDemo: Bool, schedule: (Date) -> Void) async -> Bool {
        store.reloadAuthIfNeeded()
        guard store.isSignedIn, !isDemo else { return false }
        await store.refresh()
        guard store.isSignedIn, !isDemo else { return false }
        schedule(store.clock().addingTimeInterval(interval))
        return true
    }

    /// The first request of a launch (signed in, not a demo): the chain then keeps itself going.
    @discardableResult
    static func scheduleIfSignedIn(store: WatchStore, isDemo: Bool, schedule: (Date) -> Void) -> Bool {
        guard store.isSignedIn, !isDemo else { return false }
        schedule(store.clock().addingTimeInterval(interval))
        return true
    }
}
