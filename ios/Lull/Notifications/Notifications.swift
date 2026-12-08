import UIKit
@preconcurrency import UserNotifications

enum NudgeCategory {
    static let putDown = "PUT_DOWN"
    static let wake = "WAKE"
    static let dreamFeed = "DREAM_FEED"
}

enum NotificationSetup {
    static func categories() -> Set<UNNotificationCategory> {
        func a(_ id: String, _ title: String) -> UNNotificationAction { UNNotificationAction(identifier: id, title: title, options: []) }
        return [
            UNNotificationCategory(identifier: NudgeCategory.wake,
                                   actions: [a("WAKING_NOW", "Waking now"), a("TEN_MORE", "10 more min"), a("LET_SLEEP", "Let him sleep")],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: NudgeCategory.putDown,
                                   actions: [a("PUTTING_DOWN", "Putting down"), a("TEN_MORE", "10 more min"), a("NOT_TIRED", "He's not tired")],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: NudgeCategory.dreamFeed,
                                   actions: [a("FEEDING", "Feeding"), a("SKIP", "Skip")],
                                   intentIdentifiers: [], options: []),
        ]
    }

    static func register() { UNUserNotificationCenter.current().setNotificationCategories(categories()) }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge, .timeSensitive])) ?? false
    }
}

/// Offline backup. The server's push is the main path; these exist for when the last sync failed.
final class LocalNudges {
    static let prefix = "local."
    var nightModeEnabled: () -> Bool = { UserDefaults.standard.bool(forKey: "nightMode") }
    var calendar = Calendar.current

    struct Point: Equatable {
        var id: String
        var date: Date
        var title: String
        var body: String
        var category: String
        /// "act" points are time-sensitive.
        var act: Bool
    }

    func points(plan: PlanDTO, now: Date) -> [Point] {
        var out: [Point] = []
        for row in plan.rows {
            let g = row.gradient
            switch row.kind {
            case PlanKind.dreamFeed:
                out.append(Point(id: "\(row.id).dream", date: row.likely, title: "Dream feed window", body: "Time for the dream feed?", category: NudgeCategory.dreamFeed, act: false))
            default:
                if let d = g?.mustDownBy { out.append(Point(id: "\(row.id).down", date: d, title: "Put him down now", body: "He is past the ideal window.", category: NudgeCategory.putDown, act: true)) }
                if let d = g?.shouldWakeBy { out.append(Point(id: "\(row.id).should", date: d, title: "Wake him by \(Fmt.clock(d))", body: "This protects the next nap and bedtime.", category: NudgeCategory.wake, act: false)) }
                if let d = g?.mustWakeBy { out.append(Point(id: "\(row.id).must", date: d, title: "Wake him now", body: "Lights up, sleep sack off, diaper, talk.", category: NudgeCategory.wake, act: true)) }
            }
        }
        return out.filter { $0.date > now }.sorted { $0.date < $1.date }
    }

    func isNight(_ d: Date) -> Bool {
        let h = calendar.component(.hour, from: d)
        return h >= 19 || h < 7
    }

    func schedule(plan: PlanDTO, now: Date = Date()) {
        let center = UNUserNotificationCenter.current()
        clear()
        let night = nightModeEnabled()
        for p in points(plan: plan, now: now).prefix(30) {
            let isNightPoint = night && isNight(p.date)
            if isNightPoint && !(p.act || p.category == NudgeCategory.dreamFeed) { continue }
            let c = UNMutableNotificationContent()
            c.title = p.title; c.body = p.body; c.categoryIdentifier = p.category
            c.threadIdentifier = "lull"
            c.interruptionLevel = isNightPoint ? .passive : (p.act ? .timeSensitive : .active)
            c.sound = isNightPoint ? nil : .default
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: Self.prefix + p.id, content: c, trigger: trigger))
        }
    }

    func clear() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { reqs in
            let ids = reqs.map(\.identifier).filter { $0.hasPrefix(LocalNudges.prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NotificationSetup.register()
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        AppEnvironment.shared.registerPush(token: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.actionIdentifier
        guard id != UNNotificationDefaultActionIdentifier, id != UNNotificationDismissActionIdentifier else { return }
        let store = AppEnvironment.shared.store
        store.handleNotificationAction(id)
        await store.flush()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
