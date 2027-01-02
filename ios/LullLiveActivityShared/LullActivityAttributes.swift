import Foundation
#if canImport(ActivityKit)
import ActivityKit
#else
/// watchOS has no ActivityKit: the Watch app reads the same content state (and the deep links below) through this stand-in.
protocol ActivityAttributes: Codable, Hashable {
    associatedtype ContentState: Codable, Hashable
}
#endif

/// One Live Activity per baby. The attributes never change once the activity starts (ActivityKit forbids it), so they hold only the
/// baby's id; everything that can change (the name, the colour, the phase) is in the content state.
nonisolated struct LullActivityAttributes: ActivityAttributes {
    /// The baby's id, lower-cased.
    var babyId: String

    /// The wire contract with the server's `projectLiveActivityState` (`aps["content-state"]`): camelCase keys, times as Unix seconds.
    /// `localFeedPausedSec` and `localUndo` are this phone's own: the server never sends them.
    struct ContentState: Codable, Hashable, Sendable {
        var schemaVersion: Int = 1
        var babyName: String
        var babyColorIndex: Int
        var showBabyName: Bool
        /// A `LullActivityPhase` raw value. Kept as text so a phase from a newer server still decodes.
        var phase: String
        var openEventId: String?
        var planRowId: String?
        var isNight: Bool?
        var isBedtime: Bool?
        var isDreamFeed: Bool?
        /// `put_down_soon` only: true once `now >= cueFrom` ; nil/false before it. LUL-79: the words are "Nap in" either way; the Watch face's "Nap soon" and tint follow it. Optional so v1.0 payloads still decode.
        var inCueZone: Bool? = nil
        /// "bottle" or "breast".
        var feedMethod: String?
        var feedAmountMl: Int?
        /// LUL-34: the family's volume unit ("oz"); nil (or "ml") reads as millilitres, so a v1.0 payload still decodes. The amount stays whole ml.
        var volumeUnit: String? = nil
        /// LUL-57: true when the family has two babies or more (the server's `familyBabyCount >= 2`); absent otherwise, so a single baby (or a
        /// v1.0 server) draws no baby dot or initial in the Island.
        var isMultiBaby: Bool? = nil
        /// "left" or "right".
        var feedSide: String?
        /// LUL-136: the side to start a predicted breast feed on ("left" or "right"); absent for bottles, older payloads, or > 24 h since last breast feed.
        var suggestedSide: String? = nil
        /// LUL-111: true when the baby is in under-8w segmented night mode, so the night target reads `"Next feed ~1:30 AM"`.
        var segmentedNight: Bool? = nil
        var startedAt: Double?
        var windowStartAt: Double?
        var windowEndAt: Double?
        /// A `LullActivityTargetKind` raw value.
        var targetKind: String?
        var targetTimeAt: Double?
        var asleepSinceAt: Double?
        /// LUL-70: put-down and feed prompts while no sleep runs: when the baby last woke (within 18 hours), for "Awake 2 hr, 5 min". Optional:
        /// an older server sends none.
        var awakeSinceAt: Double? = nil
        /// LUL-194: `feed_overdue` only: start of the latest live bottle or breast feed at or before now, within 24 hours (unix seconds). Optional:
        /// an older server sends none.
        var lastFeedAt: Double? = nil
        var staleAt: Double?
        /// Feeding seconds, frozen while the breast feed is paused on this phone.
        var localFeedPausedSec: Int?
        /// The 10-second Undo after a Lock Screen action.
        var localUndo: UndoBanner?

        init(schemaVersion: Int = 1, babyName: String, babyColorIndex: Int, showBabyName: Bool, phase: LullActivityPhase,
             openEventId: String? = nil, planRowId: String? = nil, isNight: Bool? = nil, isBedtime: Bool? = nil, isDreamFeed: Bool? = nil,
             feedMethod: String? = nil, feedAmountMl: Int? = nil, feedSide: String? = nil, startedAt: Double? = nil,
             windowStartAt: Double? = nil, windowEndAt: Double? = nil, targetKind: LullActivityTargetKind? = nil, targetTimeAt: Double? = nil,
             asleepSinceAt: Double? = nil, staleAt: Double? = nil, localFeedPausedSec: Int? = nil, localUndo: UndoBanner? = nil, inCueZone: Bool? = nil, volumeUnit: String? = nil, suggestedSide: String? = nil, segmentedNight: Bool? = nil, lastFeedAt: Double? = nil) {
            self.schemaVersion = schemaVersion; self.babyName = babyName; self.babyColorIndex = babyColorIndex; self.showBabyName = showBabyName
            self.phase = phase.rawValue; self.openEventId = openEventId; self.planRowId = planRowId; self.isNight = isNight
            self.isBedtime = isBedtime; self.isDreamFeed = isDreamFeed; self.feedMethod = feedMethod; self.feedAmountMl = feedAmountMl
            self.feedSide = feedSide; self.suggestedSide = suggestedSide; self.segmentedNight = segmentedNight; self.startedAt = startedAt; self.windowStartAt = windowStartAt; self.windowEndAt = windowEndAt
            self.targetKind = targetKind?.rawValue; self.targetTimeAt = targetTimeAt; self.asleepSinceAt = asleepSinceAt; self.lastFeedAt = lastFeedAt; self.staleAt = staleAt
            self.localFeedPausedSec = localFeedPausedSec; self.localUndo = localUndo; self.inCueZone = inCueZone
            self.volumeUnit = volumeUnit
        }

        var phaseKind: LullActivityPhase? { LullActivityPhase(rawValue: phase) }
        var target: LullActivityTargetKind? { targetKind.flatMap(LullActivityTargetKind.init(rawValue:)) }
        var night: Bool { isNight == true }
        var multiBaby: Bool { isMultiBaby == true }
        /// How the amount reads: an unknown or missing unit is millilitres.
        var unit: VolumeUnit { VolumeUnit.parse(volumeUnit) ?? .ml }

        static func date(_ t: Double?) -> Date? { t.map { Date(timeIntervalSince1970: $0) } }
        var startedDate: Date? { Self.date(startedAt) }
        var windowStart: Date? { Self.date(windowStartAt) }
        var windowEnd: Date? { Self.date(windowEndAt) }
        var targetDate: Date? { Self.date(targetTimeAt) }
        var asleepSince: Date? { Self.date(asleepSinceAt) }
        var awakeSince: Date? { Self.date(awakeSinceAt) }
        var lastFeedDate: Date? { Self.date(lastFeedAt) }
        var staleDate: Date? { Self.date(staleAt) }

        /// The same state without this phone's own fields: what the server would send.
        var wire: ContentState { var s = self; s.localFeedPausedSec = nil; s.localUndo = nil; return s }
    }
}

