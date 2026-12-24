#if DEBUG
import Foundation
import SwiftUI

/// Debug builds only: `LULL_WATCH_DEMO=<scenario>` fills the Watch with made-up data and no network, so each screen can be looked at (and
/// photographed) in the simulator. Scenarios: awake (cue zone), precue, nap, overdue, night (asleep overnight), hold (mid-hold), holdhint (quick-tap cue), wakein, timetowake, dreamfeed, dreamoverdue, nursing, undo, history, detail, diaper, bottle, breast, babies, aod, reconnect, feednow, feednowfallback.
/// LUL-53: asleeplong (asleep 1 h 26 m, wake ahead), feedin, bedtimein, noplan (awake, no plan), nursingright, nursingnoside (no side), breastrunright (the breast sheet on the right), and
/// `LULL_WATCH_AOD=1` for the wrist-down look on any scenario. The baby is always the made-up "Arden" (CISO: mock data only).
enum WatchDemo {
    static var scenario: String? { ProcessInfo.processInfo.environment["LULL_WATCH_DEMO"] }
    /// The wrist-down (Always-On) look: `LULL_WATCH_DEMO=aod`, or `LULL_WATCH_AOD=1` with any demo scenario.
    static var forcesAOD: Bool { scenario == "aod" || (scenario != nil && ProcessInfo.processInfo.environment["LULL_WATCH_AOD"] == "1") }

    private struct OfflineTransport: WatchTransport {
        func data(for request: URLRequest) async throws -> (Data, URLResponse) { throw URLError(.notConnectedToInternet) }
    }

    private final class DemoVault: WatchTokenVault, WatchKeyVault, @unchecked Sendable {
        var token: String?
        var key: String?
        func setKey(_ value: String?) -> Bool { key = value; return true }
        func readKey() -> WatchKeyRead { key.map { .found($0) } ?? .notFound }
        func set(_ value: String?) -> Bool { token = value; return true }
        func read() -> String? { token }
    }

    @MainActor static func makeStore(_ scenario: String) -> WatchStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lullwatch-demo-\(UUID().uuidString)", isDirectory: true)
        let vault = DemoVault()
        if scenario != "reconnect" { vault.token = "lull_dt_demo" }
        let auth = WatchAuthStore(vault: vault)
        let arden = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000a1", name: "Arden", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["formula"], pronoun: "he", colorIndex: 0)
        let mia = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000a2", name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["breast"], pronoun: "she", colorIndex: 1)
        let ava = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000a3", name: "Ava", birthDate: "2026-11-17", dueDate: nil, feedingTypes: ["breast"], pronoun: "she", colorIndex: 2)
        let multi = scenario == "babies" || scenario == "multi"
        var snap = WatchSnapshot()
        snap.babies = multi ? [arden, mia, ava] : [arden]
        snap.activeBabyId = arden.id
        snap.lastMl = 120; snap.lastMilk = "formula"
        snap.volumeUnit = VolumeUnit.parse(ProcessInfo.processInfo.environment["LULL_VOLUME_UNIT"])   // LUL-34: oz for the screenshots

