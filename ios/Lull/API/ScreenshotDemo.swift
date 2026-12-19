import Foundation

/// The App Store screenshot demo family (1.0.2): mock data only, never a real child's records.
///
/// Arden (he, about 7 months) has a day on 8 December 2026 seen at a fixed 3:30 PM (`LULL_NOW`): up at 6:50 after a night from 7:30 PM,
/// a short morning nap (9:10–9:55, 45 minutes instead of his usual hour), nap 2 at 12:05–1:25, feeds and diapers logged by Alex (this
/// phone) and Sam (a second caregiver). The next nap is planned near 3:35 with sleepy cues from 3:20, and bedtime around 7:00.
///
/// `replanJSON` is an AUTHORED planner-style example for App Store screenshots, not a recorded model call: it is written by hand to the
/// planner's real output (`PlanUpdate`, server/lib/planner) — stable row ids, earliest/likely/latest, put-down zones, one plain "why"
/// per row and one calm status sentence (server/lib/planner/prompt.ts) — with no outcome promises and no medical claims.
/// `before` is the plan made when nap 1 started (9:11 AM); `after` is the re-plan made when that nap ended after 45 minutes (9:56 AM):
/// the next nap moves earlier and bedtime stays around 7:00. Times are written in America/New_York and replayed at the same wall-clock
/// times on the simulator's day (`MockAPIClient.useScreenshotDemo`).
enum ScreenshotDemo {
    static let label = "authored planner-style example for App Store screenshots"
    static let babyName = "Arden"
    /// The demo owner (this phone) and the second caregiver.
    static let ownerName = "Alex"
    static let caregiverName = "Sam"
    /// The time zone the fixture's times are written in.
    static let fixtureTimeZone = TimeZone(identifier: "America/New_York")!

