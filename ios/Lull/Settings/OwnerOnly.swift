import Foundation

/// What only the family's owner may do (server: `403 owner_required`): the OpenRouter key, the model and reasoning, adding and removing a
/// baby. A caregiver sees them read-only, with who can change them; a refusal (a screen from before the role changed) says the same.
enum OwnerOnly {
    static let code = "owner_required"

    /// The member on this phone owns the family. Not known yet (no account): yes, so nothing is hidden by mistake; the server still refuses.
    static func isOwner(_ account: AccountDTO?) -> Bool { account.map { $0.member.role == .owner } ?? true }

    /// The owner's name, for "Only Jordan can change this."; nil when the owner has no name or is not known.
    static func ownerName(_ account: AccountDTO?) -> String? {
        guard let a = account else { return nil }
        return a.members.first { $0.role == .owner && $0.id != a.member.id }?.displayName?.trimmingCharacters(in: .whitespaces).nilIfEmptyString
    }

    static func note(ownerName: String?) -> String { "Only \(ownerName ?? "the family's owner") can change this." }
    static func removeNote(ownerName: String?) -> String { "Only \(ownerName ?? "the family's owner") can remove a baby." }
    static func addNote(ownerName: String?) -> String { "Only \(ownerName ?? "the family's owner") can add a baby." }

    /// A `403 owner_required` refusal.
    static func isRefusal(_ error: Error) -> Bool {
        guard let e = error as? APIError, case .server(403, _) = e else { return false }
        return e.code == code
    }
}

private extension String { var nilIfEmptyString: String? { isEmpty ? nil : self } }
