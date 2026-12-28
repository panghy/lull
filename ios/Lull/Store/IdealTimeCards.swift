import Foundation

/// Home's own decision cards at the ideal time, before the server's push at must-down-by or should-wake-by:
///
/// - Put down: from a nap or bedtime row's ideal put-down time, while awake and with no sleep since its cue. Putting down / 10 more / Skip.
/// - Wake: from the ideal wake time while a nap runs: the sleep's start plus the planned length (should wake by − ideal down), never later
///   than should wake by. Wake now / 10 more / Let him sleep.
/// - Dream feed: while the ring says "Dream feed now" or "Dream feed overdue" (from its likely time until `LiveActivityProjection.feedEnd`,
///   an hour after it was due), at night and not over Must wake. Feeding / Skip, both answered on the server's prompt `<row>:dream_feed`
///   (category DREAM_FEED), as the push and Coming up's Skip do (`FeedPrediction.skipDecision`).
///
/// Everything comes from the plan and the log, so another phone's answer closes the card here too. An answer is a decision event with the
/// prompt `<row id>:ideal_down` or `:ideal_wake`. Any answer about the row since its cue (or the nap's start) counts, the server's prompts
/// included: 10 more hides the card for 10 minutes, anything else closes it for that row. 10 more and Putting down / Wake now stay on
/// Home's own prompts with no `sleepId`, so a snooze here is independent of the server's push snoozes. Skip and Let him sleep answer the
/// server's own prompts (`answerContext`): `<row>:must_down_by` with `skip` silences the put-down pushes; `<row>:should_wake_by` with
/// `let_sleep` and the nap's `sleepId` silences should-wake and cancels its snoozes (the hard must-wake reminder stays).
enum IdealTimeCards {
    static let putDownPoint = "ideal_down", wakePoint = "ideal_wake", dreamFeedPoint = "ideal_dream_feed"
    static let snooze: TimeInterval = 10 * 60
    /// A row this long past its ideal put-down time is an old plan: it asks nothing.
    static let putDownSlack: TimeInterval = 90 * 60
    /// Without a cue time, a sleep this long before the ideal time still counts as this row's.
    static let cueLead: TimeInterval = 30 * 60

    static func isLocal(_ id: String) -> Bool {
        id.hasSuffix(":" + putDownPoint) || id.hasSuffix(":" + wakePoint) || id.hasSuffix(":" + dreamFeedPoint)
    }

    /// The prompt (and sleep) an answer on Home's own card is logged against: Skip and Let him sleep go on the server's prompts for the row,
    /// so its pushes stop; the rest stay on the card's own prompt. Both of the dream feed's answers go on its server prompt with its category.
    static func answerContext(cardID: String, choice: String, openSleepID: String?) -> (promptId: String, sleepId: String?, category: String?) {
        let row = cardID.split(separator: ":").dropLast().joined(separator: ":")
        if cardID.hasSuffix(":" + dreamFeedPoint) { return ("\(row):dream_feed", nil, NudgeCategory.dreamFeed) }
        if choice == "skip", cardID.hasSuffix(":" + putDownPoint) { return ("\(row):must_down_by", nil, nil) }
        if choice == "let_sleep", cardID.hasSuffix(":" + wakePoint) { return ("\(row):should_wake_by", openSleepID?.lowercased(), nil) }
        return (cardID, nil, nil)
    }

    /// `feeds`, `isNight` and `overdueWake` are for the dream feed card: the predicted feeds as the ring shows them, Home's night, and
    /// whether Must wake is on.
    static func card(rows: [PlanRow], openSleep: EventDTO?, events: [EventDTO], now: Date, baby: BabyRef,
                     feeds: [FeedPrediction] = [], isNight: Bool = false, overdueWake: Bool = false) -> DecisionDTO? {
        let sleepCard = openSleep.map { wakeCard(rows: rows, sleep: $0, events: events, now: now, baby: baby) }
            ?? putDownCard(rows: rows, events: events, now: now, baby: baby)
        return sleepCard ?? dreamFeedCard(feeds: feeds, isNight: isNight, overdueWake: overdueWake, events: events, now: now, baby: baby)
    }

