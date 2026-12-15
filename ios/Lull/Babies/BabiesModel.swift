import SwiftUI

/// How a baby reads in a row, a chip or a card: the initial, the colour, the age and the pronoun.
enum BabyLook {
    /// One per possible baby (a family has up to 8), the same on every phone: picked by the baby's colour slot from the server,
    /// which does not shift when a sibling is removed (by its place in the family's list, oldest first, from an older server).
    static let colours: [Color] = [
        Color(red: 0.71, green: 0.67, blue: 0.97),   // lavender
        Color(red: 0.58, green: 0.86, blue: 0.77),   // mint
        Color(red: 0.99, green: 0.83, blue: 0.40),   // sun
        Color(red: 0.98, green: 0.58, blue: 0.33),   // sunset
        Color(red: 0.90, green: 0.82, blue: 0.66),   // sand
        Color(red: 1.00, green: 0.55, blue: 0.53),   // coral
        Color(red: 0.66, green: 0.67, blue: 0.84),   // slate
        Color(red: 0.93, green: 0.66, blue: 0.86),   // rose
    ]

    static func colourIndex(of id: String, in babies: [BabyDTO]) -> Int {
        if let slot = babies.first(where: { $0.id == id })?.colorIndex, colours.indices.contains(slot) { return slot }
        return (babies.firstIndex { $0.id == id } ?? 0) % colours.count
    }
    static func colour(of id: String, in babies: [BabyDTO]) -> Color { colours[colourIndex(of: id, in: babies)] }

    /// The baby's name, or nil when there is none or it is blank (the server's name is optional).
    static func name(_ raw: String?) -> String? {
        let n = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? nil : n
    }
    /// The name where a label must show something (the chip, a row, a title): "Baby" when there is none.
    static func label(_ raw: String?) -> String { name(raw) ?? "Baby" }

    static func initial(_ name: String?) -> String {
        guard let c = name?.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(c).uppercased()
    }

    /// "3 days", "3 weeks", "6 months", "1 year", "16 months": how parents say a baby's age.
    static func age(birthDate: String?, now: Date, calendar: Calendar) -> String? {
        guard let birthDate, let born = OnboardingModel.date(birthDate, calendar: calendar) else { return nil }
        let g = BabyDraft.gregorian(like: calendar)
        let start = g.startOfDay(for: born), today = g.startOfDay(for: now)
        let months = g.dateComponents([.month], from: start, to: today).month ?? 0
        if months >= 1 {
            if months == 12 { return "1 year" }
            if months >= 24 { return "\(months / 12) years" }
            return months == 1 ? "1 month" : "\(months) months"
        }
        let days = max(0, g.dateComponents([.day], from: start, to: today).day ?? 0)
        if days < 14 { return days == 1 ? "1 day" : "\(days) days" }
        return "\(days / 7) weeks"
    }

    static func pronouns(_ raw: String?) -> String {
        switch Pronoun(raw: raw) ?? .they { case .he: "he/him"; case .she: "she/her"; case .they: "they/them" }
    }
}

/// The Babies section of Settings: who is listed, in which order, and whether another can be added.
enum BabiesModel {
    /// The limit when the server does not say (an older server, which allowed 8).
    static let defaultLimit = 8

