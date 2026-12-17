import Foundation

/// He, she or they. The server stores it on the baby (`baby.pronoun`, null until chosen); no pronoun reads as "they".
enum Pronoun: String, CaseIterable, Identifiable, Codable {
    case he, she, they
    var id: String { rawValue }
    init?(raw: String?) { guard let raw, let p = Pronoun(rawValue: raw) else { return nil }; self = p }
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}
