// Draws the Headroom app icon (disk strata with headroom above) into an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func draw(size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024

    // macOS icon grid: 824pt squircle centred in 1024.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: color(0x2B3038), ending: color(0x171A1F))!.draw(in: shape, angle: -90)

    // The "tank": strata layers filling from the bottom, leaving headroom at the top.
    let inner = tile.insetBy(dx: 150 * s, dy: 150 * s)
    let tank = NSBezierPath(roundedRect: inner, xRadius: 46 * s, yRadius: 46 * s)
    color(0x3A3F48).setFill()
    tank.fill()
    NSGraphicsContext.current?.saveGraphicsState()
    tank.addClip()
    let layers: [(UInt32, CGFloat, Bool)] = [(0x8A919C, 0.30, false), (0xE0AE4F, 0.14, true), (0x5BBFB1, 0.10, true), (0xC48AB3, 0.07, true)]
    var y = inner.minY
    for (hex, fraction, hatched) in layers {
        let band = NSRect(x: inner.minX, y: y, width: inner.width, height: inner.height * fraction)
        color(hex).setFill()
        band.fill()
        if hatched {
            NSGraphicsContext.current?.saveGraphicsState()
            NSBezierPath(rect: band).addClip()
            NSColor.white.withAlphaComponent(0.35).setStroke()
            let stripes = NSBezierPath()
            stripes.lineWidth = 9 * s
            var x = band.minX - band.height
            while x < band.maxX {
                stripes.move(to: NSPoint(x: x, y: band.minY))
                stripes.line(to: NSPoint(x: x + band.height, y: band.maxY))
                x += 34 * s
            }
            stripes.stroke()
            NSGraphicsContext.current?.restoreGraphicsState()
        }
        y += band.height + 6 * s
    }
    NSGraphicsContext.current?.restoreGraphicsState()

    // Dashed line marking the headroom.
    let mark = NSBezierPath()
    mark.lineWidth = 10 * s
    mark.setLineDash([28 * s, 20 * s], count: 2, phase: 0)
    mark.move(to: NSPoint(x: inner.minX + 30 * s, y: inner.maxY - 90 * s))
    mark.line(to: NSPoint(x: inner.maxX - 30 * s, y: inner.maxY - 90 * s))
    NSColor.white.withAlphaComponent(0.55).setStroke()
    mark.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try draw(size: px).write(to: output.appendingPathComponent(name))
    }
}
print("wrote \(output.path)")
