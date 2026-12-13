import AppKit

/// Draw at the destination scale and let AppKit tint these like toolbar symbols.
enum PluginIcons {
    private static func template(_ draw: @escaping (NSBezierPath) -> Void) -> NSImage {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let stroke = NSBezierPath()
            stroke.lineWidth = 1.5
            stroke.lineCapStyle = .round
            stroke.lineJoinStyle = .round
            draw(stroke)
            stroke.stroke()
            return true
        }
        icon.isTemplate = true
        return icon
    }

    static let diagram = template { path in
        path.appendRoundedRect(NSRect(x: 1.5, y: 1.5, width: 10, height: 5), xRadius: 2.5, yRadius: 2.5)
        path.appendRoundedRect(NSRect(x: 8.5, y: 11.5, width: 8, height: 5), xRadius: 1, yRadius: 1)
        path.move(to: NSPoint(x: 4, y: 6.5))
        path.line(to: NSPoint(x: 4, y: 12))
        path.curve(to: NSPoint(x: 6, y: 14), controlPoint1: NSPoint(x: 4, y: 13.3), controlPoint2: NSPoint(x: 4.7, y: 14))
        path.line(to: NSPoint(x: 8.5, y: 14))
    }

    static let mindMap = template { path in
        path.appendRoundedRect(NSRect(x: 1, y: 6.5, width: 5, height: 5), xRadius: 1.4, yRadius: 1.4)
        for y: CGFloat in [3, 9, 15] {
            path.move(to: NSPoint(x: 6, y: 9))
            path.curve(to: NSPoint(x: 14.5, y: y), controlPoint1: NSPoint(x: 11, y: 9),
                       controlPoint2: NSPoint(x: 9, y: y))
            NSBezierPath(ovalIn: NSRect(x: 13, y: y - 2, width: 4, height: 4)).fill()
        }
    }
}
