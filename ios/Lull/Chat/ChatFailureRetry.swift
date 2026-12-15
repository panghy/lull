import Foundation

/// Retry under a chat reply that failed. The failures are the server's two lines when the model cannot be reached and the phone's own line
/// when the server cannot be; anything else (a settings note like a missing key or no credit, a paused plan, the doctor line, the "lost the
/// connection" line, whose reply is still coming) never offers it.
enum ChatFailureRetry {
    /// The server's (`CHAT_FAILED_TEXT` and the planner's unavailable line), saved in its thread.
    static let serverFailed = "I could not reach the model just now. Try again in a moment."
    static let serverUnavailable = "The AI planner is temporarily unavailable. Try again in a moment."
    /// The phone's, when the send did not reach the server: only on this phone.
    static let clientOffline = "I could not reach the server. Try again when you are online."
    static let failures: Set<String> = [serverFailed, serverUnavailable, clientOffline]

    static func isFailure(_ m: ChatMessageDTO) -> Bool {
        m.kind == "model" && !m.isDoctorLine && failures.contains(m.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// The phone wrote it and the server never had the message before it: a retry drops both, and the message is sent again.
    static func isLocalOnly(_ m: ChatMessageDTO) -> Bool { isFailure(m) && m.text.trimmingCharacters(in: .whitespacesAndNewlines) == clientOffline }

    /// Each failure that still has no reply after it, with the message (the parent's, just before it) that Retry sends again. A reply that
    /// worked (a model line or a question) after them removes them all: the retry, or a later message, got through.
    static func retries(_ chat: [ChatMessageDTO]) -> [String: String] {
        var out: [String: String] = [:]
        var lastParent: String?
        for m in chat {
            if m.isDoctorLine { continue }
            switch m.kind {
            case "parent": lastParent = m.text
            case "model" where isFailure(m):
                if let p = lastParent { out[m.id] = p }
                lastParent = nil
            case "model", "question": out.removeAll(); lastParent = nil
            default: break   // work lines and receipts
            }
        }
        return out
    }
}
