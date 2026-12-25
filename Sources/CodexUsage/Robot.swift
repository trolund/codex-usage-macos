import AppKit

enum Robot {
    static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 1, width: 14, height: 12), xRadius: 3.5, yRadius: 3.5).fill()
            NSBezierPath(rect: NSRect(x: 8.25, y: 12, width: 1.5, height: 4)).fill()
            NSBezierPath(ovalIn: NSRect(x: 7.5, y: 15, width: 3, height: 3)).fill()
            for x in [0, 16] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 5, width: 2, height: 5), xRadius: 1, yRadius: 1).fill()
            }
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setBlendMode(.clear)
            for x in [5, 11] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 6, width: 2, height: 4), xRadius: 1, yRadius: 1).fill()
            }
            NSBezierPath(roundedRect: NSRect(x: 7, y: 3, width: 4, height: 1.25), xRadius: 0.6, yRadius: 0.6)
                .fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