    /// While "Dream feed now" / "Dream feed overdue" shows (due, not past its window: switch on, not fed, not skipped), at night only and
    /// never over Must wake; an answer about the row on any phone closes it, before its feed arrives.
    private static func dreamFeedCard(feeds: [FeedPrediction], isNight: Bool, overdueWake: Bool, events: [EventDTO], now: Date,
                                      baby: BabyRef) -> DecisionDTO? {
        guard isNight, !overdueWake, let df = feeds.first(where: { $0.isDreamFeed && $0.isDueNow && !$0.isPastWindow }),
              open(rowID: df.id, since: df.earliest.addingTimeInterval(-FeedPrediction.earlyLead), sleepID: nil, events: events, now: now)
        else { return nil }
        let who = baby.name.flatMap { $0.isEmpty ? nil : $0 }
        return DecisionDTO(id: "\(df.id):\(dreamFeedPoint)", text: "Time for \(who.map { "\($0)'s" } ?? baby.possessive) dream feed", actions: [
            DecisionAction(id: "feeding", label: "Feeding", choice: "feeding"),
            DecisionAction(id: "skip", label: "Skip", choice: "skip"),
        ], deadline: nil)
    }

    private static func putDownCard(rows: [PlanRow], events: [EventDTO], now: Date, baby: BabyRef) -> DecisionDTO? {
        let due = rows.filter { r in
            guard r.isSleep, r.sleepEventId == nil else { return false }
            let ideal = r.gradient?.idealDown ?? r.likely
            return now >= ideal && now.timeIntervalSince(ideal) <= putDownSlack
        }.sorted { ($0.gradient?.idealDown ?? $0.likely) < ($1.gradient?.idealDown ?? $1.likely) }
        for r in due {
            let ideal = r.gradient?.idealDown ?? r.likely
            let since = min(r.gradient?.cueFrom ?? ideal, ideal.addingTimeInterval(-cueLead))
            // a sleep since the cue, even a short one, is this row's (or the parent's call)
            if events.contains(where: { $0.type == EventKind.sleep && !$0.deleted && $0.start >= since }) { continue }
            guard open(row: r, since: since, sleepID: nil, events: events, now: now) else { continue }
            let who = baby.name.flatMap { $0.isEmpty ? nil : $0 }
            let text = r.kind == PlanKind.bedtime ? "Bedtime for \(who ?? baby.object)" : "Time for \(who.map { "\($0)'s" } ?? baby.possessive) nap"
            return DecisionDTO(id: "\(r.id):\(putDownPoint)", text: text, actions: [
                DecisionAction(id: "putting_down", label: "Putting down", choice: "putting_down"),
                DecisionAction(id: "ten_more", label: "10 more minutes", choice: "ten_more"),
                DecisionAction(id: "skip", label: "Skip", choice: "skip"),
            ], deadline: nil)
        }
        return nil
    }

    private static func wakeCard(rows: [PlanRow], sleep s: EventDTO, events: [EventDTO], now: Date, baby: BabyRef) -> DecisionDTO? {
        guard let r = rows.first(where: { $0.isSleep && $0.sleepEventId?.lowercased() == s.id.lowercased() })
                ?? HomeModel.nearestSleepRow(to: s.start, rows: rows.filter { $0.sleepEventId == nil }),
              r.kind == PlanKind.nap, let by = r.gradient?.shouldWakeBy, let wake = idealWake(row: r, start: s.start, shouldWakeBy: by),
              now >= wake, open(row: r, since: s.start, sleepID: s.id, events: events, now: now) else { return nil }
        let who = baby.name.flatMap { $0.isEmpty ? nil : $0 } ?? baby.object
        return DecisionDTO(id: "\(r.id):\(wakePoint)", text: "Time to wake \(who)", actions: [
            DecisionAction(id: "waking_now", label: "Wake now", choice: "waking_now"),
            DecisionAction(id: "ten_more", label: "10 more minutes", choice: "ten_more"),
            DecisionAction(id: "let_sleep", label: DecisionText.answer(choice: "let_sleep", baby: baby), choice: "let_sleep"),
        ], deadline: nil)
    }

    /// The sleep's start plus the planned length (should wake by − ideal down), not later than should wake by.
    static func idealWake(row r: PlanRow, start: Date, shouldWakeBy by: Date) -> Date? {
        let planned = by.timeIntervalSince(r.gradient?.idealDown ?? r.likely)
        guard planned > 0 else { return nil }
        return min(start.addingTimeInterval(planned), by)
    }

    /// No answer about the row since `since` closes it, and no 10 more from the last 10 minutes hides it.
    private static func open(row r: PlanRow, since: Date, sleepID: String?, events: [EventDTO], now: Date) -> Bool {
        open(rowID: r.id, since: since, sleepID: sleepID, events: events, now: now)
    }

    private static func open(rowID: String, since: Date, sleepID: String?, events: [EventDTO], now: Date) -> Bool {
        let answers = events.filter { e in
            guard e.type == EventKind.decision, !e.deleted, !PrepareReminders.isFeedPrepDecision(e), e.start >= since else { return false }
            if e.text("promptId")?.hasPrefix("\(rowID):") == true { return true }
            if let sleepID, e.text("sleepId")?.lowercased() == sleepID.lowercased() { return true }
            return false
        }
        if answers.contains(where: { $0.text("choice") != "ten_more" }) { return false }
        if let last = answers.map(\.start).max(), now < last.addingTimeInterval(snooze) { return false }
        return true
    }
}
