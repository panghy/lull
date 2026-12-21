import SwiftUI

/// The one helper for every string about the baby: subject, object and possessive forms, the verb that goes with them, and the
/// baby's name where it reads better.
struct BabyRef: Equatable {
    var name: String?
    var pronoun: Pronoun

    init(name: String?, pronoun: Pronoun) { self.name = name; self.pronoun = pronoun }
    init(baby: BabyDTO?) { self.init(name: baby?.name, pronoun: Pronoun(raw: baby?.pronoun) ?? .they) }
    static let they = BabyRef(name: nil, pronoun: .they)

    private func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    var subject: String { pronoun.rawValue }
    var Subject: String { cap(subject) }
    var object: String { switch pronoun { case .he: "him"; case .she: "her"; case .they: "them" } }
    var possessive: String { switch pronoun { case .he: "his"; case .she: "her"; case .they: "their" } }
    var Possessive: String { cap(possessive) }
    var isForm: String { pronoun == .they ? "they are" : "\(subject) is" }
    var Is: String { cap(isForm) }
    var contraction: String { pronoun == .they ? "they're" : "\(subject)'s" }
    var Contraction: String { cap(contraction) }
    /// A verb that agrees with the pronoun: "stay" is "stays" for he and she, "stay" for they.
    func verb(_ base: String) -> String { pronoun == .they ? base : base + "s" }
    /// "was" or "were"
    var was: String { pronoun == .they ? "were" : "was" }

    /// The name when there is one, else `fallback` (the pronoun form that reads right in that place).
    func nameOr(_ fallback: String) -> String {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? fallback : n
    }
    /// The name to lead an alert with: the name when there is one of at most 20 characters, else nil (the pronoun stands in, so the
    /// time in a title is not cut off).
    var alertName: String? {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty || n.count > 20 ? nil : n
    }
    /// "Milo is" after a name (one person, also for they), else "He is" / "She is" / "They are".
    var alertIs: String { alertName.map { "\($0) is" } ?? Is }
    var alertWho: String { alertName ?? object }
    var possessiveName: String { let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""; return n.isEmpty ? possessive : "\(n)'s" }
}

/// Body of a `PATCH /api/baby` that changes only the pronoun.
struct BabyPatch: Encodable, Equatable {
    var pronoun: Pronoun
}

enum LogText {
    static func didntFinish(_ b: BabyRef) -> String { "\(b.Subject) didn't finish" }
    static func drank(_ b: BabyRef) -> String { "\(b.Subject) drank" }
    static func asleepButton(_ b: BabyRef) -> String { "\(b.Contraction) asleep" }
    static func awakeButton(_ b: BabyRef) -> String { "\(b.Contraction) awake" }
    static func alreadyAsleep(_ b: BabyRef) -> String { "\(b.Is) already asleep (another phone logged it)." }
    static func feedEnded(_ time: String, _ b: BabyRef) -> String { "Feed ended at \(time) when \(b.nameOr(b.subject)) fell asleep" }
    static func feedEnded(at: Date, calendar: Calendar = .current, _ b: BabyRef) -> String { feedEnded(Fmt.time(at, calendar: calendar), b) }
}

enum OnboardingText {
    // LUL-121: the night card
    static let nightTitle = "How's tonight going?"
    static let nightSubtitle = "So the first plan starts from right now."
    static func rightNow(_ b: BabyRef) -> String { "Right now, \(b.nameOr("your baby")) is…" }
    static func asleepSince(_ d: Date, calendar: Calendar) -> String { "Asleep since \(Fmt.time(d, calendar: calendar))" }
    static let nightExample = "For example: a 40-minute nap around 3."
    static let napAfterBedtime = "A nap can't be after bedtime."
    static func napAfterWake(_ b: BabyRef) -> String { "A nap can't be after \(b.subject) woke up." }
    static func nameField(_ b: BabyRef) -> String { BabyLook.name(b.name) == nil ? "\(b.Possessive) name" : "Name" }
    static func tellMeAbout(_ b: BabyRef) -> String { "Tell me about \(b.object)" }
    static func tellSubtitle(_ b: BabyRef) -> String { "A few facts, so the plan fits \(b.possessive) age." }
    static func addName(_ b: BabyRef) -> String { "Add \(b.possessive) name." }
    static func chooseBirthDate(_ b: BabyRef) -> String { "Choose \(b.possessive) birth date." }
    static func birthDateInFuture(_ b: BabyRef) -> String { "\(b.Possessive) birth date cannot be in the future." }
    static func dueFar(_ b: BabyRef) -> String { "That due date is far from \(b.possessive) birth date. Check it." }
    static func bornEarly(_ b: BabyRef) -> String { "\(b.Subject) \(b.was) born early" }
    static func correctedAge(_ b: BabyRef) -> String { "Lull uses it for \(b.possessive) corrected age." }
    static func howFed(_ b: BabyRef) -> String { b.pronoun == .they ? "How are they fed?" : "How is \(b.subject) fed?" }
    static func pickFed(_ b: BabyRef) -> String { b.pronoun == .they ? "Pick how they are fed." : "Pick how \(b.subject) is fed." }
    static func napBeforeWake(_ b: BabyRef) -> String { "A nap starts before \(b.subject) woke up." }
    static func questionsFor(_ b: BabyRef) -> String { "Lull is thinking of questions for \(b.object)…" }
    static func firstPlan(_ b: BabyRef) -> String { "Making \(b.possessive) first plan" }
    static func logDay(_ b: BabyRef) -> String { "You can log \(b.possessive) day now. The first plan shows on Home as soon as Lull can make it." }
    static func putDownAndWake(_ b: BabyRef) -> String {
        "Lull can tell you when to put \(b.object) down and when to wake \(b.object), also when the app is closed. Allow notifications to get those nudges."
    }
    static func example(_ b: BabyRef) -> String { "For example: \(b.subject) napped from 9:10 to 10:20." }
    static let choosePronoun = "Choose he, she or they."
}

/// The question at the end of adding a baby: show the new one now, or stay with the one on screen. Either baby can be without a
/// name (or with a blank one): two babies are in play, so a pronoun would be ambiguous and "the new baby" / "the other baby" stand in.
enum AddBabyText {
    static func title(newName: String?, planReady: Bool) -> String {
        let who = BabyLook.name(newName) ?? "The new baby"
        return planReady ? "\(who)’s first plan is ready" : "\(who) is added"
    }
    static func message(newName: String?, current: BabyRef) -> String {
        let new = BabyLook.name(newName) ?? "the new baby"
        let cur = BabyLook.name(current.name) ?? "The other baby"
        return "Show \(new) on Home now? \(cur)’s plan keeps running, and \(current.possessive) alerts still come."
    }
    static func show(newName: String?) -> String { "Show \(BabyLook.name(newName) ?? "the new baby")" }
    static func stay(current: BabyRef) -> String { "Stay with \(BabyLook.name(current.name) ?? "the other baby")" }
    /// When the baby on screen was removed on another phone, and the next one shows.
    static func removedElsewhere(name: String?, next: String?) -> String {
        "\(BabyLook.name(name) ?? "That baby") was removed on another phone. Now showing \(BabyLook.name(next) ?? "your other baby")."
    }
}

/// Where Return closes the keyboard, and what it does.
enum KeyboardPolicy {
    enum Field { case babyName, key, chat, note }
    enum Key: Equatable { case done, send }
    static func key(for f: Field) -> Key { f == .chat ? .send : .done }
    static func submitLabel(for f: Field) -> SubmitLabel { key(for: f) == .send ? .send : .done }
}
