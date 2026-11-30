// Draws the Active Work app icon: a walnut ensō around a little sage sprout, on a cream tile.
// Usage: swift scripts/make-icon.swift <output.png>   (writes a 1024 × 1024 PNG)
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// The tile: the macOS icon grid puts the body 100 px in from each edge.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x3B2E22, 0.28).cgColor)
ctx.addPath(tilePath); ctx.setFillColor(rgb(0xEFE8D9).cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let ground = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(0xF5EFE3).cgColor, rgb(0xE4DCCB).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(ground, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// A soft sage hill at the bottom.
ctx.setFillColor(rgb(0xC9D3B6).cgColor)
ctx.fillEllipse(in: CGRect(x: 40, y: -330, width: 944, height: 560))
ctx.restoreGState()

// The ensō: one brushstroke with a gap at the top right, thicker where it starts.
let center = CGPoint(x: 512, y: 540)
let radius: CGFloat = 255
let start: CGFloat = 70, end: CGFloat = 410   // degrees, counterclockwise from the right
let steps = 220
for i in 0..<steps {
    let t0 = CGFloat(i) / CGFloat(steps), t1 = CGFloat(i + 1) / CGFloat(steps)
    let a0 = (start + (end - start) * t0) * .pi / 180, a1 = (start + (end - start) * t1) * .pi / 180
    let width = 58 - 30 * pow(t0, 1.6)          // the brush thins as it goes
    ctx.setStrokeColor(rgb(0x7A5A40, 0.92).cgColor)
    ctx.setLineWidth(width); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: center.x + radius * cos(a0), y: center.y + radius * sin(a0)))
    ctx.addLine(to: CGPoint(x: center.x + radius * cos(a1), y: center.y + radius * sin(a1)))
    ctx.strokePath()
}

// The sprout: a curved stem and two round leaves.
ctx.setStrokeColor(rgb(0x5E7A4E).cgColor); ctx.setLineWidth(30); ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: 512, y: 380))
ctx.addCurve(to: CGPoint(x: 518, y: 590), control1: CGPoint(x: 500, y: 460), control2: CGPoint(x: 530, y: 520))
ctx.strokePath()

func leaf(at p: CGPoint, angle: CGFloat, length: CGFloat, width: CGFloat, color: NSColor) {
    ctx.saveGState()
    ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: angle * .pi / 180)
    let path = CGMutablePath()
    path.move(to: .zero)
    path.addQuadCurve(to: CGPoint(x: length, y: 0), control: CGPoint(x: length * 0.5, y: width))
    path.addQuadCurve(to: .zero, control: CGPoint(x: length * 0.5, y: -width))
    ctx.addPath(path); ctx.setFillColor(color.cgColor); ctx.fillPath()
    // A pale vein.
    ctx.setStrokeColor(rgb(0xF3EEDF, 0.55).cgColor); ctx.setLineWidth(7); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: length * 0.12, y: 0)); ctx.addLine(to: CGPoint(x: length * 0.78, y: 0)); ctx.strokePath()
    ctx.restoreGState()
}
leaf(at: CGPoint(x: 516, y: 575), angle: 28, length: 190, width: 92, color: rgb(0x8EA877))
leaf(at: CGPoint(x: 512, y: 520), angle: 158, length: 165, width: 80, color: rgb(0x6F8A5E))

// A little mound of soil where the sprout grows.
ctx.setFillColor(rgb(0x9C7756).cgColor)
ctx.fillEllipse(in: CGRect(x: 448, y: 352, width: 128, height: 52))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Wrote \(out)")
