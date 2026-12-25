import AppKit

@main
enum MakeIcon {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = size * scale
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
                NSGraphicsContext.current = graphics
                let factor = CGFloat(pixels) / 1024
                graphics.cgContext.scaleBy(x: factor, y: factor)
                let tile = NSBezierPath(
                    roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                    xRadius: 185, yRadius: 185)
                let gradient = NSGradient(
                    starting: NSColor(srgbRed: 0.15, green: 0.61, blue: 1, alpha: 1),
                    ending: NSColor(srgbRed: 0.12, green: 0.23, blue: 0.86, alpha: 1))!
                gradient.draw(in: tile, angle: -90)
                let box = NSRect(x: 242, y: 255, width: 540, height: 540)
                graphics.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
                Robot.image().draw(in: box)
                NSColor.white.set()
                box.fill(using: .sourceAtop)
                graphics.cgContext.endTransparencyLayer()
                NSGraphicsContext.restoreGraphicsState()
                let suffix = scale == 1 ? "" : "@2x"
                let file = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
            }
        }
    }
}