/// "Awake logged · Undo": held on the card for 10 seconds after a Lock Screen action. `token` is checked before the card settles, so a
/// later tap (or the Undo itself) is never overwritten by an older wait.
nonisolated struct UndoBanner: Codable, Hashable, Sendable {
    var token: String
    var label: String
    /// A `LullActivityAction` raw value: what Undo reverses.
    var actionKind: String
    /// The events the action wrote or changed: deleted on Undo, or reopened (the sleep of Awake, the feed of Done).
    var targetEventIds: [String]
    /// The sleep that Awake (or Up for the day) ended: Undo reopens it.
    var sleepId: String?
    var expiresAt: Double
}

nonisolated enum LullActivityPhase: String, Codable, CaseIterable, Sendable {
    case nap, napStirring = "nap_stirring", napWakeSoon = "nap_wake_soon", napWakeOpen = "nap_wake_open"
    case napShouldWake = "nap_should_wake", napMustWake = "nap_must_wake", nightWakeSoon = "night_wake_soon"
    case putDownSoon = "put_down_soon", putDownIdeal = "put_down_ideal", putDownOverdue = "put_down_overdue"
    case feedUpcoming = "feed_upcoming", feedDue = "feed_due", feedOverdue = "feed_overdue", feedBreast = "feed_breast"

    var isSleep: Bool { [.nap, .napStirring, .napWakeSoon, .napWakeOpen, .napShouldWake, .napMustWake, .nightWakeSoon].contains(self) }
    var isPutDown: Bool { [.putDownSoon, .putDownIdeal, .putDownOverdue].contains(self) }
    var isFeedPrompt: Bool { self == .feedUpcoming || self == .feedDue || self == .feedOverdue }
}

