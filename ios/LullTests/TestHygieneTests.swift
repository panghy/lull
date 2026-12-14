import XCTest

/// A guard on the tests themselves. A store's ModelContext needs its ModelContainer alive: a test that makes a container, keeps only the
/// store and lets the container go out of scope crashes the whole test app (a SIGTRAP in a later fetch) when that memory is reused.
/// Every place that makes a container must also keep it (`containers.append(...)`), as the store tests do. This is one pattern on purpose:
/// a container kept another way (a stored property, `withExtendedLifetime`) is flagged too. The check counts per file, as a tripwire.
final class TestHygieneTests: XCTestCase {
    func testEveryContainerAMadeInATestIsKeptAlive() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: dir.path), "the test sources are not on this runner")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20, "the test files were found")
        var offenders: [String] = []
        for f in files where f.lastPathComponent != "TestHygieneTests.swift" {
            let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
            let made = lines.filter { $0.contains("LullSchema.container(") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.count
            let kept = lines.filter { $0.contains("containers.append(") }.count
            if made > kept { offenders.append("\(f.lastPathComponent): \(made) made, \(kept) kept") }
        }
        XCTAssertTrue(offenders.isEmpty, "containers made but not kept (keep each in `containers`): \(offenders.joined(separator: "; "))")
    }
}
