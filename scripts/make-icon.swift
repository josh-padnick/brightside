// Renders the Brightside app icon into an .iconset folder for `iconutil`.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset>\n".utf8))
    exit(2)
}
let outputURL = URL(fileURLWithPath: arguments[1])
try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Draws the icon on a 1024-point canvas: a sun whose rays fade and shorten as they sweep
/// clockwise from 12 o'clock, like a brightness dial being turned down.
func drawIcon() {
    // macOS icon grid: an 824pt rounded square centered on the 1024pt canvas.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x000000, 0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 28
    shadow.set()
    color(0x141A33).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()
    // Twilight: deep indigo overhead, warmer near the horizon.
    NSGradient(colors: [color(0x1B2350), color(0x2A2D5E), color(0x4A3560)], atLocations: [0, 0.6, 1], colorSpace: .sRGB)!
        .draw(in: tile, angle: -90)

    let center = NSPoint(x: 512, y: 512)

    // Warm halo, strongest toward the bright rays at the top.
    NSGradient(colors: [color(0xFFB938, 0.55), color(0xFF8A2A, 0.18), color(0xFF8A2A, 0)], atLocations: [0, 0.45, 1], colorSpace: .sRGB)!
        .draw(
            fromCenter: NSPoint(x: center.x, y: center.y + 30), radius: 0,
            toCenter: NSPoint(x: center.x, y: center.y + 30), radius: 400, options: [])

    // Rays: rounded capsules, fading and shortening clockwise.
    let rayCount = 12
    for index in 0..<rayCount {
        let progress = CGFloat(index) / CGFloat(rayCount - 1)
        let angle = CGFloat.pi / 2 - CGFloat(index) * 2 * .pi / CGFloat(rayCount)
        let start: CGFloat = 228
        let end: CGFloat = 340 - 46 * progress
        let width: CGFloat = 50 - 10 * progress

        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: center.x, yBy: center.y)
        transform.rotate(byRadians: angle)
        transform.concat()
        let capsule = NSBezierPath(
            roundedRect: NSRect(x: start, y: -width / 2, width: end - start, height: width), xRadius: width / 2, yRadius: width / 2)
        // Bright rays are warm gold; dim ones cool toward the dusk sky instead of going muddy.
        let alpha = 1 - 0.62 * progress
        let inner = color(0xFFE07A).blended(withFraction: progress, of: color(0x8F8BD6))!.withAlphaComponent(alpha)
        let outer = color(0xFFB13B).blended(withFraction: progress, of: color(0x6E6AB8))!.withAlphaComponent(alpha)
        NSGradient(colors: [inner, outer])!.draw(in: capsule, angle: 0)
        NSGraphicsContext.restoreGraphicsState()
    }

    // The sun itself, lit from the upper left.
    let radius: CGFloat = 178
    let disc = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = color(0xFFB13B, 0.7)
    glow.shadowBlurRadius = 60
    glow.set()
    color(0xFFB13B).setFill()
    disc.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0xFFF8DE), color(0xFFD45C), color(0xFF9F2E)], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
        .draw(in: disc, relativeCenterPosition: NSPoint(x: -0.35, y: 0.4))

    NSGraphicsContext.restoreGraphicsState()
}

let sizes: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for (name, pixels) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: 1024, height: 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: outputURL.appendingPathComponent("\(name).png"))
}
