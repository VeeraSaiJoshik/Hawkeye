import AppKit

// A glass-blue squircle with a white scope reticle, drawn at each iconset size.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        let factor = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        let base = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 188, yRadius: 188)
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -15 * factor)
        shadow.shadowBlurRadius = 22 * factor
        shadow.shadowColor = .black.withAlphaComponent(0.25)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.black.setFill()
        base.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(srgbRed: 0.35, green: 0.85, blue: 1, alpha: 1),
                   ending: NSColor(srgbRed: 0.05, green: 0.22, blue: 0.55, alpha: 1))!.draw(in: base, angle: -70)
        NSColor.white.withAlphaComponent(0.35).setStroke()
        base.lineWidth = 6
        base.stroke()
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 292, y: 292, width: 440, height: 440))
        ring.lineWidth = 58
        ring.stroke()
        let cross = NSBezierPath()
        for (from, to) in [((512.0, 200.0), (512.0, 360.0)), ((512.0, 664.0), (512.0, 824.0)),
                           ((200.0, 512.0), (360.0, 512.0)), ((664.0, 512.0), (824.0, 512.0))] {
            cross.move(to: NSPoint(x: from.0, y: from.1))
            cross.line(to: NSPoint(x: to.0, y: to.1))
        }
        cross.lineWidth = 50
        cross.lineCapStyle = .round
        cross.stroke()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 472, y: 472, width: 80, height: 80)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
