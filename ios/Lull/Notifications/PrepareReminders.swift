import Foundation
@preconcurrency import UserNotifications

/// The prepare-bottle alert's category and buttons.
enum PrepareCategory {
    static let id = "PREPARE_BOTTLE"
    static let logNow = "PREP_LOG_NOW"
    static let snooze = "PREP_SNOOZE"
    static let skip = "PREP_SKIP"

    static var category: UNNotificationCategory {
        func a(_ id: String, _ title: String) -> UNNotificationAction { UNNotificationAction(identifier: id, title: title, options: []) }
        return UNNotificationCategory(identifier: id, actions: [a(logNow, "Log it now"), a(snooze, "Remind me in 10 min"), a(skip, "Skip this feed")],
                                      intentIdentifiers: [], options: [])
    }
}

/// Settings → Notifications → "Remind me to prepare bottles": a local alert "How early" before each predicted bottle ("Prepare about
/// 120 ml", "Theo's feed at 2:40 PM", "Lull · window 2:25 – 2:55 PM"). The server sends no alerts for feeds, so the phone schedules these
/// from each plan, for the baby on screen.
final class PrepareReminders {
    static let prefix = "prep."
    static let snoozePrefix = "prep.snooze."
    static let leadOptions = [5, 10, 15, 20, 30, 45]
    static let defaultLead = 15
    static let snoozeSeconds: TimeInterval = 10 * 60

    let center: NudgeCenter
    var calendar = Calendar.current
    var baby: () -> BabyRef = { .they }
    var babyID: () -> String? = { nil }
    var severalBabies: () -> Bool = { false }
    /// Bumped by every schedule and clear: a slower callback from an older call does nothing.
    private var generation = 0

    init(center: NudgeCenter = SystemNudgeCenter()) { self.center = center }

    struct Point: Equatable {
        /// The feed (`FeedPrediction.loggedKey`): what Log it now and Skip this feed act on.
        var key: String
        var date: Date
        var title: String
        var subtitle: String
        var body: String
    }

    /// One alert per predicted bottle still ahead, `lead` minutes before its likely time: not for a breast feed, a feed already due, a
    /// skipped one, or one whose alert time has passed. Not for the dream feed: it has its own alert ("Dream feed window", the server's
    /// push and `LocalNudges`).
    func points(feeds: [FeedPrediction], now: Date, lead: Int, skipped: Set<String>) -> [Point] {
        let b = baby(), several = severalBabies()
        let whose = b.alertName.map { "\($0)'s" } ?? b.Possessive
        return feeds.compactMap { f in
            let bottle = f.method == .bottle || (f.method == .unknown && f.amountMl != nil)
            let key = FeedPrediction.loggedKey(f)
            let at = f.likely.addingTimeInterval(-Double(lead) * 60)
            guard bottle, !f.isDreamFeed, !f.isDueNow, at > now, !skipped.contains(key) else { return nil }
            let what = f.amountMl.map { "Prepare about \(f.unit.format($0))" } ?? "Prepare a bottle"
            return Point(key: key, date: at, title: several ? "\(b.alertName ?? "Baby"): \(what)" : what,
                         subtitle: "Lull · window \(RingText.spacedRange(f.earliest, f.latest, calendar: calendar))",
                         body: "\(whose) feed at \(RingText.time(f.likely, calendar: calendar))")
        }
    }

    func content(_ p: Point) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = p.title; c.subtitle = p.subtitle; c.body = p.body
        c.categoryIdentifier = PrepareCategory.id
        c.threadIdentifier = "lull"
        var info: [String: Any] = ["prediction": p.key]
        if let id = babyID() { info["babyId"] = id }
        c.userInfo = info
        // Prepare reminders are never time-sensitive: only must-put-down and must-wake alerts use .timeSensitive.
        c.interruptionLevel = .active
        c.sound = .default
        return c
    }

    func requests(_ points: [Point]) -> [UNNotificationRequest] {
        points.prefix(20).map { p in
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.date)
            return UNNotificationRequest(identifier: Self.prefix + p.key, content: content(p), trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
        }
    }

    /// Replaces the pending alerts with the ones for `feeds` (none when off). A snoozed alert stays while its feed is still predicted (not
    /// logged, skipped or dropped by the plan) and the setting is on.
    func schedule(feeds: [FeedPrediction], now: Date, enabled: Bool, lead: Int, skipped: Set<String>) {
        generation += 1
        let gen = generation
        let reqs = enabled ? requests(points(feeds: feeds, now: now, lead: lead, skipped: skipped)) : []
        let current = Set(feeds.map(FeedPrediction.loggedKey))
        center.pendingIDs { [weak self] ids in
            guard let self, gen == self.generation else { return }
            let stale = ids.filter { id in
                guard id.hasPrefix(Self.prefix) else { return false }
                guard id.hasPrefix(Self.snoozePrefix) else { return true }
                let key = String(id.dropFirst(Self.snoozePrefix.count))
                return !enabled || skipped.contains(key) || !current.contains(key)
            }
            self.center.remove(stale)
            for r in reqs { self.center.add(r) }
        }
    }

    /// Remind me in 10 min: the same alert again in 10 minutes.
    func snooze(_ content: UNNotificationContent, now: Date) {
        guard let key = content.userInfo["prediction"] as? String, let c = content.mutableCopy() as? UNMutableNotificationContent else { return }
        let id = Self.snoozePrefix + key
        center.remove([id])
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: Self.snoozeSeconds, repeats: false)))
    }

    /// Signed out, or another baby on screen: none.
    func clear() {
        generation += 1
        let gen = generation
        center.pendingIDs { [weak self] ids in
            guard let self, gen == self.generation else { return }
            self.center.remove(ids.filter { $0.hasPrefix(Self.prefix) })
        }
    }
}

extension AppStore {
    /// A prepare alert's button. Log it now logs the bottle now (as Log it does: the amount to offer, Undo) and returns it; Skip this feed
    /// remembers the feed on this phone, so its alert is not scheduled again (the prediction stays). Remind me in 10 min is the alerts'
    /// own (`PrepareReminders.snooze`). Nil when nothing was logged.
    @discardableResult
    func handlePrepareAction(_ id: String, userInfo: [AnyHashable: Any]) async -> EventDTO? {
        guard signedIn, let key = userInfo["prediction"] as? String else { return nil }
        switch id {
        case PrepareCategory.skip:
            prefs.skipPrepare(key)
            return nil
        case PrepareCategory.logNow:
            // another baby's alert: that baby, and nothing for the one on screen if it cannot be shown
            if let b = userInfo["babyId"] as? String, b.lowercased() != currentBabyID {
                await openBaby(fromAlert: userInfo)
                guard b.lowercased() == currentBabyID else { return nil }
            }
            await refresh(timeout: 5)
            guard signedIn, let p = feedPredictions.first(where: { FeedPrediction.loggedKey($0) == key }) else { return nil }
            return logPredicted(p)
        default:
            return nil
        }
    }
}
