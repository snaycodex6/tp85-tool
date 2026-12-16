import AppKit

// Retina source artwork shared by the window and the Finder icon.
guard CommandLine.arguments.count == 3,
      let art = NSImage(contentsOfFile: CommandLine.arguments[1]) else { exit(1) }
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(2) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        let ratio = CGFloat(pixels) / 1024
        graphics.cgContext.scaleBy(x: ratio, y: ratio)
        let bg = NSBezierPath(roundedRect: NSRect(x: 96, y: 98, width: 832, height: 832), xRadius: 188, yRadius: 188)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 19 * ratio
        shadow.shadowOffset = NSSize(width: 0, height: -12 * ratio)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.set()
        NSColor.white.setFill()
        bg.fill()
        NSGraphicsContext.restoreGraphicsState()
        let top = NSColor(srgbRed: 0.79, green: 0.90, blue: 1, alpha: 1)
        let bottom = NSColor(srgbRed: 0.29, green: 0.57, blue: 1, alpha: 1)
        NSGradient(starting: top, ending: bottom)?.draw(in: bg, angle: -90)
        NSColor.white.withAlphaComponent(0.4).setStroke()
        bg.lineWidth = 3
        bg.stroke()
        art.draw(in: NSRect(x: 38, y: 100, width: 961, height: 835))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 1 ? "" : "@2x") + ".png"
        try bitmap.representation(using: .png, properties: [:])?.write(to: destination.appendingPathComponent(name))
    }
}
