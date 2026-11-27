import AppKit

// Renders the Quantize AI app icon: a descending "ladder" of bars on a brand gradient squircle.
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    NSColor.black.setFill()
    squircle.fill()
    ctx.restoreGState()

    // Gradient body
    ctx.saveGState()
    squircle.addClip()
    let colors = [NSColor(red: 0.22, green: 0.55, blue: 1.0, alpha: 1), NSColor(red: 0.40, green: 0.36, blue: 0.98, alpha: 1), NSColor(red: 0.70, green: 0.33, blue: 0.96, alpha: 1)]
    NSGradient(colors: colors)!.draw(in: rect, angle: -55)
    // Top sheen
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.26), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: 100, y: 512, width: 824, height: 412), angle: -90)
    // Deep corner glow
    NSGradient(colors: [NSColor(red: 0.1, green: 0.05, blue: 0.4, alpha: 0.35), NSColor.clear])!
        .draw(fromCenter: CGPoint(x: 880, y: 140), radius: 0, toCenter: CGPoint(x: 880, y: 140), radius: 520, options: [])
    ctx.restoreGState()

    // Ladder: bars shrink as precision drops.
    let widths: [CGFloat] = [560, 440, 330, 230]
    let alphas: [CGFloat] = [1.0, 0.86, 0.72, 0.58]
    let barH: CGFloat = 84, gap: CGFloat = 40
    let total = CGFloat(widths.count) * barH + CGFloat(widths.count - 1) * gap
    var y = 512 + total / 2 - barH
    let left: CGFloat = 232
    for (i, w) in widths.enumerated() {
        let bar = NSBezierPath(roundedRect: CGRect(x: left, y: y, width: w, height: barH), xRadius: barH / 2, yRadius: barH / 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: NSColor(red: 0.1, green: 0.05, blue: 0.45, alpha: 0.35).cgColor)
        NSColor.white.withAlphaComponent(alphas[i]).setFill()
        bar.fill()
        ctx.restoreGState()
        y -= barH + gap
    }
    // Sparkle: the AI in the loop.
    func sparkle(_ c: CGPoint, _ r: CGFloat, _ a: CGFloat) {
        let p = NSBezierPath()
        let k = r * 0.22
        p.move(to: CGPoint(x: c.x, y: c.y + r))
        p.curve(to: CGPoint(x: c.x + r, y: c.y), controlPoint1: CGPoint(x: c.x + k, y: c.y + k), controlPoint2: CGPoint(x: c.x + k, y: c.y + k))
        p.curve(to: CGPoint(x: c.x, y: c.y - r), controlPoint1: CGPoint(x: c.x + k, y: c.y - k), controlPoint2: CGPoint(x: c.x + k, y: c.y - k))
        p.curve(to: CGPoint(x: c.x - r, y: c.y), controlPoint1: CGPoint(x: c.x - k, y: c.y - k), controlPoint2: CGPoint(x: c.x - k, y: c.y - k))
        p.curve(to: CGPoint(x: c.x, y: c.y + r), controlPoint1: CGPoint(x: c.x - k, y: c.y + k), controlPoint2: CGPoint(x: c.x - k, y: c.y + k))
        NSColor.white.withAlphaComponent(a).setFill()
        p.fill()
    }
    sparkle(CGPoint(x: 730, y: 372), 92, 1.0)
    sparkle(CGPoint(x: 648, y: 262), 40, 0.85)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
print("icon written to \(out)")
