import Foundation

/// One Server-Sent Event: its name (`message` when none was given) and its data lines joined with newlines.
struct SSEEvent: Equatable {
    var name: String
    var data: String
}

/// A line-based parser for `text/event-stream`: it takes bytes in any chunking, understands LF, CRLF and a lone CR as line ends,
/// ignores comment lines (`: ping`) and unknown fields, joins several `data:` lines, and dispatches an event at a blank line.
struct SSEParser {
    /// A line (or an event's data in all) longer than this is not a chat stream: the parser stops and `overflowed` says so, which the
    /// caller treats as a dropped connection.
    static let maxLineBytes = 256 * 1024
    private(set) var overflowed = false
    private var dataBytes = 0
    private var line: [UInt8] = []
    private var lastWasCR = false
    private var name = ""
    private var data: [String] = []

    mutating func feed(_ bytes: some Sequence<UInt8>) -> [SSEEvent] {
        var out: [SSEEvent] = []
        for b in bytes {
            if overflowed { return out }
            if b == 0x0A {
                // the LF of a CRLF: the line ended at the CR already
                if lastWasCR { lastWasCR = false; continue }
                endLine(&out)
            } else if b == 0x0D {
                lastWasCR = true
                endLine(&out)
            } else {
                lastWasCR = false
                if line.count >= Self.maxLineBytes { overflowed = true; line = []; data = []; return out }
                line.append(b)
            }
        }
        return out
    }

    private mutating func endLine(_ out: inout [SSEEvent]) {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            // a blank line ends the event; one with no data is dropped
            if !data.isEmpty { out.append(SSEEvent(name: name.isEmpty ? "message" : name, data: data.joined(separator: "\n"))) }
            name = ""; data = []; dataBytes = 0
            return
        }
        let text = String(decoding: line, as: UTF8.self)
        if text.hasPrefix(":") { return }   // a comment, such as the server's keepalive ping
        let field: String, value: String
        if let colon = text.firstIndex(of: ":") {
            field = String(text[..<colon])
            var v = text[text.index(after: colon)...]
            if v.hasPrefix(" ") { v = v.dropFirst() }
            value = String(v)
        } else { field = text; value = "" }
        switch field {
        case "event": name = value
        case "data":
            dataBytes += value.utf8.count + 1
            if dataBytes > Self.maxLineBytes { overflowed = true; line = []; data = []; return }
            data.append(value)
        default: break   // id, retry and anything else: not used
        }
    }
}

/// What the server streams for `POST /chat` with `Accept: text/event-stream` (ios/API.md, "Streaming chat").
enum ChatStreamEvent {
    case delta(String)
    case work(String)
    case reset
    case done(ChatTurn)
    case error(code: String, message: String)

    /// Nil for an event this app does not know, or whose data does not decode (it is ignored).
    static func decode(_ e: SSEEvent) -> ChatStreamEvent? {
        struct Text: Decodable { var text: String }
        struct Done: Decodable { var turn: ChatTurn }
        struct Err: Decodable { var code: String?; var message: String? }
        let d = Data(e.data.utf8)
        switch e.name {
        case "delta": return (try? LullJSON.decoder.decode(Text.self, from: d)).map { .delta($0.text) }
        case "work": return (try? LullJSON.decoder.decode(Text.self, from: d)).map { .work($0.text) }
        case "reset": return .reset
        case "done": return (try? LullJSON.decoder.decode(Done.self, from: d)).map { .done($0.turn) }
        case "error":
            let x = try? LullJSON.decoder.decode(Err.self, from: d)
            return .error(code: x?.code ?? "error", message: x?.message ?? "")
        default: return nil
        }
    }
}

/// The connection broke after the answer began (or the stream ended without `done`): the server still finishes and saves the turn.
enum ChatStreamFailure: Error, Equatable { case dropped }

/// The reply as it is being written: the dots until the first words, then the growing text; `reset` goes back to the dots.
struct ChatStreamState {
    enum Phase: Equatable { case waiting, streaming, finished, failed }
    private(set) var phase = Phase.waiting
    private(set) var text = ""
    /// The latest activity line ("Lull updated the plan").
    private(set) var activity: String?
    private(set) var turn: ChatTurn?

    mutating func apply(_ e: ChatStreamEvent) {
        guard phase != .finished, phase != .failed else { return }
        switch e {
        case .delta(let t):
            text += t
            if !text.isEmpty { phase = .streaming }
        case .work(let t): activity = t
        case .reset: text = ""; phase = .waiting
        case .done(let t): turn = t; phase = .finished
        case .error: phase = .failed
        }
    }
}

/// The words VoiceOver says once, when the reply is complete.
struct ReplyAnnouncement: Equatable {
    var id = UUID()
    var text: String
}
