import Foundation

/// The note on a feed, a diaper or a sleep (`payload.note`): plain text on one line, trimmed, at most 280 characters as the server
/// counts them (UTF-16 units), no control characters (the server refuses a write with one, newlines included).
enum NoteText {
    static let maxLength = 280

    /// What the field holds as it is typed: control characters (a return, a tab) become spaces, and it stops at 280.
    static func limit(_ text: String) -> String {
        let oneLine = String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        return cap(oneLine)
    }

    /// What is saved: one line, trimmed, at most 280; nil when nothing is left.
    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let t = cap(limit(text).trimmingCharacters(in: .whitespacesAndNewlines))
        return t.isEmpty ? nil : t
    }

    /// Cut at whole characters, so an emoji is not split.
    private static func cap(_ s: String) -> String {
        guard s.utf16.count > maxLength else { return s }
        var out = ""
        for ch in s {
            if out.utf16.count + String(ch).utf16.count > maxLength { break }
            out.append(ch)
        }
        return out
    }
}

/// Who logged an entry, when it was someone else: their name ("Sam"). Nothing for your own entries, an unknown member, or one without a name.
enum LoggedBy {
    /// What VoiceOver reads for a name shown on its own: "Logged by Sam" (or "Answered by Sam").
    static func spoken(_ name: String, answered: Bool = false) -> String { (answered ? "Answered by " : "Logged by ") + name }
    static func text(memberId: String?, account: AccountDTO?) -> String? {
        guard let id = memberId?.lowercased(), let account else { return nil }
        // ids compared lower-cased: the event's memberId is, the account's members may not be
        if id == account.member.id.lowercased() { return nil }
        guard let m = account.members.first(where: { $0.id.lowercased() == id }) else { return nil }
        let name = m.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }
}

/// "Your name" in Settings: trimmed, 1 to 40 characters, as the server takes it.
enum DisplayName {
    static let maxLength = 40
    static func clean(_ s: String) -> String { NoteText.limit(s).trimmingCharacters(in: .whitespacesAndNewlines) }
    static func problem(_ s: String) -> String? {
        let t = clean(s)
        if t.isEmpty { return "Add your name." }
        if t.utf16.count > maxLength { return "At most \(maxLength) characters." }   // the server counts UTF-16 units
        return nil
    }
}

extension EventText {
    /// The event's note, or nil.
    static func note(_ e: EventDTO) -> String? { NoteText.clean(e.text("note")) }
}
