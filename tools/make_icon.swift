// Draws the ForgePTZ RM-IP app icon in the ForgePTZ family style: a dark
// squircle with an amber accent and a caption. Writes a 1024×1024 PNG.
//
//   swiftc tools/make_icon.swift -o /tmp/make_icon && /tmp/make_icon out.png [a|b|c|sheet]
//
// a  FP monogram, RM-IP caption, blue link line and blue RM lamp
// b  the panel: joystick and a row of camera buttons, one lit amber
// c  the route: cameras, the selected one amber, an arrow to the AUX monitor
// sheet  a, b and c side by side (3072×1024), to compare
//
// tools/make_icon.sh turns one of them into Sources/Resources/AppIcon.icns.
import AppKit

let size: CGFloat = 1024
let amber: UInt32 = 0xF9A821
let white: UInt32 = 0xF2F2F4
let grey: UInt32 = 0x9A9AA2
let blue: UInt32 = 0x59B3FF

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
}
func circle(_ r: CGFloat, _ c: CGPoint) -> CGPath {
    CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
}
func rounded(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }

func drawText(_ ctx: CGContext, _ string: String, size: CGFloat, weight: NSFont.Weight, hex: UInt32,
              center: CGPoint, kern: CGFloat = 0) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let text = NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(cgColor: color(hex))!, .kern: size * kern,
    ])
    let box = text.size()
    text.draw(at: CGPoint(x: center.x - box.width / 2, y: center.y - box.height / 2))
    NSGraphicsContext.restoreGraphicsState()
}

/// A glowing line or shape fill.
func glow(_ ctx: CGContext, _ path: CGPath, _ hex: UInt32, blur: CGFloat = 26) {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: blur, color: color(hex, 0.9))
    ctx.addPath(path); ctx.setFillColor(color(hex)); ctx.fillPath()
    ctx.restoreGState()
}

func lamp(_ ctx: CGContext, at p: CGPoint, _ hex: UInt32, r: CGFloat = 22) {
    glow(ctx, circle(r, p), hex)
    ctx.addPath(CGPath(ellipseIn: CGRect(x: p.x - r * 0.45, y: p.y + r * 0.2, width: r * 0.55, height: r * 0.36), transform: nil))
    ctx.setFillColor(color(0xFFFFFF, 0.45)); ctx.fillPath()
}

func drawIcon(_ ctx: CGContext, variant: String) {
    // Squircle on Apple's macOS icon grid (824 pt body in a 1024 canvas).
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = rounded(body, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45))
    ctx.addPath(squircle); ctx.setFillColor(color(0x111113)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    ctx.drawLinearGradient(gradient([color(0x2E2E33), color(0x0A0A0C)]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

    switch variant {
    case "b": drawPanel(ctx, body)
    case "c": drawRoute(ctx, body)
    default: drawMonogram(ctx, body)
    }

    ctx.restoreGState()
    ctx.addPath(squircle); ctx.setStrokeColor(color(0xFFFFFF, 0.08)); ctx.setLineWidth(2); ctx.strokePath()
}

/// a: the ForgePTZ "FP", captioned RM-IP, with a blue link line and lamp
/// (blue is the RM-IP500 selection colour in the app).
func drawMonogram(_ ctx: CGContext, _ body: CGRect) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: color(0x000000, 0.55))
    drawText(ctx, "F", size: 420, weight: .black, hex: white, center: CGPoint(x: 385, y: 560))
    drawText(ctx, "P", size: 420, weight: .black, hex: amber, center: CGPoint(x: 645, y: 560))
    ctx.restoreGState()
    drawText(ctx, "RM-IP", size: 92, weight: .semibold, hex: grey, center: CGPoint(x: size / 2, y: 245), kern: 0.24)
    let line = CGRect(x: 280, y: 330, width: 464, height: 12)
    glow(ctx, rounded(line, 4), blue)
    ctx.addPath(rounded(line.insetBy(dx: 4, dy: 4), 3)); ctx.setFillColor(color(0xF0F8FF, 0.9)); ctx.fillPath()
    lamp(ctx, at: CGPoint(x: body.maxX - 90, y: body.maxY - 90), blue)
}

/// b: the RM-IP500 itself, a joystick and a row of camera buttons, one lit.
func drawPanel(_ ctx: CGContext, _ body: CGRect) {
    // Joystick: a base ring and a knob on a short shaft.
    let base = CGPoint(x: 512, y: 560)
    ctx.addPath(CGPath(ellipseIn: CGRect(x: base.x - 150, y: base.y - 46, width: 300, height: 92), transform: nil))
    ctx.setFillColor(color(0x1C1C20)); ctx.fillPath()
    ctx.addPath(CGPath(ellipseIn: CGRect(x: base.x - 150, y: base.y - 46, width: 300, height: 92), transform: nil))
    ctx.setStrokeColor(color(0x3A3A40)); ctx.setLineWidth(6); ctx.strokePath()
    ctx.addPath(rounded(CGRect(x: base.x - 22, y: base.y, width: 44, height: 150), 18))
    ctx.setFillColor(color(0x2A2A30)); ctx.fillPath()
    let knob = CGPoint(x: base.x, y: base.y + 190)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.6))
    ctx.addPath(circle(78, knob)); ctx.clip()
    ctx.drawRadialGradient(gradient([color(0x5A5A62), color(0x1A1A1E)]),
                           startCenter: CGPoint(x: knob.x - 26, y: knob.y + 30), startRadius: 4,
                           endCenter: knob, endRadius: 84, options: [.drawsBeforeStartLocation])
    ctx.restoreGState()

    // Camera buttons; the selected one glows amber.
    let count = 5, w: CGFloat = 96, gap: CGFloat = 22
    let total = CGFloat(count) * w + CGFloat(count - 1) * gap
    for i in 0..<count {
        let r = CGRect(x: 512 - total / 2 + CGFloat(i) * (w + gap), y: 340, width: w, height: 64)
        if i == 2 {
            glow(ctx, rounded(r, 12), amber, blur: 34)
            drawText(ctx, "\(i + 1)", size: 40, weight: .heavy, hex: 0x111113, center: CGPoint(x: r.midX, y: r.midY))
        } else {
            ctx.addPath(rounded(r, 12)); ctx.setFillColor(color(0x232328)); ctx.fillPath()
            ctx.addPath(rounded(r, 12)); ctx.setStrokeColor(color(0x3A3A40)); ctx.setLineWidth(3); ctx.strokePath()
            drawText(ctx, "\(i + 1)", size: 40, weight: .bold, hex: 0x6A6A72, center: CGPoint(x: r.midX, y: r.midY))
        }
    }
    drawText(ctx, "RM-IP", size: 92, weight: .semibold, hex: grey, center: CGPoint(x: size / 2, y: 225), kern: 0.24)
    // Small family mark top left.
    drawText(ctx, "F", size: 70, weight: .black, hex: white, center: CGPoint(x: 205, y: 822))
    drawText(ctx, "P", size: 70, weight: .black, hex: amber, center: CGPoint(x: 249, y: 822))
}

