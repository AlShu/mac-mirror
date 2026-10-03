import Cocoa

/// Menu-bar eye. Idle: a plain template eye that follows the menu bar's colors.
/// Watched: a red "laser" eye whose glowing pupil blinks. Both blink frames are
/// drawn once up front, so blinking costs one image swap every half second.
enum EyeIcon {
    private static let size = NSSize(width: 20, height: 16)
    private static let laser = NSColor(srgbRed: 1.0, green: 0.12, blue: 0.08, alpha: 1)

    static let idle: NSImage = {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setStroke()
            let outline = eyeOutline(in: rect)
            outline.lineWidth = 1.5
            outline.stroke()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: circle(in: rect, radius: 2.6)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ScreenPeek"
        return image
    }()

    /// [pupil lit, pupil dark]
    static let watched: [NSImage] = [laserEye(lit: true), laserEye(lit: false)]

    private static func laserEye(lit: Bool) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            let outline = eyeOutline(in: rect)
            outline.lineWidth = 1.5
            laser.setStroke()
            outline.stroke()

            // Red iris, glowing while lit.
            NSGraphicsContext.saveGraphicsState()
            if lit {
                let glow = NSShadow()
                glow.shadowColor = laser
                glow.shadowBlurRadius = 4
                glow.shadowOffset = .zero
                glow.set()
            }
            laser.withAlphaComponent(lit ? 1 : 0.55).setFill()
            NSBezierPath(ovalIn: circle(in: rect, radius: 3.6)).fill()
            NSGraphicsContext.restoreGraphicsState()

            // Pupil: a hot white-yellow core when lit, black when "blinked".
            (lit ? NSColor(srgbRed: 1, green: 0.95, blue: 0.75, alpha: 1) : NSColor.black).setFill()
            NSBezierPath(ovalIn: circle(in: rect, radius: lit ? 1.6 : 1.3)).fill()
            return true
        }
        image.isTemplate = false   // keep the red in both light and dark menu bars
        image.accessibilityDescription = "ScreenPeek — being viewed"
        return image
    }

    private static func eyeOutline(in rect: NSRect) -> NSBezierPath {
        let midY = rect.midY
        let left = NSPoint(x: rect.minX + 1.5, y: midY)
        let right = NSPoint(x: rect.maxX - 1.5, y: midY)
        let bulge = rect.height * 0.62
        let path = NSBezierPath()
        path.move(to: left)
        path.curve(to: right,
                   controlPoint1: NSPoint(x: rect.minX + rect.width * 0.3, y: midY + bulge),
                   controlPoint2: NSPoint(x: rect.maxX - rect.width * 0.3, y: midY + bulge))
        path.curve(to: left,
                   controlPoint1: NSPoint(x: rect.maxX - rect.width * 0.3, y: midY - bulge),
                   controlPoint2: NSPoint(x: rect.minX + rect.width * 0.3, y: midY - bulge))
        path.close()
        return path
    }

    private static func circle(in rect: NSRect, radius: CGFloat) -> NSRect {
        NSRect(x: rect.midX - radius, y: rect.midY - radius, width: radius * 2, height: radius * 2)
    }
}