    /// The baby on screen first, then the others, the most recently shown first (never shown: oldest first).
    static func rows(_ store: AppStore) -> [BabyDTO] {
        let current = store.babies.filter { $0.id == store.currentBabyID }
        let recent = store.recentBabies
        let others = store.babies.enumerated().filter { $0.element.id != store.currentBabyID }.sorted { a, b in
            switch (recent.firstIndex(of: a.element.id), recent.firstIndex(of: b.element.id)) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        return current + others
    }

    /// How many babies the family may have: the server's `maxBabies` (4 today), else 8.
    static func limit(_ store: AppStore) -> Int { store.maxBabies ?? defaultLimit }
    /// Add baby is the owner's (server #190): a caregiver does not see it.
    static func showsAdd(_ store: AppStore) -> Bool { store.isFamilyOwner }
    static func canAdd(_ store: AppStore) -> Bool { store.babies.count < limit(store) }

    /// Under a disabled Add baby, and for the server's 409 `baby_limit`.
    static func limitMessage(_ store: AppStore) -> String { "Up to \(limit(store)) babies." }
    /// Only the limit has something to say.
    static func footnote(_ store: AppStore) -> String? {
        guard showsAdd(store) else { return "Only \(store.familyOwnerName ?? "the family's owner") can add or remove a baby." }
        return canAdd(store) ? nil : limitMessage(store)
    }

    /// "6 months · he/him"
    static func subtitle(_ b: BabyDTO, now: Date, calendar: Calendar) -> String {
        [BabyLook.age(birthDate: b.birthDate, now: now, calendar: calendar), BabyLook.pronouns(b.pronoun)].compactMap { $0 }.joined(separator: " · ")
    }
}

extension BabyDraft {
    /// The card of a baby the server has: its facts, with the dates chosen.
    init(baby b: BabyDTO, now: Date, calendar: Calendar) {
        self.init(now: now, calendar: calendar)
        name = b.name ?? ""
        pronoun = Pronoun(raw: b.pronoun)
        if let d = b.birthDate.flatMap({ OnboardingModel.date($0, calendar: calendar) }) { birthDate = d; birthDateChosen = true }
        if let d = b.dueDate.flatMap({ OnboardingModel.date($0, calendar: calendar) }) { hasDueDate = true; dueDate = d }
        feeding = Set(b.feedingTypes)
        dreamFeedOn = b.dreamFeed == .open; initialDreamFeedOn = dreamFeedOn
    }
}

/// A baby's card, opened from Settings: change the facts, make the baby current, or remove it for good.
@MainActor @Observable final class BabyCardModel {
    let baby: BabyDTO
    let store: AppStore
    let api: APIClient
    let calendar: Calendar
    var draft: BabyDraft
    private let original: BabyDraft
    var busy = false
    var error: String?

    init(baby: BabyDTO, store: AppStore, api: APIClient, calendar: Calendar = .current) {
        self.baby = baby; self.store = store; self.api = api; self.calendar = BabyDraft.gregorian(like: calendar)
        let d = BabyDraft(baby: baby, now: store.now, calendar: self.calendar)
        draft = d; original = d
    }

    var isCurrent: Bool { baby.id == store.currentBabyID }
    /// Any baby but the last (the server refuses that one: 409 `last_baby`). Removing the one on screen shows another first.
    /// Remove is the owner's (server #190), and never the last baby.
    var canRemove: Bool { store.babies.count > 1 && store.isFamilyOwner }
    /// Removing the baby on screen: the one shown instead (the most recently shown, else the next in the list). Nil for another baby.
    var nextBaby: BabyDTO? { isCurrent ? store.nextBaby(after: baby.id) : nil }
    /// Save is off until something changed.
    var changed: Bool { draft.fields(calendar: calendar) != original.fields(calendar: calendar) }

    private var ref: BabyRef { BabyRef(name: draft.name.isEmpty ? baby.name : draft.name, pronoun: draft.pronoun ?? Pronoun(raw: baby.pronoun) ?? .they) }
    var name: String { BabyLook.name(baby.name) ?? "this baby" }
    var removeTitle: String { "Remove \(name)?" }
    var removeMessage: String {
        "\(ref.Possessive) plan, log and chats are deleted from Lull for everyone signed in. This cannot be undone."
            + (nextBaby.map { " Lull then shows \(BabyLook.name($0.name) ?? "your other baby")." } ?? "")
    }
    var currentNote: String { "Lull says \(ref.subject) about \(name) in its lines and alerts." }

    /// "6 months · current baby"
    var subtitle: String {
        [BabyLook.age(birthDate: baby.birthDate, now: store.now, calendar: calendar), isCurrent ? "current baby" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    @discardableResult
    func save() async -> Bool {
        if let problem = draft.validationError(now: store.now, calendar: calendar) { error = problem; return false }
        busy = true; error = nil
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            let saved = try await api.updateBaby(id: baby.id, draft.fields(calendar: calendar))
            guard store.currentEpoch == epoch || store.babies.contains(where: { $0.id == baby.id }) else { return false }
            store.babyEdited(saved.baby)
            store.expectReplan(at: saved.replanAt, baby: saved.baby.id)   // the Dream feed switch: the server plans again
            return true
        } catch {
            if (error as? APIError) == .unauthorized { store.handleUnauthorized(epoch: epoch); return false }
            if let e = error as? APIError, e.isBabyNotFound { store.forgetBaby(baby.id, name: baby.name); self.error = "\(name) is no longer in your family."; return false }
            self.error = Self.message(error, what: "save that")
            return false
        }
    }

    func makeCurrent() { store.switchBaby(to: baby.id) }

    /// Removes the baby for good. The baby on screen: the other baby shows first, then the delete is sent; if it fails, the other baby
    /// stays on screen with the error (the parent chose to leave this one; the card offers Remove again).
    @discardableResult
    func remove() async -> Bool {
        guard store.babies.count > 1 else { return false }
        if isCurrent {
            guard let next = nextBaby else { return false }
            store.switchBaby(to: next.id)
        }
        busy = true; error = nil
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            try await api.deleteBaby(id: baby.id)
            store.forgetBaby(baby.id, name: baby.name)
            return true
        } catch {
            if (error as? APIError) == .unauthorized { store.handleUnauthorized(epoch: epoch); return false }
            if OwnerOnly.isRefusal(error) { self.error = OwnerOnly.removeNote(ownerName: store.familyOwnerName); return false }
            if let e = error as? APIError, e.code == "last_baby" { self.error = "\(name) is the only baby, so it cannot be removed."; return false }
            if let e = error as? APIError, e.isBabyNotFound { store.forgetBaby(baby.id, name: baby.name); return true }
            self.error = Self.message(error, what: "remove \(name)")
            return false
        }
    }

    static func message(_ error: Error, what: String) -> String {
        if let e = error as? APIError, e == .offline { return "No connection. Check it and try again." }
        return "Lull could not \(what). Try again in a moment."
    }
}

extension BabyDTO: Identifiable {}

/// The dream feed switch on a baby's card.
enum DreamFeedText {
    /// The switch: "Can dream feed him / her / them" (the pronoun of the baby, like "He was born early").
    static func label(_ b: BabyRef) -> String { "Can dream feed \(b.object)" }
    /// The hint card's title.
    static let cardTitle = "Dream feed"
    /// VoiceOver's name for the info icon.
    static let infoLabel = "About dream feeds"
    /// The hint card's text, in the baby's pronoun.
    static func explanation(_ b: BabyRef) -> String {
        "A dream feed is a feed you give while \(b.subject) \(b.verb("stay")) asleep, usually before your own bedtime, so \(b.possessive) next stretch of sleep lasts longer. "
            + "When it\u{2019}s on, Lull may plan one when it fits \(b.possessive) nights. Night feeds still show when \(b.subject) \(b.verb("wake"))."
    }
}