nonisolated enum LullActivityTargetKind: String, Codable, CaseIterable, Sendable {
    case wakeIn = "wake_in", wakeOpen = "wake_open", wakeBy = "wake_by", wakeNow = "wake_now"
    case idealDown = "ideal_down", downBy = "down_by", napOverdue = "nap_overdue"
    case feedAt = "feed_at", feedNow = "feed_now", snoozed
}

/// What a Lock Screen button does. The intent carries it as text.
nonisolated enum LullActivityAction: String, Codable, CaseIterable, Sendable {
    /// `stir` for the open sleep.
    case stir
    /// `settled` for the open sleep (Back asleep).
    case settle
    /// Ends the open sleep: Awake by day, Up for the day by night.
    case awake
    /// Awake in the wake zone: the sleep ends and a `waking_now` decision is logged with it.
    case wakeNow = "wake_now"
    /// `ten_more` for the row (put-down, feed) or the sleep (wake zone).
    case tenMore = "ten_more"
    /// Opens a sleep (Asleep).
    case asleep
    /// Opens a breast feed.
    case startFeed = "start_feed"
    /// Logs the predicted bottle with its amount.
    case logBottle = "log_bottle"
    /// Skips a dream feed.
    case skip
    case pauseFeed = "pause_feed"
    case resumeFeed = "resume_feed"
    /// Ends the running breast feed (Done).
    case done
    case undo

    /// Pause and Resume change only this phone's timer: nothing to undo.
    var offersUndo: Bool { self != .pauseFeed && self != .resumeFeed && self != .undo }
}

/// Everything a Lock Screen button needs to act without opening the app, taken from the card it was on.
nonisolated struct LullActivityRequest: Equatable, Sendable {
    var babyId: String
    var action: LullActivityAction
    var eventId: String? = nil
    var rowId: String? = nil
    var isNight = false
    var amountMl: Int? = nil
    /// The prompt point of a `ten_more` (`must_down_by`, `should_wake`, `must_wake`, `feed`, `dream_feed`).
    var point: String? = nil
    /// The Undo banner's token (Undo only).
    var token: String? = nil
}

nonisolated enum LullDeepLink: Equatable, Sendable {
    /// `lull://baby/<id>`: that baby's Home.
    case baby(String)
    /// `lull://baby/<id>/feed/<rowId>`: that baby's Home, with the Feeding card of a predicted feed open; `lull://baby/<id>/feed`, the
    /// Feeding card.
    case feed(baby: String, rowId: String?)
    /// `lull://baby/<id>/sleep`: that baby's Home, with the Sleep entry open (Log Actual on an overdue put-down).
    case sleep(baby: String)

    static let scheme = "lull"

    var babyId: String {
        switch self { case .baby(let b), .feed(let b, _), .sleep(let b): b }
    }

    var url: URL {
        switch self {
        case .baby(let b): URL(string: "\(Self.scheme)://baby/\(b)")!
        case .feed(let b, nil): URL(string: "\(Self.scheme)://baby/\(b)/feed")!
        case .feed(let b, let r?):
            URL(string: "\(Self.scheme)://baby/\(b)/feed/\(r.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? r)")!
        case .sleep(let b): URL(string: "\(Self.scheme)://baby/\(b)/sleep")!
        }
    }

    /// Nil for any other link (an invite's universal link goes on to the join flow).
    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == "baby" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let raw = parts.first, UUID(uuidString: raw) != nil else { return nil }
        let id = raw.lowercased()
        if parts.count == 3, parts[1] == "feed", let row = parts[2].removingPercentEncoding, !row.isEmpty { self = .feed(baby: id, rowId: row); return }
        if parts.count == 2, parts[1] == "feed" { self = .feed(baby: id, rowId: nil); return }
        if parts.count == 2, parts[1] == "sleep" { self = .sleep(baby: id); return }
        guard parts.count == 1 else { return nil }
        self = .baby(id)
    }
}
