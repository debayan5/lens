import CoreGraphics
import ImageIO
import Foundation

// Lens app icon: "Stealth yellow" (light silver background, graphite glass lens, yellow core)
let S = 1024
let rgb = CGColorSpaceCreateDeviceRGB()
let c = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0,
                  space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
            blue: CGFloat(v & 255) / 255, alpha: a)
}
func grad(_ cols: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: cols as CFArray, locations: locs)!
}
func disc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> CGRect {
    CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
}
let m: CGFloat = 512

// background: light silver, lighter at the top
c.drawLinearGradient(grad([hex(0xEDEEF2), hex(0x8E929C)], [0, 1]),
                     start: CGPoint(x: m, y: 1024), end: CGPoint(x: m, y: 0), options: [])

// metal ring
c.saveGState(); c.addEllipse(in: disc(m, m, 400)); c.clip()
c.drawLinearGradient(grad([hex(0xFDFDFE), hex(0x70707A), hex(0xC8C8D0)], [0, 0.55, 1]),
                     start: CGPoint(x: m, y: 912), end: CGPoint(x: m, y: 112), options: [])
c.restoreGState()

// dark gap between ring and glass
c.setFillColor(hex(0x050507)); c.fillEllipse(in: disc(m, m, 368))

// graphite glass
c.saveGState(); c.addEllipse(in: disc(m, m, 340)); c.clip()
c.drawRadialGradient(grad([hex(0x4A4A52), hex(0x16161A), hex(0x030304)], [0, 0.55, 1]),
                     startCenter: CGPoint(x: 444, y: 614), startRadius: 0,
                     endCenter: CGPoint(x: 444, y: 614), endRadius: 544, options: [.drawsAfterEndLocation])
c.restoreGState()

// faint inner ring
c.setStrokeColor(hex(0xFFFFFF, 0.16)); c.setLineWidth(8)
c.strokeEllipse(in: disc(m, m, 232))

// yellow core
c.saveGState(); c.addEllipse(in: disc(m, m, 120)); c.clip()
c.drawRadialGradient(grad([hex(0xFFD60A), hex(0x5A4400)], [0, 1]),
                     startCenter: CGPoint(x: 488, y: 548), startRadius: 0,
                     endCenter: CGPoint(x: 488, y: 548), endRadius: 168, options: [.drawsAfterEndLocation])
c.restoreGState()

// glass highlight and small glint
c.saveGState()
c.translateBy(x: 376, y: 680)
c.rotate(by: .pi / 6)
c.setFillColor(hex(0xFFFFFF, 0.35))
c.fillEllipse(in: CGRect(x: -88, y: -44, width: 176, height: 88))
c.restoreGState()
c.setFillColor(hex(0xFFFFFF)); c.fillEllipse(in: disc(672, 336, 20))

let dir = "Assets.xcassets/AppIcon.appiconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let url = URL(fileURLWithPath: dir + "/icon.png") as CFURL
let dest = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, c.makeImage()!, nil)
CGImageDestinationFinalize(dest)
try! #"{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
    .write(toFile: dir + "/Contents.json", atomically: true, encoding: .utf8)
try! #"{"info":{"author":"xcode","version":1}}"#.write(toFile: "Assets.xcassets/Contents.json", atomically: true, encoding: .utf8)
