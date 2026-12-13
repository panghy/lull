import Foundation
import Observation

/// Who is in the family, the invite that is waiting, and what to say about it: Settings → Caregivers, the one-time "joined" notice on
/// Home, and the words of Delete account. The server has no list of invites, so the one this phone made is kept here until it expires,
/// is used or is cancelled.
@MainActor @Observable
final class FamilyModel {
    struct Row: Identifiable, Equatable {
        var member: MemberDTO
        var isYou: Bool
        var canRemove: Bool
        var canMakeOwner: Bool
        var id: String { member.id }
        var title: String { (member.displayName ?? "Caregiver") + (isYou ? " (you)" : "") }
    }
    struct Notice: Equatable { var title: String; var detail: String }
    enum LeaveOutcome: Equatable { case left, needsOwner(MemberDTO), failed }

    private(set) var account: AccountDTO?
    private(set) var pendingInvite: InviteDTO?
    var errorMessage: String?
    private(set) var joinNotice: Notice?
    /// The names of the babies, for "Can see and log for …" (set by the app).
    @ObservationIgnored var babyNames: () -> [String] = { [] }
    /// Called after the members changed (a joined caregiver has the family's babies to load).
    @ObservationIgnored var onChanged: () -> Void = {}

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: Calendar

    init(api: APIClient, defaults: UserDefaults = .standard, clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current) {
        self.api = api; self.defaults = defaults; self.clock = clock; self.calendar = calendar
        pendingInvite = Self.loadPending(defaults, now: clock())
    }

    // MARK: Roles

    var isOwner: Bool { account?.member.role == .owner }
    var canAddCaregiver: Bool { isOwner }
    var members: [MemberDTO] { account?.members ?? [] }
    var isShared: Bool { members.count > 1 }

    var rows: [Row] {
        guard let a = account else { return [] }
        let ordered = a.members.filter { $0.id == a.member.id } + a.members.filter { $0.id != a.member.id }
        return ordered.map { m in
            let you = m.id == a.member.id
            return Row(member: m, isYou: you, canRemove: isOwner && !you, canMakeOwner: isOwner && !you && m.role != .owner)
        }
    }

    // MARK: Loading and the joined notice

    private static let knownKey = "family.knownMembers", seenKey = "family.noticeSeen", pendingKey = "family.pendingInvite"

    func load() async {
        do {
            let a = try await api.account()
            apply(a)
        } catch { /* offline: keep what is shown */ }
    }

    private func apply(_ a: AccountDTO) {
        let before = account
        account = a
        let ids = Set(a.members.map(\.id))
        if let known = defaults.stringArray(forKey: Self.knownKey) {
            let fresh = a.members.filter { !known.contains($0.id) && $0.id != a.member.id }
            if !fresh.isEmpty {
                // someone joined: the invite is used, and the owner is told once
                if pendingInvite != nil { setPending(nil) }
                notice(for: fresh)
            }
        }
        defaults.set(Array(ids), forKey: Self.knownKey)
        if before != nil, before?.members != a.members { onChanged() }
        if let p = pendingInvite, p.expiresAt <= clock() { setPending(nil) }
        if !isOwner, pendingInvite != nil { setPending(nil) }
    }

    private func notice(for fresh: [MemberDTO]) {
        let seen = defaults.stringArray(forKey: Self.seenKey) ?? []
        let new = fresh.filter { !seen.contains($0.id) }
        guard !new.isEmpty else { return }
        let names = new.map { $0.displayName ?? "A caregiver" }
        let babies = babyNames()
        let detail = babies.isEmpty ? "Can see and log for every baby" : "Can see and log for " + Self.list(babies)
        joinNotice = Notice(title: Self.list(names) + " joined", detail: detail)
        noticeIDs = new.map(\.id)
    }
    private var noticeIDs: [String] = []

