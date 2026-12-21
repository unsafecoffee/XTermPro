import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let px = size * factor
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(px) / 100, y: CGFloat(px) / 100)
        let shape = NSBezierPath(roundedRect: NSRect(x: 9, y: 9, width: 82, height: 82), xRadius: 19, yRadius: 19)
        NSGradient(
            starting: NSColor(srgbRed: 0.845, green: 0.961, blue: 1, alpha: 1),
            ending: NSColor(srgbRed: 0.3137, green: 0.706, blue: 0.98, alpha: 1))!.draw(in: shape, angle: -55)
        let prompt = NSBezierPath()
        prompt.lineWidth = 7
        prompt.lineCapStyle = .round
        prompt.lineJoinStyle = .round
        prompt.move(to: .init(x: 30, y: 66))
        prompt.line(to: .init(x: 46, y: 50))
        prompt.line(to: .init(x: 30, y: 34))
        prompt.move(to: .init(x: 54, y: 34))
        prompt.line(to: .init(x: 71, y: 34))
        NSColor(srgbRed: 0.055, green: 0.161, blue: 0.259, alpha: 1).setStroke()
        prompt.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = factor == 1 ? "" : "@2x"
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
