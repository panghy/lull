import Foundation
import Observation

/// Joining a family: the invite link (a scan, a tapped link or a pasted one), who invited you and which babies, the question before
/// leaving your own family, and your name. Works signed out: the preview needs no account, and the accept follows the sign-in.
@MainActor @Observable
final class JoinModel {
    struct Failure: Equatable { var message: String; var canRetry: Bool }
    enum Phase: Equatable {
        case scanning
        case loading
        case preview(InvitePreviewDTO)
        /// The account has data of its own: joining leaves it (and deletes it when nobody else is in it).
        case confirmLeave(willDelete: Bool)
        case accepting
        /// Joined: the last step asks for the name shown next to what this member logs.
        case naming(MemberDTO)
        case failed(Failure)
    }

    private(set) var phase: Phase = .scanning
    var presented = false
    var scanError: String?
    private(set) var token: String?
    /// True when the server reported that the joining member still has a personal subscription while the target family is already covered.
    private(set) var duplicateSubscriptionWarning = false
    /// Set by the app: the accept answer (the babies of the family joined) and the name step's save.
    @ObservationIgnored var onJoined: (AcceptInviteResponse) -> Void = { _ in }
    @ObservationIgnored var setName: (String) async -> Bool = { _ in true }
    /// The account made by signing in to join has no baby: when the sheet closes without joining, onboarding takes over.
    @ObservationIgnored var onAbandon: () -> Void = {}

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let signedIn: () -> Bool
    @ObservationIgnored private var signedInForJoin = false
    @ObservationIgnored private var joined = false
    @ObservationIgnored private var lastPreview: InvitePreviewDTO?

    init(api: APIClient, signedIn: @escaping () -> Bool) { self.api = api; self.signedIn = signedIn }

    var preview: InvitePreviewDTO? {
        if case .preview(let p) = phase { return p }
        if case .confirmLeave = phase { return lastPreview }
        return nil
    }
    /// Signed out: the preview offers Sign in with Apple, and the accept follows.
    var needsSignIn: Bool { !signedIn() }

    // MARK: Getting the invite

    /// Sign-in → "Join a family": the camera first.
    func start() {
        token = nil; joined = false; scanError = nil; phase = .scanning; presented = true
    }

    /// A universal link. False when it is not an invite link, so the app can leave it alone.
    func open(url: URL) async -> Bool {
        guard let t = InviteLink.token(from: url) else { return false }
        joined = false; scanError = nil; presented = true
        await load(token: t)
        return true
    }

    /// What the camera read, or a pasted link.
    func handleScan(_ text: String) async {
        guard let t = InviteLink.token(fromScan: text) else { scanError = "That is not a Lull invite."; return }
        scanError = nil
        await load(token: t)
    }

    func load(token t: String) async {
        token = t; phase = .loading
        do {
            let p = try await api.previewInvite(token: t)
            lastPreview = p; phase = .preview(p)
        } catch { phase = .failed(Self.failure(for: error)) }
    }

    func retry() async {
        guard let t = token else { start(); return }
        await load(token: t)
    }

    func backToPreview() { if let p = lastPreview { phase = .preview(p) } }

    // MARK: Joining

    /// The sign-in made in this sheet worked: joining follows at once.
    func signedInToJoin() { signedInForJoin = true }

    func accept(leaveAndDelete: Bool = false) async {
        guard let t = token else { return }
        phase = .accepting
        do {
            let r = try await api.acceptInvite(token: t, leaveAndDelete: leaveAndDelete)
            joined = true
            duplicateSubscriptionWarning = r.duplicateSubscriptionWarning == true
            onJoined(r)
            phase = .naming(r.member)
        } catch let e as APIError where e.code == "leave_confirmation_required" {
            phase = .confirmLeave(willDelete: Self.willDeleteOldFamily(e))
        } catch { phase = .failed(Self.failure(for: error)) }
    }

    /// The name step. False for an empty name (nothing is sent).
    func saveName(_ name: String) async -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, await setName(n) else { return false }
        finish()
        return true
    }

    func finish() {
        let abandoned = signedInForJoin && !joined
        presented = false; token = nil; phase = .scanning; scanError = nil; signedInForJoin = false; joined = false; duplicateSubscriptionWarning = false
        if abandoned { onAbandon() }
    }

    // MARK: Words

    static func willDeleteOldFamily(_ e: APIError) -> Bool {
        guard case .server(_, let body) = e, let d = body.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return true }
        if let v = (o["error"] as? [String: Any])?["willDeleteOldFamily"] as? Bool { return v }
        return (o["willDeleteOldFamily"] as? Bool) ?? true
    }

    static func failure(for error: Error) -> Failure {
        guard let e = error as? APIError else { return Failure(message: "Something went wrong. Try again.", canRetry: true) }
        switch e.code {
        case "invite_expired": return Failure(message: "This invite has expired. Ask for a new one.", canRetry: false)
        case "invite_used": return Failure(message: "This invite was already used. Ask for a new one.", canRetry: false)
        case "invite_not_found": return Failure(message: "This invite is not valid. Ask for a new one.", canRetry: false)
        case "owner_must_transfer": return Failure(message: "Make someone else an owner of your family first, then join.", canRetry: false)
        case "already_in_family": return Failure(message: "You are already in this family.", canRetry: false)
        case "family_full": return Failure(message: "This family has no room for another caregiver.", canRetry: false)
        case "rate_limited": return Failure(message: "Too many tries. Wait a little and try again.", canRetry: true)
        default: return Failure(message: e == .offline ? "No connection. Try again." : "Something went wrong. Try again.", canRetry: true)
        }
    }
}
