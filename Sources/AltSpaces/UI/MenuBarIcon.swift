import AppKit

/// The app's menu bar glyph: three slanted, stacked cards with a name pill on
/// the front one, matching the app icon. Drawn in code as a template image so
/// the menu bar tints it for light, dark and highlighted states.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 19, height: 16), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current else { return false }
            let shear: CGFloat = 0.2 // cards rise toward the right, like the app icon
            let gap: CGFloat = 1.0   // clear space between a card and the one behind it

            /// A rounded rect in a card's own space, slanted and moved into place.
            func slanted(_ rect: NSRect, radius: CGFloat, at origin: NSPoint) -> NSBezierPath {
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                path.transform(using: AffineTransform(m11: 1, m12: shear, m21: 0, m22: 1, tX: origin.x, tY: origin.y))
                return path
            }
            func erase(_ path: NSBezierPath, outset: CGFloat = 0) {
                ctx.compositingOperation = .destinationOut
                path.fill()
                if outset > 0 {
                    path.lineWidth = outset * 2
                    path.stroke()
                }
                ctx.compositingOperation = .sourceOver
            }

            let cardRect = NSRect(x: 0, y: 0, width: 10.5, height: 7.4)
            let origins = [NSPoint(x: 1.0, y: 6.2), NSPoint(x: 3.8, y: 3.8), NSPoint(x: 6.6, y: 1.4)]
            NSColor.black.set()
            for origin in origins {
                let card = slanted(cardRect, radius: 2.1, at: origin)
                erase(card, outset: gap)
                card.fill()
            }
            // The name pill, cut out of the front card's top left.
            let pill = NSRect(x: 1.5, y: 4.3, width: 4.2, height: 1.8)
            erase(slanted(pill, radius: pill.height / 2, at: origins[2]))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AltSpaces"
        return image
    }()
}
