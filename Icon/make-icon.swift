// Draws Apixa's app icon (1024 px PNG). Usage: swift Icon/make-icon.swift Icon/icon-1024.png
import AppKit

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }
func gradient(_ cols: [CGColor], _ locs: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: locs)! }

// macOS icon grid: 824 pt rounded square centred on the 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: c(0, 0, 0, 0.35))
ctx.addPath(tilePath); ctx.setFillColor(c(0.1, 0.1, 0.2)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
ctx.drawLinearGradient(gradient([c(0.07, 0.09, 0.22), c(0.20, 0.12, 0.42), c(0.95, 0.42, 0.30)], [0, 0.55, 1]),
                       start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])
// soft glow top-right
ctx.drawRadialGradient(gradient([c(1, 0.75, 0.45, 0.55), c(1, 0.75, 0.45, 0)], [0, 1]),
                       startCenter: CGPoint(x: 780, y: 800), startRadius: 0, endCenter: CGPoint(x: 780, y: 800), endRadius: 520, options: [])
ctx.restoreGState()

// Stack of three photo cards, fanned.
func card(_ angle: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ fill: (CGRect) -> Void) {
    let w: CGFloat = 470, h: CGFloat = 360
    ctx.saveGState()
    ctx.translateBy(x: 512 + dx, y: 470 + dy)
    ctx.rotate(by: angle * .pi / 180)
    let r = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
    let p = CGPath(roundedRect: r, cornerWidth: 34, cornerHeight: 34, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: c(0, 0, 0, 0.4))
    ctx.addPath(p); ctx.setFillColor(c(0.98, 0.97, 0.95)); ctx.fillPath()
    ctx.restoreGState()
    let inner = r.insetBy(dx: 18, dy: 18)
    ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 20, cornerHeight: 20, transform: nil)); ctx.clip()
    fill(inner)
    ctx.restoreGState()
}
card(-14, -40, -10) { r in
    ctx.drawLinearGradient(gradient([c(0.35, 0.55, 0.75), c(0.75, 0.85, 0.9)], [0, 1]), start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
}
card(-5, -10, 10) { r in
    ctx.drawLinearGradient(gradient([c(0.25, 0.5, 0.35), c(0.7, 0.85, 0.6)], [0, 1]), start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
}
card(6, 30, 40) { r in
    // sunset landscape
    ctx.drawLinearGradient(gradient([c(1.0, 0.55, 0.30), c(1.0, 0.80, 0.50), c(0.45, 0.55, 0.95)], [0, 0.45, 1]),
                           start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
    ctx.setFillColor(c(1, 0.95, 0.8)); ctx.fillEllipse(in: CGRect(x: 40, y: -20, width: 110, height: 110))
    let hills = CGMutablePath()
    hills.move(to: CGPoint(x: r.minX, y: r.minY))
    hills.addLine(to: CGPoint(x: r.minX, y: -40))
    hills.addCurve(to: CGPoint(x: 0, y: -10), control1: CGPoint(x: -150, y: 40), control2: CGPoint(x: -80, y: 30))
    hills.addCurve(to: CGPoint(x: r.maxX, y: -60), control1: CGPoint(x: 80, y: -40), control2: CGPoint(x: 150, y: 10))
    hills.addLine(to: CGPoint(x: r.maxX, y: r.minY)); hills.closeSubpath()
    ctx.addPath(hills); ctx.setFillColor(c(0.16, 0.14, 0.32)); ctx.fillPath()
}

// Aperture badge, bottom-right.
let center = CGPoint(x: 700, y: 300), R: CGFloat = 130
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: c(0, 0, 0, 0.45))
ctx.setFillColor(c(0.10, 0.09, 0.18)); ctx.fillEllipse(in: CGRect(x: center.x - R, y: center.y - R, width: 2 * R, height: 2 * R))
ctx.restoreGState()
ctx.setStrokeColor(c(1, 1, 1, 0.9)); ctx.setLineWidth(10)
ctx.strokeEllipse(in: CGRect(x: center.x - R + 14, y: center.y - R + 14, width: 2 * R - 28, height: 2 * R - 28))
let blades = 6, rb = R - 30, hole: CGFloat = 36
for i in 0..<blades {
    let a = CGFloat(i) * 2 * .pi / CGFloat(blades)
    let p = CGMutablePath()
    let p1 = CGPoint(x: center.x + hole * cos(a), y: center.y + hole * sin(a))
    let p2 = CGPoint(x: center.x + rb * cos(a + 0.35), y: center.y + rb * sin(a + 0.35))
    let p3 = CGPoint(x: center.x + rb * cos(a + 1.2), y: center.y + rb * sin(a + 1.2))
    p.move(to: p1); p.addLine(to: p2)
    p.addArc(center: center, radius: rb, startAngle: a + 0.35, endAngle: a + 1.2, clockwise: false)
    p.addLine(to: CGPoint(x: center.x + hole * cos(a + 2 * .pi / CGFloat(blades)), y: center.y + hole * sin(a + 2 * .pi / CGFloat(blades))))
    p.closeSubpath()
    _ = p3
    let t = CGFloat(i) / CGFloat(blades)
    ctx.addPath(p); ctx.setFillColor(c(1.0, 0.55 + 0.3 * t, 0.30 + 0.2 * t, 0.95)); ctx.fillPath()
    ctx.addPath(p); ctx.setStrokeColor(c(0.10, 0.09, 0.18)); ctx.setLineWidth(5); ctx.strokePath()
}

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
