import Foundation

/// Retry under a chat reply that failed. The failures are the server's two lines when the model cannot be reached and the phone's own line
/// when the server cannot be; anything else (a settings note like a missing key or no credit, a paused plan, the doctor line, the "lost the
/// connection" line, whose reply is still coming) never offers it.
enum ChatFailureRetry {
    /// The server's (`CHAT_FAILED_TEXT`), saved in its thread.
    static let serverFailed = "I could not reach the model just now. Try again in a moment."
    /// The planner's unavailable line; the phone writes it too for a server error (5xx), whose message the server may have kept.
    static let serverUnavailable = "The AI planner is temporarily unavailable. Try again in a moment."
    /// The phone's, when the send never reached the server (no connection, a transport error): only on this phone.
    static let clientOffline = "I could not reach the server. Try again when you are online."
    static let failures: Set<String> = [serverFailed, serverUnavailable, clientOffline]

    static func isFailure(_ m: ChatMessageDTO) -> Bool {
        m.kind == "model" && !m.isDoctorLine && failures.contains(m.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// The phone wrote it and the server never had the message before it: a retry drops both, and the message is sent again.
    static func isLocalOnly(_ m: ChatMessageDTO) -> Bool { isFailure(m) && m.text.trimmingCharacters(in: .whitespacesAndNewlines) == clientOffline }

    /// How long Retry is offered: a message sent again later would be read as now ("he just woke up" logged hours late).
    static let window: TimeInterval = 30 * 60

    /// The failure that may be retried, with the message (the parent's, just before it) that Retry sends again: only the latest, while it
    /// has no reply after it (a model line or a question that worked) and is no older than `window`. An older failure in a row is not
    /// offered: sent again after the newer one, it would be out of order.
    static func retries(_ chat: [ChatMessageDTO], now: Date) -> [String: String] {
        var latest: (id: String, text: String, at: Date)?
        var lastParent: String?
        for m in chat {
            if m.isDoctorLine { continue }
            switch m.kind {
            case "parent": lastParent = m.text
            case "model" where isFailure(m):
                latest = lastParent.map { (m.id, $0, m.createdAt) }
                lastParent = nil
            case "model", "question": latest = nil; lastParent = nil
            default: break   // work lines and receipts
            }
        }
        guard let l = latest, now.timeIntervalSince(l.at) <= window else { return [:] }
        return [l.id: l.text]
    }
}