        let now = Date()
        func plan(sleepId: String? = nil, likely: TimeInterval, latest: TimeInterval, kind: String = PlanKind.nap) -> PlanUpdate {
            var row = PlanRow(id: "r1", kind: kind, earliest: now.addingTimeInterval(likely - 900), likely: now.addingTimeInterval(likely), latest: now.addingTimeInterval(latest),
                              hardLimit: nil, why: nil, gradient: nil, sleepEventId: sleepId, confidence: nil, volumeMl: nil)
            row.gradient = Gradient(idealDown: now.addingTimeInterval(likely), mustDownBy: now.addingTimeInterval(latest), shouldWakeBy: now.addingTimeInterval(latest), mustWakeBy: now.addingTimeInterval(latest + 1800))
            return PlanUpdate(plan: PlanDTO(rows: [row]))
        }
        func ev(_ type: String, _ minutesAgo: Double, end: Double? = nil, payload: [String: JSONValue] = [:], id: String = UUID().uuidString) -> EventDTO {
            EventDTO(id: id, type: type, start: now.addingTimeInterval(-minutesAgo * 60), end: end.map { now.addingTimeInterval(-$0 * 60) }, payload: payload, source: "tap", updatedAt: now)
        }
        func history() -> [EventDTO] {
            [ev(EventKind.sleep, 190, end: 140, payload: ["location": "crib"]),
             ev(EventKind.bottle, 130, end: 130, payload: ["takenMl": 120, "milk": "formula"]),
             ev(EventKind.diaper, 110, end: 110, payload: ["kind": "wet"]),
             ev(EventKind.breast, 100, end: 88),
             ev(EventKind.sleep, 80, end: 32, payload: ["location": "crib"]),
             ev(EventKind.bottle, 28, end: 28, payload: ["takenMl": 150, "milk": "formula"]),
             ev(EventKind.diaper, 25, end: 25, payload: ["kind": "dirty"]),
             ev(EventKind.stir, 12, payload: ["level": "stirring"]),
             ev(EventKind.bottle, 400, end: 400, payload: ["takenMl": 120, "milk": "formula"]),
             ev(EventKind.sleep, 520, end: 430, payload: ["location": "crib"])]
        }