    static let replanJSON = #"""
    {
      "label": "authored planner-style example for App Store screenshots",
      "before": {
        "plan": {
          "id": "5d0c7e2a-0000-4000-8000-00000000d102",
          "rows": [
            {"id": "nap-1", "kind": "nap", "earliest": "2026-12-08T08:55:00.000-05:00", "likely": "2026-12-08T09:10:00.000-05:00", "latest": "2026-12-08T09:25:00.000-05:00",
             "why": "About 2 h 20 min after he woke at 6:50.", "confidence": "high", "sleepEventId": "seed-nap0",
             "gradient": {"cueFrom": "2026-12-08T08:50:00.000-05:00", "idealDown": "2026-12-08T09:05:00.000-05:00", "mustDownBy": "2026-12-08T09:25:00.000-05:00",
                          "canWakeFrom": "2026-12-08T10:00:00.000-05:00", "shouldWakeBy": "2026-12-08T10:15:00.000-05:00", "mustWakeBy": "2026-12-08T10:30:00.000-05:00"}},
            {"id": "nap-2", "kind": "nap", "earliest": "2026-12-08T12:20:00.000-05:00", "likely": "2026-12-08T12:40:00.000-05:00", "latest": "2026-12-08T13:00:00.000-05:00",
             "why": "About 2 h 15 min after his morning nap.", "confidence": "medium",
             "gradient": {"cueFrom": "2026-12-08T12:20:00.000-05:00", "idealDown": "2026-12-08T12:35:00.000-05:00", "mustDownBy": "2026-12-08T12:55:00.000-05:00"}},
            {"id": "nap-3", "kind": "nap", "earliest": "2026-12-08T15:50:00.000-05:00", "likely": "2026-12-08T16:10:00.000-05:00", "latest": "2026-12-08T16:25:00.000-05:00",
             "why": "A short late nap to reach bedtime.", "confidence": "low",
             "gradient": {"cueFrom": "2026-12-08T15:50:00.000-05:00", "idealDown": "2026-12-08T16:05:00.000-05:00", "mustDownBy": "2026-12-08T16:20:00.000-05:00"}},
            {"id": "feed-1", "kind": "feed", "earliest": "2026-12-08T16:50:00.000-05:00", "likely": "2026-12-08T17:05:00.000-05:00", "latest": "2026-12-08T17:20:00.000-05:00",
             "why": "A bottle after the late nap.", "method": "bottle", "volumeMl": {"min": 110, "max": 130}, "confidence": "medium"},
            {"id": "feed-2", "kind": "feed", "earliest": "2026-12-08T18:15:00.000-05:00", "likely": "2026-12-08T18:30:00.000-05:00", "latest": "2026-12-08T18:45:00.000-05:00",
             "why": "A feed before bedtime.", "method": "breast", "confidence": "medium"},
            {"id": "bedtime", "kind": "bedtime", "earliest": "2026-12-08T18:45:00.000-05:00", "likely": "2026-12-08T19:00:00.000-05:00", "latest": "2026-12-08T19:15:00.000-05:00",
             "why": "His usual bedtime.", "confidence": "high",
             "gradient": {"cueFrom": "2026-12-08T18:40:00.000-05:00", "idealDown": "2026-12-08T19:00:00.000-05:00", "mustDownBy": "2026-12-08T19:20:00.000-05:00",
                          "canWakeFrom": "2026-12-09T05:30:00.000-05:00", "shouldWakeBy": "2026-12-09T06:45:00.000-05:00", "mustWakeBy": "2026-12-09T07:30:00.000-05:00"}}
          ],
          "dayStart": "2026-12-08T06:50:00.000-05:00",
          "status": "fresh",
          "createdAt": "2026-12-08T09:11:00.000-05:00"
        },
        "statusLine": "Asleep at 9:10. Let him sleep until about 10:15.",
        "activeStatuses": []
      },
      "after": {
        "plan": {
          "id": "5d0c7e2a-0000-4000-8000-00000000d103",
          "rows": [
            {"id": "nap-2", "kind": "nap", "earliest": "2026-12-08T11:50:00.000-05:00", "likely": "2026-12-08T12:10:00.000-05:00", "latest": "2026-12-08T12:30:00.000-05:00",
             "why": "A shorter wake window after his short morning nap.", "confidence": "medium",
             "gradient": {"cueFrom": "2026-12-08T11:50:00.000-05:00", "idealDown": "2026-12-08T12:05:00.000-05:00", "mustDownBy": "2026-12-08T12:25:00.000-05:00"}},
            {"id": "nap-3", "kind": "nap", "earliest": "2026-12-08T15:20:00.000-05:00", "likely": "2026-12-08T15:40:00.000-05:00", "latest": "2026-12-08T15:55:00.000-05:00",
             "why": "About 2 h 10 min after nap 2 ended.", "confidence": "medium",
             "gradient": {"cueFrom": "2026-12-08T15:20:00.000-05:00", "idealDown": "2026-12-08T15:35:00.000-05:00", "mustDownBy": "2026-12-08T15:55:00.000-05:00"}},
            {"id": "feed-1", "kind": "feed", "earliest": "2026-12-08T16:40:00.000-05:00", "likely": "2026-12-08T16:55:00.000-05:00", "latest": "2026-12-08T17:10:00.000-05:00",
             "why": "About 3 hours after his last bottle, once he is up from his nap.", "method": "bottle", "volumeMl": {"min": 110, "max": 130}, "confidence": "medium"},
            {"id": "feed-2", "kind": "feed", "earliest": "2026-12-08T18:15:00.000-05:00", "likely": "2026-12-08T18:30:00.000-05:00", "latest": "2026-12-08T18:45:00.000-05:00",
             "why": "A feed before bedtime.", "method": "breast", "confidence": "medium"},
            {"id": "bedtime", "kind": "bedtime", "earliest": "2026-12-08T18:45:00.000-05:00", "likely": "2026-12-08T19:00:00.000-05:00", "latest": "2026-12-08T19:15:00.000-05:00",
             "why": "His usual bedtime still fits the day.", "confidence": "high",
             "gradient": {"cueFrom": "2026-12-08T18:40:00.000-05:00", "idealDown": "2026-12-08T19:00:00.000-05:00", "mustDownBy": "2026-12-08T19:20:00.000-05:00",
                          "canWakeFrom": "2026-12-09T05:30:00.000-05:00", "shouldWakeBy": "2026-12-09T06:45:00.000-05:00", "mustWakeBy": "2026-12-09T07:30:00.000-05:00"}}
          ],
          "dayStart": "2026-12-08T06:50:00.000-05:00",
          "status": "fresh",
          "createdAt": "2026-12-08T09:56:00.000-05:00"
        },
        "statusLine": "His morning nap was short, so I moved his next nap a little earlier, to 12:05, and kept bedtime around 7:00.",
        "activeStatuses": []
      }
    }
    """#

    struct Replan: Decodable {
        var label: String
        var before: PlanUpdate
        var after: PlanUpdate
    }

    static func replan() throws -> Replan {
        try LullJSON.decoder.decode(Replan.self, from: Data(replanJSON.utf8))
    }

    /// iPad #3 Ask Lull: one complete exchange (approved by Product & Design), replacing the old `LULL_SEED_CHAT=showcase` thread.
    /// Same ids and kinds as the thread it replaces. Times (seconds before the 3:30 PM clock): the plan changed at 9:56, when the short
    /// morning nap ended (the `after` re-plan); the parent wrote about it at 9:58 and Lull answered; the bottle at 2:00; the catnap question
    /// at 3:15.
    static let askLullChat: [(id: String, kind: String, text: String, secondsAgo: TimeInterval)] = [
        ("sc1", "work", "Lull updated the plan", 20040),
        ("sc2", "parent", "He woke early from his morning nap, about 45 minutes instead of his usual hour.", 19920),
        ("sc3", "model", "Thanks. I moved his second nap a little earlier, to 12:05, and kept bedtime around 7:00.", 19905),
        ("sc4", "parent", "He just finished a 120 ml bottle with Sam and seems happy.", 5400),
        ("sc5", "receipt", "Logged bottle · 120 ml formula", 5390),
        ("sc6", "model", "Logged. His next nap is planned near 3:35. Watch for sleepy cues from around 3:20.", 5375),
        ("sc7", "parent", "If he only takes a short catnap this afternoon, should bedtime move earlier?", 900),
        ("sc8", "work", "Lull updated the plan", 892),
        ("sc9", "model", "It can. If nap 3 is under 35 minutes, I'll plan bedtime nearer 6:45 instead of 7:00. If he skips it, starting the bedtime routine around 6:20 is a reasonable option.", 885),
    ]

    static func chat(now: Date) -> [ChatMessageDTO] {
        askLullChat.map { m in
            ChatMessageDTO(id: m.id, kind: m.kind, text: m.text, createdAt: now.addingTimeInterval(-m.secondsAgo),
                           undo: m.kind == "receipt" ? UndoOp(op: "delete", eventId: "x", event: nil) : nil)
        }
    }

    /// Outcome promises and medical claims the screenshot copy must never make (the planner's "do not promise", "no medical advice").
    static let bannedPhrases = ["usually buys", "steadier", "will sleep", "sleep through", "guarantee", "promise", "better sleep",
                                "longer sleep", "overtired", "catches up", "catch up", "doctor", "medicine", "dose", "treatment", "cure"]

    static func bannedPhrase(in text: String) -> String? {
        let t = text.lowercased()
        return bannedPhrases.first { t.contains($0) }
    }

    /// `date`'s wall-clock time in the fixture's zone, on the same calendar day offset from 8 December, placed on `day` in `calendar`.
    static func rebase(_ date: Date, onto day: Date, calendar: Calendar) -> Date {
        var src = Calendar(identifier: .gregorian); src.timeZone = fixtureTimeZone
        let c = src.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let anchor = src.date(from: DateComponents(year: 2026, month: 12, day: 8))!
        let dayOffset = src.dateComponents([.day], from: anchor, to: src.startOfDay(for: date)).day ?? 0
        let base = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: day))!
        return calendar.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0, of: base)!
    }

    static func rebase(_ row: PlanRow, onto day: Date, calendar: Calendar) -> PlanRow {
        func r(_ d: Date) -> Date { rebase(d, onto: day, calendar: calendar) }
        var out = row
        out.earliest = r(row.earliest); out.likely = r(row.likely); out.latest = r(row.latest); out.hardLimit = row.hardLimit.map(r)
        if var g = row.gradient {
            g.cueFrom = g.cueFrom.map(r); g.idealDown = g.idealDown.map(r); g.mustDownBy = g.mustDownBy.map(r)
            g.canWakeFrom = g.canWakeFrom.map(r); g.shouldWakeBy = g.shouldWakeBy.map(r); g.mustWakeBy = g.mustWakeBy.map(r)
            out.gradient = g
        }
        return out
    }

    static func rebase(_ plan: PlanDTO, onto day: Date, calendar: Calendar) -> PlanDTO {
        var p = plan
        p.rows = plan.rows.map { rebase($0, onto: day, calendar: calendar) }
        p.dayStart = plan.dayStart.map { rebase($0, onto: day, calendar: calendar) }
        p.createdAt = rebase(plan.createdAt, onto: day, calendar: calendar)
        return p
    }
}
