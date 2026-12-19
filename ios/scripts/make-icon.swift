// Draws the app icon: a cream crescent moon and curved 4-point sparkles on a night-sky gradient. Opaque 8-bit RGB, no alpha.
// Run: swift scripts/make-icon.swift <out.png> [size=1024]   (drawn as vectors at the requested size, so small sizes stay crisp)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else { FileHandle.standardError.write(Data("usage: make-icon.swift <out.png> [size]\n".utf8)); exit(2) }
var size = 1024
if args.count > 2 {
    guard let parsed = Int(args[2]), parsed > 0 else { FileHandle.standardError.write(Data("size must be a positive integer\nusage: make-icon.swift <out.png> [size]\n".utf8)); exit(2) }
    size = parsed
}
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.interpolationQuality = .high
ctx.setShouldAntialias(true)
let s = CGFloat(size) / 1024
ctx.scaleBy(x: s, y: s)  // everything below is in 1024-point coordinates, bottom-left origin

let cream = { (a: CGFloat) in CGColor(red: 0.96, green: 0.88, blue: 0.70, alpha: a) }
let grad = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.16, green: 0.20, blue: 0.40, alpha: 1),
                                                CGColor(red: 0.05, green: 0.06, blue: 0.15, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0),
                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Crescent = disc C1 minus disc C2, as ONE closed path (exact circle-circle intersection): filled once, no overdraw, no seam.
let c1 = CGPoint(x: 512, y: 512), r1: CGFloat = 250
let c2 = CGPoint(x: 622, y: 552), r2: CGFloat = 230
let dx = c2.x - c1.x, dy = c2.y - c1.y
let d = hypot(dx, dy)
let a = (r1 * r1 - r2 * r2 + d * d) / (2 * d)
let h = (r1 * r1 - a * a).squareRoot()
let u = CGPoint(x: dx / d, y: dy / d), perp = CGPoint(x: -u.y, y: u.x)
let mid = CGPoint(x: c1.x + a * u.x, y: c1.y + a * u.y)
let pa = CGPoint(x: mid.x + h * perp.x, y: mid.y + h * perp.y)  // upper tip
let pb = CGPoint(x: mid.x - h * perp.x, y: mid.y - h * perp.y)  // lower tip
let moon = CGMutablePath()
moon.move(to: pa)
moon.addArc(center: c1, radius: r1, startAngle: atan2(pa.y - c1.y, pa.x - c1.x), endAngle: atan2(pb.y - c1.y, pb.x - c1.x), clockwise: false)
moon.addArc(center: c2, radius: r2, startAngle: atan2(pb.y - c2.y, pb.x - c2.x), endAngle: atan2(pa.y - c2.y, pa.x - c2.x), clockwise: true)
moon.closeSubpath()
ctx.addPath(moon)
ctx.setFillColor(cream(1))
ctx.fillPath()

// Curved 4-point sparkle: four symmetric quad curves pinched toward the centre.
func addSparkle(_ path: CGMutablePath, cx: CGFloat, cy: CGFloat, radius R: CGFloat, pinch: CGFloat) {
    let p = R * pinch
    path.move(to: CGPoint(x: cx, y: cy + R))
    path.addQuadCurve(to: CGPoint(x: cx + R, y: cy), control: CGPoint(x: cx + p, y: cy + p))
    path.addQuadCurve(to: CGPoint(x: cx, y: cy - R), control: CGPoint(x: cx + p, y: cy - p))
    path.addQuadCurve(to: CGPoint(x: cx - R, y: cy), control: CGPoint(x: cx - p, y: cy - p))
    path.addQuadCurve(to: CGPoint(x: cx, y: cy + R), control: CGPoint(x: cx - p, y: cy + p))
    path.closeSubpath()
}
for (cx, cy, R, pinch, alpha) in [(706.0, 730.0, 88.0, 0.25, 0.98), (784.0, 556.0, 56.0, 0.26, 0.95)] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] {
    let sp = CGMutablePath()
    addSparkle(sp, cx: cx, cy: cy, radius: R, pinch: pinch)
    ctx.addPath(sp); ctx.setFillColor(cream(alpha)); ctx.fillPath()
}
ctx.setFillColor(cream(0.92))
ctx.fillEllipse(in: CGRect(x: 602 - 21, y: 814 - 21, width: 42, height: 42))

// The context is noneSkipLast (no alpha), so ImageIO writes an opaque 8-bit RGB PNG (color_type 2, no tRNS).
let img = ctx.makeImage()!
let out = URL(fileURLWithPath: args[1])
guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    FileHandle.standardError.write(Data("cannot create \(out.path)\n".utf8)); exit(1)
}
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else { FileHandle.standardError.write(Data("failed to write \(out.path)\n".utf8)); exit(1) }
