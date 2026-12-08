import Foundation

enum APIError: Error, Equatable {
    case offline
    case unauthorized
    case server(Int, String)
    /// The server answered 2xx but the body did not decode. The write itself was accepted.
    case undecodable
}

/// The contract the app expects from `https://lull.family/api`. See ios/API.md.
protocol APIClient: AnyObject {
    func signIn(identityToken: String, nonce: String?, authorizationCode: String?) async throws -> SessionDTO
    func snapshot() async throws -> SnapshotDTO
    func putEvent(_ e: EventDTO) async throws -> PlanUpdate
    func deleteEvent(id: String) async throws -> PlanUpdate
    func chatHistory() async throws -> [ChatMessageDTO]
    func sendChat(_ text: String) async throws -> ChatTurn
    func answerQuestion(id: String, answers: [QuestionAnswer]) async throws -> ChatTurn
    func registerDevice(apnsToken: String, build: String) async throws
    func settings() async throws -> SettingsDTO
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO
    func setKey(_ key: String) async throws -> SettingsDTO
    func debugCalls() async throws -> [DebugCall]
    func signOut() async throws
    func deleteAccount() async throws
}

final class HTTPAPIClient: APIClient {
    let base: URL
    let session: URLSession
    let tokenProvider: () -> String?

    init(base: URL = URL(string: "https://lull.family/api")!, session: URLSession = .shared, tokenProvider: @escaping () -> String?) {
        self.base = base; self.session = session; self.tokenProvider = tokenProvider
    }

    private func request(_ method: String, _ path: String, body: (any Encodable)? = nil) async throws -> Data {
        var url = base
        for part in path.split(separator: "/") { url.append(path: String(part)) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 40
        if let t = tokenProvider() { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try LullJSON.encoder.encode(AnyEncodable(body))
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dataNotAllowed].contains(e.code) {
            throw APIError.offline
        }
        guard let http = resp as? HTTPURLResponse else { throw APIError.offline }
        if http.statusCode == 401 { throw APIError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try LullJSON.decoder.decode(T.self, from: try await request("GET", path))
    }
    private func send<T: Decodable>(_ method: String, _ path: String, _ body: (any Encodable)? = nil) async throws -> T {
        let data = try await request(method, path, body: body)
        do { return try LullJSON.decoder.decode(T.self, from: data) } catch { throw APIError.undecodable }
    }

    func signIn(identityToken: String, nonce: String?, authorizationCode: String?) async throws -> SessionDTO {
        try await send("POST", "auth/apple", SignInBody(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode))
    }
    func snapshot() async throws -> SnapshotDTO { try await get("state") }
    func putEvent(_ e: EventDTO) async throws -> PlanUpdate { try await send("PUT", "events/\(e.id)", e) }
    func deleteEvent(id: String) async throws -> PlanUpdate { try await send("DELETE", "events/\(id)") }
    func chatHistory() async throws -> [ChatMessageDTO] { try await get("chat") }
    func sendChat(_ text: String) async throws -> ChatTurn { try await send("POST", "chat", ["text": text]) }
    func answerQuestion(id: String, answers: [QuestionAnswer]) async throws -> ChatTurn {
        try await send("POST", "questions/\(id)/answers", ["answers": answers])
    }
    func registerDevice(apnsToken: String, build: String) async throws {
        _ = try await request("POST", "devices", body: ["apnsToken": apnsToken, "platform": "iphone", "build": build])
    }
    func settings() async throws -> SettingsDTO { try await get("settings") }
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO {
        var body: [String: String] = [:]
        if let model { body["model"] = model }
        if let reasoning { body["reasoning"] = reasoning }
        return try await send("PATCH", "settings", body)
    }
    func setKey(_ key: String) async throws -> SettingsDTO { try await send("PUT", "settings/key", ["key": key]) }
    func debugCalls() async throws -> [DebugCall] { try await get("debug/calls") }
    func signOut() async throws { _ = try await request("POST", "auth/signout") }
    func deleteAccount() async throws { _ = try await request("DELETE", "account") }
}

/// Body of `POST /auth/apple`. `nonce` is the raw value whose SHA-256 went to Apple; nil fields are left out.
struct SignInBody: Encodable, Equatable {
    var identityToken: String
    var nonce: String?
    var authorizationCode: String?
}

struct AnyEncodable: Encodable {
    let base: any Encodable
    init(_ b: any Encodable) { base = b }
    func encode(to encoder: Encoder) throws { try base.encode(to: encoder) }
}
