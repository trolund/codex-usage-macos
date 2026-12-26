import AppKit
import ImageIO

@main
enum MakeIcon {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileWriteInvalidFileName) }
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let sizes = [16, 32, 128, 256, 512]
        guard
            let destination = CGImageDestinationCreateWithURL(
                file as CFURL, "com.apple.icns" as CFString, sizes.count * 2, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        for size in sizes {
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
                guard let image = bitmap.cgImage else { throw CocoaError(.fileWriteUnknown) }
                // DPI distinguishes standard and Retina representations of the same pixel size.
                let properties = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
                CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            CGImageSourceGetCount(source) == sizes.count * 2
        else { throw CocoaError(.fileWriteUnknown) }
    }
}
