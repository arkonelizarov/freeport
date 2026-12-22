import AppKit

/// The logo: a portal of two blades with zeros and ones flying through it, as in the window. Shared by the app icon and
/// the menu bar.
enum Logo {
    /// What moves in the menu bar.
    struct Pose: Equatable {
        /// How far the digits have flown, in steps from one digit to the next.
        var way: CGFloat = 0
        /// How visible they are. At rest there is only the portal.
        var digits: CGFloat = 0

        static let moving = Pose(digits: 1)
    }

    // MARK: - Shapes, in a square of 100 by 100, y pointing up. Paths do not change once they are made, so they are safe to share.

    /// One outline for each blade, with round ends.
    private static func portal(width: CGFloat) -> CGPath {
        func point(_ radius: CGFloat, _ degrees: CGFloat) -> CGPoint {
            CGPoint(x: 50 + 31 * radius * cos(degrees * .pi / 180), y: 50 + 45 * radius * sin(degrees * .pi / 180))
        }
        let both = CGMutablePath(), full = 180 * width, steps = 160
        for turn in [CGFloat(90), 270] {
            // From the tip inside along one edge, along the rim, and back along the other edge.
            let spiral = (0...steps).map { step in
                let way = CGFloat(step) / CGFloat(steps)
                return (radius: 0.36 + 0.64 * way, middle: turn + 190 * (1 - way), half: full * way / 2)
            }
            let rim = (1..<60).map { point(1, turn - full / 2 + full * CGFloat($0) / 60) }
            let blade = CGMutablePath()
            blade.addLines(between: spiral.map { point($0.radius, $0.middle - $0.half) } + rim + spiral.reversed().map { point($0.radius, $0.middle + $0.half) })
            blade.closeSubpath()
            both.addPath(blade.copy(strokingWithWidth: 2.4, lineCap: .round, lineJoin: .round, miterLimit: 10).union(blade, using: .winding))
        }
        return both
    }

    private nonisolated(unsafe) static let large = portal(width: 0.86)
    /// With wider gaps, for small sizes.
    private nonisolated(unsafe) static let small = portal(width: 0.8)

    /// A zero and a one, each one unit high around its middle, in the type of the digits in the window.
    private nonisolated(unsafe) static let digits: [CGPath] = ["0", "1"].map { text in
        let font = NSFont.monospacedSystemFont(ofSize: 100, weight: .bold) as CTFont
        var characters = Array(text.utf16), glyph = CGGlyph()
        CTFontGetGlyphsForCharacters(font, &characters, &glyph, 1)
        guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return CGMutablePath() }
        let box = path.boundingBoxOfPath
        var place = CGAffineTransform(scaleX: 1 / box.height, y: 1 / box.height).translatedBy(x: -box.midX, y: -box.midY)
        return path.copy(using: &place) ?? path
    }

    private static func add(_ digit: Int, at x: CGFloat, height: CGFloat, to path: CGMutablePath) {
        path.addPath(digits[digit], transform: CGAffineTransform(translationX: x, y: 50).scaledBy(x: height, y: height))
    }

    /// The portal with a row of small digits, as in the app icon.
    nonisolated(unsafe) static let outline: CGPath = {
        let path = CGMutablePath()
        path.addPath(large, transform: CGAffineTransform(translationX: 5, y: 5).scaledBy(x: 0.9, y: 0.9))
        for (digit, x) in [(0, -1), (1, 7), (0, 15), (1, 46), (0, 54), (1, 85), (0, 93), (1, 101)] { add(digit, at: CGFloat(x), height: 10, to: path) }
        return path
    }()

    /// The digits next to the portal. They go in on the left and come out on the right.
    private static func flying(_ way: CGFloat) -> CGPath {
        // So close that one is always seen on either side.
        let step: CGFloat = 21.25, path = CGMutablePath(), order = [0, 1, 0, 1, 1, 0, 1, 0], gone = Int(way.rounded(.down))
        for place in -1...4 {
            add(order[((place - gone) % 8 + 8) % 8], at: 7.5 + step * (CGFloat(place) + way - CGFloat(gone)), height: 24, to: path)
        }
        return path.subtracting(CGPath(ellipseIn: CGRect(x: 15, y: 1, width: 70, height: 98), transform: nil))
    }

    // MARK: - Drawing

    /// Fits `draw` into the square `rect` of the current context.
    private static func draw(in rect: CGRect, color: NSColor, _ draw: (CGContext) -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 100, y: rect.height / 100)
        context.setFillColor(color.cgColor)
        draw(context)
        context.restoreGState()
    }

    /// A template image, so macOS tints it for light and dark menu bars. The portal is about 14 pt high, as tall as Wi-Fi or the battery look.
    static func menuBarImage(_ pose: Pose) -> NSImage {
        let image = NSImage(size: NSSize(width: 15, height: 15), flipped: false) { bounds in
            draw(in: bounds, color: .black) { context in
                context.addPath(small)
                context.fillPath()
                guard pose.digits > 0 else { return }
                context.setAlpha(pose.digits)
                context.addPath(flying(pose.way))
                context.fillPath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static let lime = NSColor(srgbRed: 208 / 255, green: 1, blue: 0, alpha: 1)

    /// App icon on Apple's 1024 grid (824 pt body). The smallest sizes show only the portal: digits could not be read there.
    static func drawAppIcon(in bounds: CGRect) {
        let unit = bounds.width / 1024
        let body = bounds.insetBy(dx: 100 * unit, dy: 100 * unit)
        lime.set()
        NSBezierPath(roundedRect: body, xRadius: 185 * unit, yRadius: 185 * unit).fill()
        draw(in: body.insetBy(dx: 87 * unit, dy: 87 * unit), color: .black) { context in
            context.addPath(bounds.width < 64 ? small : outline)
            context.fillPath()
        }
    }
}
