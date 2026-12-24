// Vector source for the macOS icon. Build all point sizes and Retina variants.
import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        let base = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                xRadius: 190, yRadius: 190)
        context.cgContext.setShadow(offset: .init(width: 0, height: -15), blur: 32, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        base.fill()
        context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
        let teal = NSColor(srgbRed: 0.06, green: 0.72, blue: 0.63, alpha: 1)
        let deep = NSColor(srgbRed: 0.0, green: 0.25, blue: 0.26, alpha: 1)
        NSGradient(starting: teal, ending: deep)!.draw(in: base, angle: -70)
        NSColor.white.setFill()
        for (index, h) in [84, 220, 374, 198, 288, 108].enumerated() {
            let frame = NSRect(x: 264 + index * 86, y: 548 - h/2, width: 66, height: h)
            NSBezierPath(roundedRect: frame, xRadius: 33, yRadius: 33).fill()
        }
        NSColor(srgbRed: 0.66, green: 1, blue: 0.85, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 264, y: 260, width: 496, height: 54), xRadius: 27, yRadius: 27).fill()
        let suffix = scale == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(to:
            directory.appending(path: "icon_\(size)x\(size)\(suffix).png"))
    }
}
