import XCTest
import CoreGraphics
import ImageIO

/// Regression for LUL-41: scripts/make-icon.swift once repainted the whole crescent with the background. The icons must be opaque
/// 8-bit RGB (App Store Connect), the right size, and actually contain the moon and sparkles.
final class AppIconTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let phone = "ios/Lull/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
    private static let watch = "ios/LullWatch/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
    /// release/1.0.1 has no ios/LullWatch, so the Watch icon is only required where the Watch app exists.
    private static let hasWatch = FileManager.default.fileExists(atPath: repo.appendingPathComponent("ios/LullWatch").path)
    private static let icons: [(path: String, size: Int)] = [
        (phone, 1024),
        ("server/app/icon.png", 512),
        ("server/app/apple-icon.png", 180),
        ("server/public/lull-icon.png", 256),
    ] + (hasWatch ? [(watch, 1024)] : [])

    private func data(_ path: String) throws -> Data { try Data(contentsOf: Self.repo.appendingPathComponent(path)) }

    func testAllIconsAreOpaque8BitRGBAtExpectedSize() throws {
        for (path, size) in Self.icons {
            let d = try data(path)
            XCTAssertEqual(Array(d.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], path)
            func be32(_ o: Int) -> Int { d[o..<o + 4].reduce(0) { $0 << 8 | Int($1) } }
            XCTAssertEqual(be32(16), size, "\(path) width"); XCTAssertEqual(be32(20), size, "\(path) height")
            XCTAssertEqual(d[24], 8, "\(path) bit depth"); XCTAssertEqual(d[25], 2, "\(path) must be RGB (color_type 2), not RGBA")
            XCTAssertFalse(chunkTypes(d).contains("tRNS"), "\(path) must have no tRNS chunk")
            let src = try XCTUnwrap(CGImageSourceCreateWithData(d as CFData, nil))
            let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            XCTAssertTrue([.none, .noneSkipLast, .noneSkipFirst].contains(img.alphaInfo), "\(path) alpha \(img.alphaInfo)")
        }
    }

    func testWatchIconMatchesPhoneIcon() throws {
        try XCTSkipUnless(Self.hasWatch, "no ios/LullWatch on this branch")
        XCTAssertEqual(try data(Self.watch), try data(Self.phone))
    }

    /// PNG chunk types in order (length + type + data + CRC), stopping at IEND, so pixel bytes can never look like a chunk name.
    private func chunkTypes(_ d: Data) -> [String] {
        var types: [String] = [], o = 8
        while o + 8 <= d.count {
            let len = d[o..<o + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = String(decoding: d[o + 4..<o + 8], as: UTF8.self)
            types.append(type)
            if type == "IEND" { break }
            o += 12 + len
        }
        return types
    }

    /// RGBA8 pixels, top-left origin.
    private func pixels(_ path: String) throws -> (px: [UInt8], w: Int) {
        let src = try XCTUnwrap(CGImageSourceCreateWithData(try data(path) as CFData, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let (w, h) = (img.width, img.height)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, img.width)
    }

    private func isCream(_ p: ArraySlice<UInt8>) -> Bool { let i = p.startIndex; return p[i] > 220 && p[i + 1] > 200 && p[i + 2] > 150 }

    func testMoonAndSparklesArePresent() throws {
        let (px, w) = try pixels(Self.phone)
        let cream = stride(from: 0, to: px.count, by: 4).filter { isCream(px[$0..<$0 + 4]) }.count
        let share = Double(cream) / Double(w * w)
        XCTAssertGreaterThan(share, 0.08, "moon erased? cream share \(share)")
        XCTAssertLessThan(share, 0.22)
        func at(_ x: Int, _ y: Int) -> ArraySlice<UInt8> { let o = (y * w + x) * 4; return px[o..<o + 4] }
        XCTAssertTrue(isCream(at(320, 512)), "crescent belly must be cream, got \(Array(at(320, 512)))")
        XCTAssertTrue(isCream(at(706, 294)), "hero sparkle centre must be cream, got \(Array(at(706, 294)))")
        XCTAssertFalse(isCream(at(512, 512)), "inside the crescent's cut-out stays night sky")
    }
}
