import Foundation

enum APIError: Error, Equatable {
    case offline
    case unauthorized
    case server(Int, String)
    /// 409 `stale`: the stored event is newer than this edit or delete. The stored event is in the answer.
    case stale(EventDTO)
    /// The server answered 2xx but the body did not decode. The write itself was accepted.
    case undecodable
}

/// What the app tells the server about this install: `PATCH /api/device`.
struct DeviceInfo: Encodable, Equatable {
    var apnsToken: String
    var apnsEnvironment: String
    var platform = "iphone"
    var appBuild: String
    /// Tools this build supports (spec 5.3), for example "update_plan@1". Empty until the manifest is defined.
    var toolManifest: [String] = []

    init(apnsToken: String, apnsEnvironment: String = DeviceInfo.currentEnvironment, appBuild: String) {
        self.apnsToken = apnsToken; self.apnsEnvironment = apnsEnvironment; self.appBuild = appBuild
    }

    /// A build run from Xcode gets tokens from the APNs sandbox; a release build from production.
    static var currentEnvironment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }
}

/// The server API (`server/README.md`) plus the routes the planner task will add (`ios/API.md`, "Proposed").
protocol APIClient: AnyObject {
    // Built on the server.
    func signIn(identityToken: String, nonce: String?, authorizationCode: String?, timeZone: String?) async throws -> SessionDTO
    func sync(since: String?, limit: Int) async throws -> SyncPage
    func pushEvents(_ events: [EventDTO]) async throws -> PushResponse
    /// `updatedAt` is the clock of this change; without it the server stamps its own time.
    func deleteEvent(id: String, updatedAt: Date?) async throws -> DeleteResponse
    /// An edit of an event the server has. 404 `not_found`: it is deleted there. 409: the stored event is newer.
    func patchEvent(_ event: EventDTO) async throws -> EventResponse
    func registerDevice(_ device: DeviceInfo) async throws
    func signOut() async throws
    func deleteAccount() async throws
    // Proposed: not on the server yet. A 404 is answered calmly (see `AppStore`).
    func chatHistory() async throws -> [ChatMessageDTO]
    func sendChat(_ text: String) async throws -> ChatTurn
    func answerQuestion(id: String, answers: [QuestionAnswer]) async throws -> ChatTurn
    func settings() async throws -> SettingsDTO
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO
    func setKey(_ key: String) async throws -> SettingsDTO
    func debugCalls() async throws -> [DebugCall]
}

final class HTTPAPIClient: APIClient {
    let base: URL
    let session: URLSession
    let tokenProvider: () -> String?

    init(base: URL = URL(string: "https://lull.family/api")!, session: URLSession = .shared, tokenProvider: @escaping () -> String?) {
        self.base = base; self.session = session; self.tokenProvider = tokenProvider
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil) async throws -> Data {
        var url = base
        for part in path.split(separator: "/") { url.append(path: String(part)) }
        if !query.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = query
            url = c.url ?? url
        }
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
        if http.statusCode == 409, let stale = try? LullJSON.decoder.decode(DeleteResponse.self, from: data) { throw APIError.stale(stale.event) }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await request("GET", path, query: query)
        do { return try LullJSON.decoder.decode(T.self, from: data) } catch { throw APIError.undecodable }
    }
    private func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], _ body: (any Encodable)? = nil) async throws -> T {
        let data = try await request(method, path, query: query, body: body)
        do { return try LullJSON.decoder.decode(T.self, from: data) } catch { throw APIError.undecodable }
    }

    func signIn(identityToken: String, nonce: String?, authorizationCode: String?, timeZone: String?) async throws -> SessionDTO {
        try await send("POST", "auth/apple", SignInBody(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode, timeZone: timeZone))
    }
    func sync(since: String?, limit: Int) async throws -> SyncPage {
        var q: [URLQueryItem] = []
        if let since { q.append(URLQueryItem(name: "since", value: since)) }
        q.append(URLQueryItem(name: "limit", value: String(limit)))
        return try await get("sync", query: q)
    }
    func pushEvents(_ events: [EventDTO]) async throws -> PushResponse { try await send("POST", "events", PushBody(events: events)) }
    func deleteEvent(id: String, updatedAt: Date?) async throws -> DeleteResponse {
        let q = updatedAt.map { [URLQueryItem(name: "updatedAt", value: LullJSON.string($0))] } ?? []
        return try await send("DELETE", "events/\(id)", query: q)
    }
    func patchEvent(_ event: EventDTO) async throws -> EventResponse { try await send("PATCH", "events/\(event.id)", PatchBody(event)) }
    func registerDevice(_ device: DeviceInfo) async throws { _ = try await request("PATCH", "device", body: device) }
    func signOut() async throws { _ = try await request("POST", "auth/signout") }
    func deleteAccount() async throws { _ = try await request("DELETE", "account") }

    // Proposed routes.
    func chatHistory() async throws -> [ChatMessageDTO] { try await get("chat") }
    func sendChat(_ text: String) async throws -> ChatTurn { try await send("POST", "chat", ["text": text]) }
    func answerQuestion(id: String, answers: [QuestionAnswer]) async throws -> ChatTurn {
        try await send("POST", "questions/\(id)/answers", ["answers": answers])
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
}

/// Body of `PATCH /api/events/:id`: the whole content, so `endAt` is sent as null when the event has no end.
struct PatchBody: Encodable {
    var type: String
    var startAt: Date
    var endAt: Date?
    var payload: [String: JSONValue]
    var updatedAt: Date

    init(_ e: EventDTO) { type = e.type; startAt = e.startAt; endAt = e.endAt; payload = e.payload; updatedAt = e.updatedAt }

    private enum CodingKeys: String, CodingKey { case type, startAt, endAt, payload, updatedAt }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type); try c.encode(startAt, forKey: .startAt)
        try c.encode(endAt, forKey: .endAt) // null clears the end
        try c.encode(payload, forKey: .payload); try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// Body of `POST /api/events`.
struct PushBody: Encodable { var events: [EventDTO] }

/// Body of `POST /api/auth/apple`. `nonce` is the raw value whose SHA-256 went to Apple; nil fields are left out.
/// `timeZone` is an IANA name; the server uses it when it creates the family.
struct SignInBody: Encodable, Equatable {
    var identityToken: String
    var nonce: String?
    var authorizationCode: String?
    var timeZone: String?
}

struct AnyEncodable: Encodable {
    let base: any Encodable
    init(_ b: any Encodable) { base = b }
    func encode(to encoder: Encoder) throws { try base.encode(to: encoder) }
}
