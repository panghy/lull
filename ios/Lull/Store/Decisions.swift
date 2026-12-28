import Foundation

/// What the parent picked on a decision banner, kept while the sheet it opened is up.
struct DecisionPick: Equatable {
    var decisionId: String?
    var question: String
    var answer: String
    var choice: String
    var category: String?
    var sleepId: String?
}

/// The sheet a decision choice opens: the normal ones, so the parent can set the time and nothing is logged until they confirm.
enum DecisionFollowUp: Equatable {
    case asleep
    case awake(SleepConfirm)
    case feed
}

/// A decision in plain words: the question and the answer the parent saw, or (for an older one) words made from its choice and prompt.
enum DecisionText {
    static let eventLoggingChoices: Set<String> = ["putting_down", "waking_now", "feeding"]
    /// The sleep or feed these choices logged already shows in the timeline and History, so the decision row would repeat it.
    /// Feed-prep reminder actions (`PREPARE_BOTTLE` / `:feed_prep`) only silence or snooze the reminder and never appear in the timeline or History.
    static func hidesInTimeline(_ e: EventDTO) -> Bool {
        guard e.type == EventKind.decision else { return false }
        return eventLoggingChoices.contains(e.text("choice") ?? "") || PrepareReminders.isFeedPrepDecision(e)
    }

    /// The words of the banner's buttons and the notification buttons (the server's labels are the same); "Let <him> sleep" follows the pronoun.
    static let answers = ["waking_now": "Wake now", "ten_more": "10 more minutes", "putting_down": "Putting down",
                          "not_tired": "Not tired", "feeding": "Feeding", "skip": "Skip"]

    static func answer(choice: String, baby: BabyRef = .they) -> String {
        if choice == "let_sleep" { return "Let \(baby.object) sleep" }
        return answers[choice] ?? choice.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces).capitalizedFirst
    }
    static func answer(_ e: EventDTO, baby: BabyRef = .they) -> String {
        if let a = e.text("answer"), !a.isEmpty, !looksLikeAnId(a) { return a }
        return answer(choice: e.text("choice") ?? "", baby: baby)
    }

    private enum Topic { case wake, putDown, feed, other }
    private static func topic(promptId: String?, category: String?, choice: String) -> Topic {
        let point = promptId.flatMap { $0.split(separator: ":").last.map(String.init) }?.lowercased() ?? ""
        if point.contains("wake") { return .wake }
        if point.contains("down") { return .putDown }
        if point.contains("dream") || point.contains("feed") { return .feed }
        switch category?.uppercased() {
        case "WAKE": return .wake
        case "PUT_DOWN": return .putDown
        case "DREAM_FEED": return .feed
        default: break
        }
        switch choice {
        case "waking_now", "let_sleep": return .wake
        case "putting_down", "not_tired": return .putDown
        case "feeding": return .feed
        default: return .other
        }
    }

    static func question(promptId: String?, category: String?, choice: String, baby: BabyRef) -> String {
        let who = baby.name.flatMap { $0.isEmpty ? nil : $0 } ?? baby.object
        switch topic(promptId: promptId, category: category, choice: choice) {
        case .wake: return "Wake \(who)?"
        case .putDown: return "Put \(who) down?"
        case .feed: return "Feed \(who)?"
        case .other: return "A question about \(who)"
        }
    }
    static func question(_ e: EventDTO, baby: BabyRef) -> String {
        if let q = e.text("question"), !q.isEmpty, !looksLikeAnId(q) { return q }
        return question(promptId: e.text("promptId"), category: e.text("category"), choice: e.text("choice") ?? "", baby: baby)
    }

    /// True for a UUID, a camelCase field name, a snake_case key or a "row-3:point" prompt id: never to be shown.
    static func looksLikeAnId(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.range(of: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", options: .regularExpression) != nil { return true }
        if t.range(of: "^[a-z]+[A-Z][A-Za-z]*$", options: .regularExpression) != nil { return true }     // sleepId, promptId
        if t.range(of: "^[a-z0-9]+(_[a-z0-9]+)+$", options: .regularExpression) != nil { return true }   // putting_down
        if t.range(of: "^[A-Za-z0-9-]+:[a-z_]+$", options: .regularExpression) != nil { return true }    // nap-3:should_wake_by
        return false
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// The read-only detail of a decision: the question, the answer, when and (when known) how. Nothing to edit.
enum DecisionDetail {
    struct Line: Equatable { var label: String; var value: String }
    static func lines(for e: EventDTO, baby: BabyRef, now: Date) -> [Line] {
        var out = [Line(label: "Question", value: DecisionText.question(e, baby: baby)), Line(label: "Answer", value: DecisionText.answer(e, baby: baby)),
                   Line(label: "When", value: EventText.when(e, now: now))]
        switch e.source {
        case "tap": out.append(Line(label: "How", value: "In the app"))
        case "notification": out.append(Line(label: "How", value: "From a notification"))
        case "widget": out.append(Line(label: "How", value: "From Lock Screen"))
        default: break
        }
        return out
    }
}
