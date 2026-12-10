// Draws the 1024x1024 app icon (a crescent moon on dark blue, no alpha). Run: swift scripts/make-icon.swift <out.png>
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let grad = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.16, green: 0.20, blue: 0.40, alpha: 1),
                                                CGColor(red: 0.05, green: 0.06, blue: 0.15, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])
// crescent: a pale disc minus a shifted disc
ctx.saveGState()
let moon = CGMutablePath()
moon.addEllipse(in: CGRect(x: 262, y: 262, width: 500, height: 500))
let cut = CGMutablePath()
cut.addEllipse(in: CGRect(x: 392, y: 322, width: 460, height: 460))
ctx.addPath(moon); ctx.addPath(cut)
ctx.setFillColor(CGColor(red: 0.96, green: 0.88, blue: 0.70, alpha: 1))
ctx.drawPath(using: .eoFill)
ctx.restoreGState()
// the part of the cut outside the moon must not stay filled: redraw background over it
ctx.saveGState()
ctx.addPath(cut); ctx.addPath(moon)
ctx.clip(using: .evenOdd)
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()
// stars
ctx.setFillColor(CGColor(red: 0.96, green: 0.88, blue: 0.70, alpha: 0.9))
for (x, y, r) in [(720.0, 760.0, 16.0), (800.0, 600.0, 10.0), (650.0, 840.0, 8.0)] { ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
let img = ctx.makeImage()!
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
