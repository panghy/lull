import Foundation

nonisolated enum WatchAPIError: Error, Equatable {
    case offline
    /// 401: the Watch token is gone (the iPhone signed out, or the Watch was unpaired).
    case unauthorized
    /// 403 `watch_scope_forbidden`, or any other refusal that retrying cannot fix.
    case server(Int, String)
    case undecodable
}

/// What the client sends requests through: `URLSession` in the app, a fake in tests (watchOS ignores custom `URLProtocol`s).
nonisolated protocol WatchTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}
extension URLSession: WatchTransport {}

/// The Watch speaks to the Lull server directly (Wi-Fi or LTE, the iPhone may be in another room). It reaches only the six routes a
/// Watch token may use: `GET /sync`, `GET /babies`, `POST /events`, `PATCH /events/:id`, `DELETE /events/:id` and `PATCH /device`.
nonisolated final class WatchAPIClient: @unchecked Sendable {
    /// Release builds talk to this base URL and nothing else.
    static let productionBase = URL(string: "https://lull.family/api")!

    /// Only a Debug build may point the Watch somewhere else (local development, mocks). A Release build ignores whatever the iPhone
    /// sends over WatchConnectivity, so a compromised phone-side message cannot redirect the token.
    static var allowsBaseOverride: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func resolveBase(override: String?, allowOverride: Bool = WatchAPIClient.allowsBaseOverride) -> URL {
        guard allowOverride, let override, let url = URL(string: override), url.scheme == "https" || url.scheme == "http", url.host != nil else {
            return productionBase
        }
        return url
    }

    let base: URL
    private let session: WatchTransport
    private let tokenProvider: @Sendable () -> String?

    init(base: URL = WatchAPIClient.productionBase, session: WatchTransport = URLSession.shared, tokenProvider: @escaping @Sendable () -> String?) {
        self.base = base; self.session = session; self.tokenProvider = tokenProvider
    }

    // MARK: Routes

    struct SyncResult: Decodable {
        var events: [EventDTO]
        var cursor: String
        var hasMore: Bool
        var update: PlanUpdate?
        var serverTime: Date?
        var baby: BabyDTO?
        var family: Family?
        struct Family: Decodable { var id: String; var timeZone: String?; var volumeUnit: String? }
    }

    func sync(babyId: String?, since: String?, limit: Int = 500) async throws -> SyncResult {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let since { q.insert(URLQueryItem(name: "since", value: since), at: 0) }
        return try decode(try await request("GET", "sync", query: q, babyId: babyId))
    }

    func babies() async throws -> BabyList { try decode(try await request("GET", "babies")) }

    func pushEvents(_ events: [EventDTO], babyId: String) async throws -> PushResponse {
        try decode(try await request("POST", "events", body: ["events": AnyEncodable(events)], babyId: babyId))
    }

    /// What `PATCH` and `DELETE /api/events/:id` answer besides the event: the plan after the change, and whether another re-plan is still
    /// scheduled or running (the Watch pulls again a few seconds later).
    struct EventMutation: Decodable, Equatable {
        var update: PlanUpdate?
        var replanPending: Bool?
        init(update: PlanUpdate? = nil, replanPending: Bool? = nil) { self.update = update; self.replanPending = replanPending }
    }

    @discardableResult
    func patchEnd(eventId: String, endAt: Date?, updatedAt: Date, babyId: String) async throws -> EventMutation {
        struct Body: Encodable {
            var endAt: Date?; var updatedAt: Date
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(endAt, forKey: .endAt)   // null reopens
                try c.encode(updatedAt, forKey: .updatedAt)
            }
            enum CodingKeys: String, CodingKey { case endAt, updatedAt }
        }
        return mutation(try await request("PATCH", "events/\(eventId)", body: Body(endAt: endAt, updatedAt: updatedAt), babyId: babyId))
    }

    @discardableResult
    func deleteEvent(eventId: String, updatedAt: Date, babyId: String) async throws -> EventMutation {
        mutation(try await request("DELETE", "events/\(eventId)", query: [URLQueryItem(name: "updatedAt", value: LullJSON.string(updatedAt))],
                                   babyId: babyId))
    }

    /// The write is stored once the server answers 2xx: a body this build cannot read only means no plan update came along.
    private func mutation(_ data: Data) -> EventMutation { (try? LullJSON.decoder.decode(EventMutation.self, from: data)) ?? EventMutation() }

    /// `PATCH /api/device { appBuild }`: the only field a Watch token may change.
    func registerBuild(_ appBuild: String) async throws {
        _ = try await request("PATCH", "device", body: ["appBuild": appBuild])
    }

    // MARK: Transport

    /// Reads stay quick; a write waits for the server's re-plan, which streams for up to 90 seconds before it answers.
    static let readTimeout: TimeInterval = 30
    static let writeTimeout: TimeInterval = 95
    static func timeout(method: String) -> TimeInterval { method == "GET" ? readTimeout : writeTimeout }

    private struct AnyEncodable: Encodable {
        let value: any Encodable
        init(_ value: any Encodable) { self.value = value }
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try LullJSON.decoder.decode(T.self, from: data) } catch { throw WatchAPIError.undecodable }
    }

    func urlRequest(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil, babyId: String? = nil) throws -> URLRequest {
        var url = base
        for part in path.split(separator: "/") { url.append(path: String(part)) }
        if !query.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) { c.queryItems = query; url = c.url ?? url }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = Self.timeout(method: method)
        if let t = tokenProvider() { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let babyId { req.setValue(babyId, forHTTPHeaderField: "X-Lull-Baby") }
        req.setValue("open-sleep-ask", forHTTPHeaderField: "X-Lull-Caps")   // LUL-112: the Watch asks about an open sleep too
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try LullJSON.encoder.encode(AnyEncodable(body))
        }
        return req
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil, babyId: String? = nil) async throws -> Data {
        let req = try urlRequest(method, path, query: query, body: body, babyId: babyId)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dataNotAllowed,
                                       .internationalRoamingOff, .callIsActive].contains(e.code) { throw WatchAPIError.offline }
        guard let http = resp as? HTTPURLResponse else { throw WatchAPIError.offline }
        if http.statusCode == 401 { throw WatchAPIError.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw WatchAPIError.server(http.statusCode, String(data: data, encoding: .utf8) ?? "") }
        return data
    }
}