        var events: [EventDTO] = []
        switch scenario {
        case "nap", "aod":
            let id = UUID().uuidString.lowercased()
            events = [ev(EventKind.sleep, 38, payload: ["location": "crib"], id: id), ev(EventKind.bottle, 70, end: 70, payload: ["takenMl": 120])]
            snap.plans[arden.id] = plan(sleepId: id, likely: 25 * 60, latest: 52 * 60)
        case "night", "hold", "holdhint", "wakein", "timetowake", "dreamfeed", "dreamoverdue":
            // asleep: bedtime row with put-down limits only (no wake gradient) overnight, else a real wake / dream feed target
            let id = UUID().uuidString.lowercased()
            let started: Double = scenario == "night" || scenario == "hold" || scenario == "holdhint" ? 190 : 100
            events = [ev(EventKind.sleep, started, payload: ["location": "crib"], id: id)]
            var bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: now.addingTimeInterval(-started * 60 - 900), likely: now.addingTimeInterval(-started * 60),
                              latest: now.addingTimeInterval(-started * 60 + 900), hardLimit: now.addingTimeInterval(-started * 60 + 1800), why: nil, gradient: nil,
                              sleepEventId: id, confidence: nil, volumeMl: nil)
            var rows = [bed]
            switch scenario {
            case "wakein": bed.gradient = Gradient(shouldWakeBy: now.addingTimeInterval(24 * 60), mustWakeBy: now.addingTimeInterval(54 * 60)); rows = [bed]
            case "timetowake": bed.gradient = Gradient(shouldWakeBy: now.addingTimeInterval(-6 * 60), mustWakeBy: now.addingTimeInterval(24 * 60)); rows = [bed]
            case "dreamfeed", "dreamoverdue":
                let at: Double = scenario == "dreamfeed" ? 35 : -20
                rows.append(PlanRow(id: "dream", kind: PlanKind.dreamFeed, earliest: now.addingTimeInterval((at - 15) * 60), likely: now.addingTimeInterval(at * 60),
                                    latest: now.addingTimeInterval((at + 30) * 60), hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil))
            default: break
            }
            snap.plans[arden.id] = PlanUpdate(plan: PlanDTO(rows: rows))
        case "overdue":
            events = [ev(EventKind.sleep, 200, end: 150, payload: ["location": "crib"])]
            snap.plans[arden.id] = plan(likely: -40 * 60, latest: -8 * 60)
        case "nursing", "breastrun":
            events = [ev(EventKind.breast, 8, payload: ["sides": ["left"]])]
        case "breastrunright":
            events = [ev(EventKind.breast, 8, payload: ["sides": ["right"]])]
        case "nursingright":
            events = [ev(EventKind.breast, 14, payload: ["sides": ["left", "right"]])]
        case "nursingnoside":
            events = [ev(EventKind.breast, 3)]
        case "asleeplong":
            // asleep 1 h 26 m with the wake 75 minutes ahead: bounded (put-down → wake-by), so the ring fills
            let id = UUID().uuidString.lowercased()
            events = [ev(EventKind.sleep, 86, payload: ["location": "crib"], id: id)]
            snap.plans[arden.id] = plan(sleepId: id, likely: -86 * 60, latest: 75 * 60)
        case "feedin":
            events = [ev(EventKind.sleep, 120, end: 60, payload: ["location": "crib"])]
            var rows = plan(likely: 90 * 60, latest: 110 * 60).plan?.rows ?? []
            rows.append(PlanRow(id: "f1", kind: PlanKind.feed, earliest: now.addingTimeInterval(10 * 60), likely: now.addingTimeInterval(25 * 60),
                                latest: now.addingTimeInterval(45 * 60), hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil))
            snap.plans[arden.id] = PlanUpdate(plan: PlanDTO(rows: rows))
        case "feednow", "feednowfallback":
            // LUL-134: Feed now counting 2h 40m since last feed ("since feed"), or fallback awake 1h 15m ("awake") with no last feed
            var feedEvents = [ev(EventKind.sleep, 135, end: 75, payload: ["location": "crib"])]
            if scenario == "feednow" {
                let fedAt = now.addingTimeInterval(-160 * 60)
                feedEvents.append(EventDTO(id: UUID().uuidString, type: EventKind.bottle, start: fedAt, end: fedAt,
                                           payload: ["takenMl": 120, "milk": "formula"], source: "tap", updatedAt: fedAt))
            }
            events = feedEvents
            var rows = plan(likely: 90 * 60, latest: 110 * 60).plan?.rows ?? []
            rows.append(PlanRow(id: "f-due", kind: PlanKind.feed, earliest: now.addingTimeInterval(-15 * 60), likely: now.addingTimeInterval(-5 * 60),
                                latest: now.addingTimeInterval(15 * 60), hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil))
            snap.plans[arden.id] = PlanUpdate(plan: PlanDTO(rows: rows, createdAt: now))
        case "bedtimein":
            events = [ev(EventKind.sleep, 200, end: 150, payload: ["location": "crib"])]
            snap.plans[arden.id] = plan(likely: 40 * 60, latest: 60 * 60, kind: PlanKind.bedtime)
        case "noplan":
            events = [ev(EventKind.sleep, 140, end: 80, payload: ["location": "crib"])]
        case "precue":
            events = [ev(EventKind.sleep, 120, end: 80, payload: ["location": "crib"])]
            snap.plans[arden.id] = plan(likely: 50 * 60, latest: 70 * 60)
        case "history", "detail":
            events = history()
            snap.plans[arden.id] = plan(likely: 25 * 60, latest: 50 * 60)
        default:
            events = [ev(EventKind.sleep, 120, end: 80, payload: ["location": "crib"])]
            snap.plans[arden.id] = plan(likely: 12 * 60, latest: 30 * 60)
        }
        if scenario == "dreamfeed" || scenario == "dreamoverdue", let i = snap.babies.firstIndex(where: { $0.id == arden.id }) { snap.babies[i].dreamFeed = .open }
        snap.events[arden.id] = events
        if multi {
            let sid = UUID().uuidString.lowercased()
            snap.events[mia.id] = [ev(EventKind.sleep, 34, payload: [:], id: sid)]
            snap.plans[mia.id] = plan(sleepId: sid, likely: 30 * 60, latest: 60 * 60)
            snap.events[ava.id] = [ev(EventKind.sleep, 150, end: 95)]
            snap.plans[ava.id] = plan(likely: 20 * 60, latest: 45 * 60)
        }
        WatchSnapshotStore(directory: dir).save(snap)
        let store = WatchStore(auth: auth, directory: dir, complication: ComplicationStore(directory: nil),
                               makeAPI: { WatchAPIClient(base: $0, session: OfflineTransport(), tokenProvider: { "lull_dt_demo" }) })
        store.sleep = { _ in try? await Task.sleep(for: .seconds(3600)) }
        if scenario == "history" || scenario == "detail" { store.page = .history }
        if scenario == "undo" { store.perform(.diaperWet) }
        return store
    }
}
#endif
