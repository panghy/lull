import XCTest
import CoreGraphics
import ImageIO

/// Regression for LUL-41: scripts/make-icon.swift once repainted the whole crescent with the background. The icons must be opaque
/// 8-bit RGB (App Store Connect), the right size, and actually contain the moon and sparkles.
final class AppIconTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let icons: [(path: String, size: Int)] = [
        ("ios/Lull/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png", 1024),
        ("ios/LullWatch/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png", 1024),
        ("server/app/icon.png", 512),
        ("server/app/apple-icon.png", 180),
        ("server/public/lull-icon.png", 256),
    ]

    private func data(_ path: String) throws -> Data { try Data(contentsOf: Self.repo.appendingPathComponent(path)) }

    func testAllIconsAreOpaque8BitRGBAtExpectedSize() throws {
        for (path, size) in Self.icons {
            let d = try data(path)
            XCTAssertEqual(Array(d.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], path)
            func be32(_ o: Int) -> Int { d[o..<o + 4].reduce(0) { $0 << 8 | Int($1) } }
            XCTAssertEqual(be32(16), size, "\(path) width"); XCTAssertEqual(be32(20), size, "\(path) height")
            XCTAssertEqual(d[24], 8, "\(path) bit depth"); XCTAssertEqual(d[25], 2, "\(path) must be RGB (color_type 2), not RGBA")
            XCTAssertNil(d.range(of: Data("tRNS".utf8)), "\(path) must have no tRNS chunk")
            let src = try XCTUnwrap(CGImageSourceCreateWithData(d as CFData, nil))
            let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            XCTAssertTrue([.none, .noneSkipLast, .noneSkipFirst].contains(img.alphaInfo), "\(path) alpha \(img.alphaInfo)")
        }
    }

    /// RGBA8 pixels, top-left origin.
    private func pixels(_ path: String) throws -> (px: [UInt8], w: Int) {
        let src = try XCTUnwrap(CGImageSourceCreateWithData(try data(path) as CFData, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return (px, img.width)
    }

    private func isCream(_ p: ArraySlice<UInt8>) -> Bool { let i = p.startIndex; return p[i] > 220 && p[i + 1] > 200 && p[i + 2] > 150 }

    func testMoonAndSparklesArePresent() throws {
        let (px, w) = try pixels(Self.icons[0].path)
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
