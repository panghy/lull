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
    /// The invite this phone made, with its token and link. Only in memory: it is a live credential, so it is never written to disk.
    private(set) var pendingInvite: InviteDTO?
    /// What is remembered of it across a restart: the id (for Cancel) and when it ends.
    struct PendingStub: Codable, Equatable { var id: String; var expiresAt: Date }
    private var stub: PendingStub?
    var hasPending: Bool { pendingExpiry != nil }
    var pendingExpiry: Date? { pendingInvite?.expiresAt ?? stub?.expiresAt }
    var errorMessage: String?
    /// Inline error for Settings → Notifications feed prep preference saves (never written into `errorMessage` for Caregivers).
    private(set) var feedPrepError: String?
    /// Last-confirmed server kill-switch state, persisted across cold launches so background wakes never double-schedule.
    private var cachedFeedPrepServerEnabled: Bool?
    private(set) var joinNotice: Notice?
    /// The names of the babies, for "Can see and log for …" (set by the app).
    @ObservationIgnored var babyNames: () -> [String] = { [] }
    /// Called after the members changed (a joined caregiver has the family's babies to load).
    @ObservationIgnored var onChanged: () -> Void = {}
    /// Called whenever an `AccountDTO` is applied (initial load, preference save, name change, role change).
    @ObservationIgnored var onAccountLoaded: ((AccountDTO) -> Void)?
    /// Set by the app: whether the signed-in member is paying for this family's Apple subscription, and the payer's identity.
    @ObservationIgnored var isPayer: () -> Bool = { false }
    @ObservationIgnored var payerName: () -> String? = { nil }
    @ObservationIgnored var payerMemberId: () -> String? = { nil }
    @ObservationIgnored var hasSubscriptionPayer: () -> Bool = { false }

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: Calendar

    init(api: APIClient, defaults: UserDefaults = .standard, clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current) {
        self.api = api; self.defaults = defaults; self.clock = clock; self.calendar = calendar
        stub = Self.loadPending(defaults, now: clock())
        if defaults.object(forKey: Self.feedPrepServerKey) != nil {
            cachedFeedPrepServerEnabled = defaults.bool(forKey: Self.feedPrepServerKey)
        }
    }

    // MARK: Roles

    var isOwner: Bool { account?.member.role == .owner }
    var canAddCaregiver: Bool { isOwner }
    var members: [MemberDTO] { account?.members ?? [] }
    var isShared: Bool { members.count > 1 }
    /// Server kill switch: live `account` value when loaded, else last-confirmed persisted value (`false` when never known).
    var feedPrepServerEnabled: Bool { knownFeedPrepServerEnabled == true }
    /// Explicit kill-switch state: `true` / `false` when known (live or persisted), `nil` when never fetched yet.
    var knownFeedPrepServerEnabled: Bool? { account?.feedPrepServerEnabled ?? cachedFeedPrepServerEnabled }

    var rows: [Row] {
        guard let a = account else { return [] }
        let ordered = a.members.filter { $0.id == a.member.id } + a.members.filter { $0.id != a.member.id }
        return ordered.map { m in
            let you = m.id == a.member.id
            return Row(member: m, isYou: you, canRemove: isOwner && !you, canMakeOwner: isOwner && !you && m.role != .owner)
        }
    }

    // MARK: Loading and the joined notice

    private static let knownKey = "family.knownMembers", seenKey = "family.noticeSeen", pendingKey = "family.pendingInvite", accountKey = "family.account", feedPrepServerKey = "family.feedPrepServerEnabled"

    func load() async {
        do {
            let a = try await api.account()
            apply(a)
        } catch { /* offline: keep what is shown */ }
    }

    /// Signed out, left the family or deleted the account: nothing of this account stays for the next one on this phone.
    func reset() {
        for k in [Self.knownKey, Self.seenKey, Self.pendingKey, Self.accountKey, Self.feedPrepServerKey] { defaults.removeObject(forKey: k) }
        account = nil; cachedFeedPrepServerEnabled = nil; pendingInvite = nil; stub = nil; joinNotice = nil; noticeIDs = []; errorMessage = nil; feedPrepError = nil
    }

    private func apply(_ a: AccountDTO) {
        // What is kept belongs to one account: another account's invite, members and notices are dropped first.
        if defaults.string(forKey: Self.accountKey) != a.member.id {
            for k in [Self.knownKey, Self.seenKey, Self.pendingKey, Self.feedPrepServerKey] { defaults.removeObject(forKey: k) }
            pendingInvite = nil; stub = nil; cachedFeedPrepServerEnabled = nil
            defaults.set(a.member.id, forKey: Self.accountKey)
        }
        if let serverEnabled = a.feedPrepServerEnabled {
            cachedFeedPrepServerEnabled = serverEnabled
            defaults.set(serverEnabled, forKey: Self.feedPrepServerKey)
        } else {
            cachedFeedPrepServerEnabled = nil
            defaults.removeObject(forKey: Self.feedPrepServerKey)
        }
        let before = account
        account = a
        let ids = Set(a.members.map(\.id))
        if let known = defaults.stringArray(forKey: Self.knownKey) {
            let fresh = a.members.filter { !known.contains($0.id) && $0.id != a.member.id }
            if !fresh.isEmpty {
                // someone joined: the invite is used, and the owner is told once
                if hasPending { setPending(nil) }
                notice(for: fresh)
            }
        }
        defaults.set(Array(ids), forKey: Self.knownKey)
        if before != nil, before?.members != a.members { onChanged() }
        if let e = pendingExpiry, e <= clock() { setPending(nil) }
        if !isOwner, hasPending { setPending(nil) }
        onAccountLoaded?(a)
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
        // An invite from before a restart has no token here: it is cancelled and a new one made.
        if let old = stub, old.expiresAt > clock() { try? await api.cancelInvite(id: old.id); setPending(nil) }
        do {
            let inv = try await api.createInvite()
            setPending(inv)
            return inv
        } catch { report(error); return nil }
    }

    func cancelPending() async {
        guard let id = pendingInvite?.id ?? stub?.id else { return }
        errorMessage = nil
        do { try await api.cancelInvite(id: id); setPending(nil) }
        catch let e as APIError where e.code == "invite_used" { setPending(nil); await load() }
        catch let e as APIError where e.code == "not_found" { setPending(nil) }
        catch { report(error) }
    }

    func expiryText(_ date: Date) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        let time = Fmt.time(date, calendar: calendar)  // LUL-75: the device's 12/24-hour setting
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
    @discardableResult
    func setFeedPrepPrefs(enabled: Bool? = nil, leadMin: Int? = nil) async -> Bool {
        guard enabled != nil || leadMin != nil else { return true }
        feedPrepError = nil
        do { apply(try await api.setFeedPrepPrefs(enabled: enabled, leadMin: leadMin)); return true }
        catch {
            let offline = (error as? APIError) == .offline
            feedPrepError = offline ? "No connection. Try again." : "Could not save that. Try again."
            return false
        }
    }

    func clearFeedPrepError() { feedPrepError = nil }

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

    var leaveConfirmation: String {
        let base = "Leave this family? You are signed out here and no longer see its babies. The others keep everything."
        return isPayer() ? base + "\n\n" + BillingCopy.payerExitWarning : base
    }

    func removeConfirmation(for member: MemberDTO) -> String {
        let base = "Remove \(member.displayName ?? "this caregiver")? They lose access to the family right away."
        if isRemovingPayer(member) {
            return base + "\n\n" + BillingCopy.removePayerWarning
        }
        return base
    }

    private func isRemovingPayer(_ member: MemberDTO) -> Bool {
        guard hasSubscriptionPayer(), !isPayer() else { return false }
        if let payerID = payerMemberId() { return member.id == payerID }
        let others = members.filter { $0.id != account?.member.id }
        if others.count == 1, others.first?.id == member.id { return true }
        if let name = payerName(), !name.isEmpty, member.displayName == name { return true }
        return false
    }

    /// Alone, everything goes; in a shared family only you go, and if you are the only owner the longest-standing member becomes owner.
    var deleteConfirmation: String {
        var base: String
        if !isShared {
            base = "Delete your account and all baby data? This cannot be undone."
        } else {
            var s = "Delete your account? Only you are removed; the babies, plans, logs and chats stay with the family"
            if let a = account, a.member.role == .owner, !a.members.contains(where: { $0.id != a.member.id && $0.role == .owner }),
               let next = a.members.first(where: { $0.id != a.member.id }) {
                s += ", and \(next.displayName ?? "another member") becomes the owner"
            }
            base = s + ". This cannot be undone."
        }
        return isPayer() ? base + "\n\n" + BillingCopy.payerExitWarning : base
    }

    // MARK: Plumbing

    private func setPending(_ inv: InviteDTO?) {
        pendingInvite = inv
        stub = inv.map { PendingStub(id: $0.id, expiresAt: $0.expiresAt) }
        if let stub, let data = try? LullJSON.encoder.encode(stub) { defaults.set(data, forKey: Self.pendingKey) } else { defaults.removeObject(forKey: Self.pendingKey) }
    }
    private static func loadPending(_ d: UserDefaults, now: Date) -> PendingStub? {
        guard let data = d.data(forKey: pendingKey), let s = try? LullJSON.decoder.decode(PendingStub.self, from: data), s.expiresAt > now else { return nil }
        return s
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
