import Foundation
import XCTest
@testable import LullWatch

/// A token vault in memory.
final class MemoryVault: WatchTokenVault, WatchKeyVault, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    private var key: String?
    /// While true the key reads as `.locked` (before first unlock) and writes fail.
    var locked = false
    func setKey(_ value: String?) -> Bool { lock.withLock { if locked { return false }; key = value; return true } }
    func readKey() -> WatchKeyRead { lock.withLock { locked ? .locked : (key.map { .found($0) } ?? .notFound) } }
    func set(_ value: String?) -> Bool { lock.withLock { self.value = value }; return true }
    func read() -> String? { lock.withLock { value } }
}

/// A fake network: answers from a closure and records every request (watchOS ignores custom `URLProtocol`s, so the client takes a transport).
final class StubTransport: WatchTransport, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func reset() { lock.withLock { handler = nil; requests = [] } }
    static var seen: [URLRequest] { lock.withLock { requests } }
    static func session() -> WatchTransport { StubTransport() }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        Self.lock.withLock { Self.requests.append(request) }
        guard let h = Self.lock.withLock({ Self.handler }) else { throw URLError(.notConnectedToInternet) }
        let (status, body) = try h(request)
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }
}

enum Fixture {
    static let baby1 = "9b1d2c3e-0000-4000-8000-0000000000a1"
    static let baby2 = "9b1d2c3e-0000-4000-8000-0000000000a2"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lullwatch-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func baby(_ id: String, _ name: String, color: Int = 0) -> BabyDTO {
        BabyDTO(id: id, name: name, birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["formula"], pronoun: "he", colorIndex: color)
    }

    static func snapshot(babies: [BabyDTO] = [baby(baby1, "Arden")], events: [String: [EventDTO]] = [:]) -> WatchSnapshot {
        var s = WatchSnapshot()
        s.babies = babies; s.activeBabyId = babies.first?.id; s.events = events
        return s
    }

    static func sleep(open: Bool, start: Date = now.addingTimeInterval(-1800), id: String = UUID().uuidString) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: open ? nil : start.addingTimeInterval(1200), payload: ["location": "crib"], source: "tap", updatedAt: start)
    }

    @MainActor static func store(snapshot: WatchSnapshot = snapshot(), signedIn: Bool = true, dir: URL = tempDir(), clock: @escaping () -> Date = { Fixture.now },
                                 session: WatchTransport = StubTransport.session(), vault: MemoryVault = MemoryVault()) -> WatchStore {
        if signedIn { WatchSnapshotStore(directory: dir).save(snapshot) }
        let auth = WatchAuthStore(vault: vault)
        if signedIn { auth.store("lull_dt_" + String(repeating: "A", count: 43)) }
        let s = WatchStore(auth: auth, directory: dir, complication: ComplicationStore(directory: dir), makeAPI: { base in
            WatchAPIClient(base: base, session: session, tokenProvider: { [auth] in auth.token })
        }, clock: clock)
        // a retry wait that never ends: a store left over from an earlier test must not keep calling the shared stub
        s.sleep = { _ in try? await Task.sleep(for: .seconds(3600)) }
        return s
    }
}

extension WatchStore {
    /// A signed-in snapshot for a store that was wiped and given a new token in the same test.
    func testSeed(_ s: WatchSnapshot) { seedForTests(s) }
}
