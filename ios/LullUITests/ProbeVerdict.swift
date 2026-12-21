import Foundation

/// What ChatComposerUITests makes of one LUL-60 probe mark (the app's `ComposerProbe`, LUL-80): the text after "composer<n>:", e.g.
/// "0/20 early 0 first 16ms gap 17ms skip 0@3.21", "failed missed-commit 0/20 early - ... skip 1 (sent 0 ran 0)" or "failed 0/0 ...".
/// Pure, so ComposerProbeVerdictTests checks it without the app.
enum ProbeVerdict: Equatable {
    /// Judged at the commit's frame: no frame showed the sent text, and the empty box was drawn before the send's work.
    case pass
    /// The probe could not judge this send (the commit's frame missed, or no frame): send again. The mark, for the log.
    case retry(String)
    /// The test fails, and why.
    case fail(String)

    /// Attempts per send step before "could not judge" fails the step.
    static let attempts = 3

    var retrying: Bool { if case .retry = self { return true } else { return false } }

    static func judge(_ mark: String) -> ProbeVerdict {
        // the trace adds "@<seconds>" to every step
        let body = mark.range(of: "@", options: .backwards).map { String(mark[..<$0.lowerBound]) } ?? mark
        // what the first tick before the commit saw, "(sent <0|1> ran <0|1> via <frame|fallback|->)": the send's work already run
        // there ("ran 1") means it ran before any frame after the send, the LUL-60 ordering, whatever "sent" says. The one benign path
        // is OneFrame's 250 ms fallback (no frame came in that time), so only "via fallback" is exempt.
        let skip = SkipDiagnosis(body)
        // a diagnosis that is there but does not read fails closed: a retry could hide its "ran 1"
        if skip == nil, let at = body.range(of: "(sent ") {
            return .fail("unreadable probe diagnosis: \(body[at.lowerBound...])")
        }
        if let skip, skip.ran, skip.via != "fallback" {
            return .fail("the send's work had run at the first tick after the send \(skip.text), before any frame: the LUL-60 ordering: \(body)")
        }
        // the commit's frame missed: frames counted after the commit that still showed the sent text are proof whatever frame 0 was.
        // Otherwise it passes only when the order is proven: the first tick found the field empty and the work not run, and the work
        // still had not run when the observer fired right after Core Animation's commit ("commit ran 0"): that commit held the empty
        // box before the work. "sent 0 ran 0" alone is not enough (the work can resume at that very tick, ahead of a commit).
        if body.hasPrefix("failed missed-commit ") {
            let counts = counts(String(body.dropFirst("failed missed-commit ".count)))
            if let counts, counts.stale > 0 {
                return .fail("\(counts.stale) of \(counts.frames) frames after the commit still showing the sent text: \(body)")
            }
            if counts != nil, let skip, !skip.sent, !skip.ran, skip.commitRan == false { return .pass }
            return .retry(body)
        }
        if body.hasPrefix("failed 0/0") { return .retry(body) }
        guard let counts = counts(body) else { return .fail("the probe's result is unreadable: \(body)") }
        if counts.stale > 0 { return .fail("\(counts.stale) of \(counts.frames) frames still showing the sent text: \(body)") }
        guard body.contains(" early 0 ") else { return .fail("the bubble's work ran before the empty box was drawn: \(body)") }
        return .pass
    }

    /// One send step's attempts so far: a pass or a failure ends it; an inconclusive attempt is retried until the third, which fails.
    static func step(_ tried: [ProbeVerdict]) -> ProbeVerdict {
        if let failed = tried.first(where: { if case .fail = $0 { return true } else { return false } }) { return failed }
        if tried.contains(.pass) { return .pass }
        guard let last = tried.last else { return .fail("no attempt") }
        if tried.count >= attempts {
            return .fail("the probe could not judge, \(tried.count) times: "
                + tried.compactMap { if case .retry(let m) = $0 { return m } else { return nil } }.joined(separator: " | "))
        }
        return last
    }

    /// The focus trace's steps: ChatTrace joins them with "," (so a mark never holds one).
    static func traceSteps(_ trace: String) -> [String] { trace.split(separator: ",").map(String.init) }

    /// The first skipped tick's diagnosis: "(sent <0|1> ran <0|1>[ via <frame|fallback|->][; commit ran <0|1>])".
    struct SkipDiagnosis {
        let text: String, sent: Bool, ran: Bool, via: String?, commitRan: Bool?
        init?(_ body: String) {
            let pattern = #"\(sent ([01]) ran ([01])(?: via (frame|fallback|-))?(?:; commit ran ([01]))?\)"#
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) else { return nil }
            func group(_ i: Int) -> String? { Range(m.range(at: i), in: body).map { String(body[$0]) } }
            text = group(0) ?? ""
            sent = group(1) == "1"
            ran = group(2) == "1"
            via = group(3)
            commitRan = group(4).map { $0 == "1" }
        }
    }

    /// "<frames with the sent text>/<frames>" with at least one frame (the app's ComposerProbe.Count.parse has the same rule).
    static func counts(_ s: String) -> (stale: Int, frames: Int)? {
        let head = s.split(separator: " ", maxSplits: 1).first ?? ""
        let parts = head.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let stale = Int(parts[0]), let frames = Int(parts[1]), frames >= 1, stale >= 0 else { return nil }
        return (stale, frames)
    }
}