    func dismissJoinNotice() {
        defaults.set((defaults.stringArray(forKey: Self.seenKey) ?? []) + noticeIDs, forKey: Self.seenKey)
        noticeIDs = []; joinNotice = nil
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    // MARK: Invites

    /// The invite to show in Add a caregiver: the one waiting, or a new one.
    func invitationToShow() async -> InviteDTO? {
        errorMessage = nil
        if let p = pendingInvite, p.expiresAt > clock() { return p }
        guard canAddCaregiver else { errorMessage = "Only an owner can do that."; return nil }
        do {
            let inv = try await api.createInvite()
            setPending(inv)
            return inv
        } catch { report(error); return nil }
    }

    func cancelPending() async {
        guard let p = pendingInvite else { return }
        errorMessage = nil
        do { try await api.cancelInvite(id: p.id); setPending(nil) }
        catch let e as APIError where e.code == "invite_used" { setPending(nil); await load() }
        catch let e as APIError where e.code == "not_found" { setPending(nil) }
        catch { report(error) }
    }

    func expiryText(_ date: Date) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        let time = f.string(from: date)
        if calendar.isDate(date, inSameDayAs: clock()) { return "Expires today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: clock()), calendar.isDate(date, inSameDayAs: tomorrow) { return "Expires tomorrow at \(time)" }
        f.dateFormat = "EEE d MMM"
        return "Expires \(f.string(from: date)) at \(time)"
    }

    // MARK: Changing the family

    func remove(_ m: MemberDTO) async {
        errorMessage = nil
        do { try await api.removeMember(id: m.id); await load() } catch { report(error) }
    }
    func makeOwner(_ m: MemberDTO) async {
        errorMessage = nil
        do { apply(try await api.makeOwner(memberID: m.id)) } catch { report(error) }
    }
    func setName(_ name: String) async -> Bool {
        errorMessage = nil
        do { apply(try await api.setDisplayName(name)); return true } catch { report(error); return false }
    }

    func leave() async -> LeaveOutcome {
        errorMessage = nil
        do { try await api.leaveFamily(); return .left }
        catch let e as APIError where e.code == "owner_must_transfer" {
            errorMessage = "Make someone else an owner first."
            if let next = members.first(where: { $0.id != account?.member.id }) { return .needsOwner(next) }
            return .failed
        } catch { report(error); return .failed }
    }

    // MARK: Words

    var deleteFooter: String {
        isShared ? "Deleting removes only you. The babies, plans, logs and chats stay with the family."
                 : "Deleting removes every baby, plan, log and chat."
    }

    /// Alone, everything goes; in a shared family only you go, and if you are the only owner the longest-standing member becomes owner.
    var deleteConfirmation: String {
        guard isShared else { return "Delete your account and all baby data? This cannot be undone." }
        var s = "Delete your account? Only you are removed; the babies, plans, logs and chats stay with the family"
        if let a = account, a.member.role == .owner, !a.members.contains(where: { $0.id != a.member.id && $0.role == .owner }),
           let next = a.members.first(where: { $0.id != a.member.id }) {
            s += ", and \(next.displayName ?? "another member") becomes the owner"
        }
        return s + ". This cannot be undone."
    }

    // MARK: Plumbing

    private func setPending(_ inv: InviteDTO?) {
        pendingInvite = inv
        if let inv, let data = try? LullJSON.encoder.encode(inv) { defaults.set(data, forKey: Self.pendingKey) } else { defaults.removeObject(forKey: Self.pendingKey) }
    }
    private static func loadPending(_ d: UserDefaults, now: Date) -> InviteDTO? {
        guard let data = d.data(forKey: pendingKey), let inv = try? LullJSON.decoder.decode(InviteDTO.self, from: data), inv.expiresAt > now else { return nil }
        return inv
    }

    private func report(_ error: Error) {
        guard let e = error as? APIError else { errorMessage = "Something went wrong. Try again."; return }
        switch e.code {
        case "owner_required": errorMessage = "Only an owner can do that."
        case "family_full": errorMessage = "A family can have up to 6 caregivers."
        case "rate_limited": errorMessage = "Too many invites. Try again in a little while."
        case "cannot_remove_self": errorMessage = "You cannot remove yourself. Use Leave instead."
        default: errorMessage = e == .offline ? "No connection. Try again." : "Something went wrong. Try again."
        }
    }
}