/// c: what the app does: of four cameras the selected one (amber) goes to the AUX monitor.
func drawRoute(_ ctx: CGContext, _ body: CGRect) {
    let rows: [CGFloat] = [740, 625, 510, 395]
    let selected = 1
    let monitor = CGRect(x: 600, y: 460, width: 230, height: 160)
    // Lines from each camera; the selected one glows into the monitor.
    for (i, y) in rows.enumerated() where i != selected {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 300, y: y)); path.addLine(to: CGPoint(x: 420, y: y))
        ctx.addPath(path); ctx.setStrokeColor(color(0x3A3A40)); ctx.setLineWidth(10); ctx.setLineCap(.round); ctx.strokePath()
    }
    let route = CGMutablePath()
    route.move(to: CGPoint(x: 300, y: rows[selected]))
    route.addLine(to: CGPoint(x: 470, y: rows[selected]))
    route.addLine(to: CGPoint(x: 470, y: monitor.midY))
    route.addLine(to: CGPoint(x: monitor.minX - 34, y: monitor.midY))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 26, color: color(amber, 0.9))
    ctx.addPath(route); ctx.setStrokeColor(color(amber)); ctx.setLineWidth(14); ctx.setLineJoin(.round); ctx.setLineCap(.round); ctx.strokePath()
    // Arrow head.
    let tip = CGPoint(x: monitor.minX - 6, y: monitor.midY)
    let head = CGMutablePath()
    head.move(to: tip); head.addLine(to: CGPoint(x: tip.x - 44, y: tip.y + 30)); head.addLine(to: CGPoint(x: tip.x - 44, y: tip.y - 30)); head.closeSubpath()
    ctx.addPath(head); ctx.setFillColor(color(amber)); ctx.fillPath()
    ctx.restoreGState()
    // Cameras: small bodies with a lens.
    for (i, y) in rows.enumerated() {
        let on = i == selected
        let cam = CGRect(x: 190, y: y - 34, width: 110, height: 68)
        if on { glow(ctx, rounded(cam, 14), amber, blur: 30) } else {
            ctx.addPath(rounded(cam, 14)); ctx.setFillColor(color(0x232328)); ctx.fillPath()
            ctx.addPath(rounded(cam, 14)); ctx.setStrokeColor(color(0x3A3A40)); ctx.setLineWidth(3); ctx.strokePath()
        }
        ctx.addPath(circle(18, CGPoint(x: cam.midX, y: cam.midY))); ctx.setFillColor(color(on ? 0x111113 : 0x3A3A40)); ctx.fillPath()
    }
    // AUX monitor.
    ctx.addPath(rounded(monitor, 16)); ctx.setFillColor(color(0x18181C)); ctx.fillPath()
    ctx.addPath(rounded(monitor, 16)); ctx.setStrokeColor(color(white, 0.85)); ctx.setLineWidth(8); ctx.strokePath()
    ctx.addPath(rounded(CGRect(x: monitor.midX - 40, y: monitor.minY - 36, width: 80, height: 14), 6))
    ctx.setFillColor(color(white, 0.85)); ctx.fillPath()
    drawText(ctx, "AUX", size: 58, weight: .heavy, hex: amber, center: CGPoint(x: monitor.midX, y: monitor.midY), kern: 0.06)
    drawText(ctx, "RM-IP", size: 92, weight: .semibold, hex: grey, center: CGPoint(x: size / 2, y: 225), kern: 0.24)
    drawText(ctx, "F", size: 70, weight: .black, hex: white, center: CGPoint(x: 705, y: 822))
    drawText(ctx, "P", size: 70, weight: .black, hex: amber, center: CGPoint(x: 749, y: 822))
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "a"
let sheet = variant == "sheet"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size) * (sheet ? 3 : 1), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
if sheet {
    ctx.setFillColor(color(0x3A3A40)); ctx.fill(CGRect(x: 0, y: 0, width: size * 3, height: size))
    for (i, v) in ["a", "b", "c"].enumerated() {
        ctx.saveGState(); ctx.translateBy(x: CGFloat(i) * size, y: 0); drawIcon(ctx, variant: v); ctx.restoreGState()
    }
} else {
    drawIcon(ctx, variant: variant)
}
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
