import Foundation

/// A member's role in the family: owners add and remove caregivers and make owners; caregivers see and log for every baby.
enum MemberRole: String, Codable, Equatable {
    case owner, caregiver
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MemberRole(rawValue: raw) ?? .caregiver   // an unknown role gets the least power
    }
}

/// `GET /api/account` members: `{ id, displayName?, role, feedPrepEnabled?, feedPrepLeadMin? }`.
struct MemberDTO: Codable, Equatable, Identifiable {
    var id: String
    var displayName: String?
    var role: MemberRole
    /// Only present on the caller's own `member`: `nil` = unset (not migrated yet), `true`/`false` = server setting.
    var feedPrepEnabled: Bool? = nil
    /// Only present on the caller's own `member`: lead time in minutes (`PrepareReminders.leadOptions`).
    var feedPrepLeadMin: Int? = nil
    init(id: String, displayName: String?, role: MemberRole, feedPrepEnabled: Bool? = nil, feedPrepLeadMin: Int? = nil) {
        self.id = id; self.displayName = displayName; self.role = role
        self.feedPrepEnabled = feedPrepEnabled; self.feedPrepLeadMin = feedPrepLeadMin
    }
}

/// `GET /api/account`, `PATCH /api/account`, `POST /api/members/:id/owner`: the caller and everyone in the family, oldest first.
struct AccountDTO: Codable, Equatable {
    var member: MemberDTO
    var members: [MemberDTO]
    /// Server kill switch: `true` when server-synced feed prep pushes are enabled; `false` or `nil` falls back to local reminders.
    var feedPrepServerEnabled: Bool? = nil

    init(member: MemberDTO, members: [MemberDTO], feedPrepServerEnabled: Bool? = nil) {
        self.member = member; self.members = members; self.feedPrepServerEnabled = feedPrepServerEnabled
    }
}

/// `POST /api/invites`: single use, 24 hours.
struct InviteDTO: Codable, Equatable, Identifiable {
    var id: String
    var token: String
    var url: URL
    var expiresAt: Date
}
struct InviteResponse: Codable, Equatable { var invite: InviteDTO }

/// `GET /api/invites/:token/preview` (no sign-in): who is inviting and which babies.
struct InvitePreviewDTO: Codable, Equatable {
    var inviterName: String?
    var babyNames: [String]
}

/// `POST /api/invites/:token/accept`.
struct AcceptInviteResponse: Decodable, Equatable {
    var member: MemberDTO
    var members: [MemberDTO]
    var babies: [BabyDTO]
    var duplicateSubscriptionWarning: Bool?

    init(member: MemberDTO, members: [MemberDTO], babies: [BabyDTO], duplicateSubscriptionWarning: Bool? = nil) {
        self.member = member
        self.members = members
        self.babies = babies
        self.duplicateSubscriptionWarning = duplicateSubscriptionWarning
    }
}

/// The invite link a QR code carries: `https://lull.family/join/<token>`.
enum InviteLink {
    static let host = "lull.family"

    /// The token of a universal link, or nil when the URL is not an invite link.
    static func token(from url: URL) -> String? {
        guard url.host?.lowercased() == host else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, parts[0] == "join", !parts[1].isEmpty else { return nil }
        return parts[1]
    }

    /// What the camera read: the invite link (the QR code of Add a caregiver).
    static func token(fromScan text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return token(from: url)
    }
}
