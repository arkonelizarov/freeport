import FreeportCore
import SwiftUI

/// The portal between two Macs. A file waits on the left. While it is sent, it flies through the portal as zeros and ones,
/// which sink into it and come out behind it, and the same file grows on the right. Then the portal becomes a smiling face.
struct PortalView: NSViewRepresentable {
    let state: PortalState

    func makeNSView(context: Context) -> PortalNSView { PortalNSView() }
    func updateNSView(_ view: PortalNSView, context: Context) { view.clock.show(state) }
    static func dismantleNSView(_ view: PortalNSView, coordinator: ()) { view.clock.stop() }
}

final class PortalNSView: NSView {
    let clock = PortalClock()

    init() {
        super.init(frame: .zero)
        clock.onChange = { [weak self] in self?.needsDisplay = true }
        Portal.prepare { [weak self] in self?.needsDisplay = true }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    // Clicks and drops belong to the tile.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        PortalDrawing(motion: clock.motion, isDark: isDark).draw(in: context, size: bounds.size, scale: window?.backingScaleFactor ?? 2)
    }
}

/// Moves the portal, only while something has to move.
@MainActor final class PortalClock {
    private(set) var motion = PortalMotion()
    var onChange: () -> Void = {}
    private var timer: Timer?
    private var last = 0.0

    func show(_ state: PortalState) {
        let isAnimated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard motion.show(state, isAnimated: isAnimated) else { return }
        if state.isRunning, isAnimated { start() } else { stop() }
        onChange()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func start() {
        guard timer == nil else { return }
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            guard self != nil else { return timer.invalidate() }
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                self.motion.step(min(now - self.last, 0.05))
                self.last = now
                if self.motion.isAtRest { self.stop() }
                self.onChange()
            }
        }
        // Keeps moving while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

/// One moment, in a picture of 240 by 110.
@MainActor struct PortalDrawing {
    let motion: PortalMotion, isDark: Bool

    private static let size = CGSize(width: 240, height: 110), middle = CGPoint(x: 120, y: 55)
    private static let left = CGPoint(x: 38, y: 55), right = CGPoint(x: 202, y: 55)
    private static let page = CGSize(width: 33, height: 41), columns = 4

    nonisolated private static func color(_ hex: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    private static let ink = color(0x1C1446), violet = color(0x5C26FF), blue = color(0x00B8FF), white = color(0xFFFFFF)
    private static let onLight = [0x2AA8FF, 0x3A55FF, 0x6A24F5, 0x1C1446].map(color), onDark = [0x7FE0FF, 0x9DB4FF, 0xC9A6FF, 0xFFFFFF].map(color)

    func draw(in context: CGContext, size: CGSize, scale: CGFloat) {
        let unit = min(size.width / Self.size.width, size.height / Self.size.height)
        context.translateBy(x: (size.width - Self.size.width * unit) / 2, y: (size.height - Self.size.height * unit) / 2)
        context.scaleBy(x: unit, y: unit)

        let round = ease(motion.face / 0.75), width = mix(20 * (1 + 0.16 * motion.give), 34, round), height = mix(43 * (1 + 0.02 * motion.give), 34, round)
        drawPortal(in: context, width: width, height: height, pixels: unit * scale)
        if motion.copy > 0 { drawCopy(in: context) }
        // Small tiles get larger digits.
        let digitSize = max(1, 0.62 / unit)
        for digit in motion.digits { draw(digit, in: context, width: width, height: height, size: digitSize) }
        if motion.file > 0 {
            faded(motion.file, in: context) { drawPage(in: context, at: CGPoint(x: Self.left.x - 16 * (1 - ease(motion.file)), y: Self.left.y)) }
        }
    }

    private func drawPortal(in context: CGContext, width: Double, height: Double, pixels: CGFloat) {
        let frame = CGRect(x: Self.middle.x - 1.5 * width, y: Self.middle.y - 1.5 * height, width: 3 * width, height: 3 * height)
        guard case .ready(let portal) = Portal.state else {
            if case .unavailable = Portal.state { drawRing(in: context, width: width, height: height) }
            return
        }
        guard let image = portal.image(width: Int((frame.width * pixels).rounded()), height: Int((frame.height * pixels).rounded()),
                                               time: motion.time, face: motion.face, eyes: motion.eyes, isDark: isDark)
        else { return }
        context.saveGState()
        context.translateBy(x: 0, y: frame.midY * 2)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: frame)
        context.restoreGState()
    }

    private func drawRing(in context: CGContext, width: Double, height: Double) {
        context.setStrokeColor(Self.violet)
        context.setLineWidth(5)
        context.strokeEllipse(in: CGRect(x: Self.middle.x - width, y: Self.middle.y - height, width: 2 * width, height: 2 * height))
    }

    /// The portal faces the file: digits fly in front of it and sink in, and come out behind its other edge.
    private func draw(_ digit: PortalMotion.Digit, in context: CGContext, width: Double, height: Double, size: Double) {
        func random(_ part: Double) -> Double {
            let value = sin((Double(digit.id) + part) * 127.1 + 3.7) * 43758.5453
            return value - value.rounded(.down)
        }
        let way = digit.age / PortalMotion.flight, fade = motion.ending > 0 ? max(0, 1 - motion.ending / 0.3) : 1
        let angle = random(0.5) * 2 * .pi, far = 0.15 + 0.5 * random(0.6).squareRoot()
        let hit = CGPoint(x: Self.middle.x + cos(angle) * far * width * 0.8, y: Self.middle.y + sin(angle) * far * height * 0.72)
        let sinks = 0.44, leaves = 0.5
        func number(at point: CGPoint, scale: Double, tilt: Double, alpha: Double) {
            let place = CGAffineTransform(translationX: point.x, y: point.y).rotated(by: (random(0.1) - 0.5) * 0.7 * tilt)
                .scaledBy(x: (10.5 + 4 * random(0.7)) * scale * size, y: -(10.5 + 4 * random(0.7)) * scale * size)
            context.setAlpha(alpha * fade)
            context.setFillColor((isDark ? Self.onDark : Self.onLight)[digit.id % 4])
            context.addPath(Self.digits[random(0.4) > 0.5 ? 1 : 0].applying(place))
            context.fillPath()
        }
        context.saveGState()
        if way < sinks + 0.02 {
            let part = min(1.12, way / sinks), speed = pow(part, 1.7)
            let start = CGPoint(x: Self.left.x + (random(0) - 0.5) * 24, y: Self.left.y + (random(0.3) - 0.5) * 32)
            context.clip(to: CGRect(x: 0, y: 0, width: hit.x, height: Self.size.height))
            number(at: CGPoint(x: mix(start.x, hit.x + 6, speed), y: mix(start.y, hit.y, ease(part * 0.95))),
                   scale: mix(1, 0.8, speed), tilt: min(1, part), alpha: min(1, way * 14))
        } else if way > leaves, let cell = digit.cell {
            let part = (way - leaves) / (1 - leaves), speed = 1 - pow(1 - part, 1.8), end = Self.place(ofCell: cell)
            let goal = CGPoint(x: end.midX, y: end.midY)
            // Hidden until it is past the edge.
            let outside = CGMutablePath()
            outside.addRect(CGRect(x: Self.middle.x, y: 0, width: Self.size.width, height: Self.size.height))
            outside.addEllipse(in: CGRect(x: Self.middle.x - width * 0.985, y: Self.middle.y - height, width: 2 * width * 0.985, height: 2 * height))
            context.clip(to: CGRect(x: Self.middle.x, y: 0, width: Self.size.width, height: Self.size.height))
            context.addPath(outside)
            context.clip(using: .evenOdd)
            number(at: CGPoint(x: mix(Self.middle.x - 2, goal.x, speed), y: mix(Self.middle.y + (hit.y - Self.middle.y) * 0.8, goal.y, ease(part))),
                   scale: mix(0.8, 0.9, speed), tilt: 1 - part, alpha: min(1, (1 - way) * 11))
        }
        context.restoreGState()

        let since = (way - sinks + 0.03) * PortalMotion.flight / 0.55
        guard since > 0, since < 1 else { return }
        context.saveGState()
        context.addEllipse(in: CGRect(x: Self.middle.x - width, y: Self.middle.y - height, width: 2 * width, height: 2 * height))
        context.clip()
        context.setAlpha((1 - since) * 0.95 * fade)
        context.setStrokeColor(Self.white)
        context.setLineWidth(1.5 * (1 - since) + 0.3)
        for part in [1, 0.5] {
            let x = (1 + 6 * since) * part, y = (2.2 + 13 * since) * part
            context.strokeEllipse(in: CGRect(x: hit.x - x, y: hit.y - y, width: 2 * x, height: 2 * y))
        }
        context.restoreGState()
    }

    /// 0 and 1, one unit high, around the middle.
    private static let digits: [CGPath] = ["0", "1"].map { text in
        let font = NSFont.monospacedSystemFont(ofSize: 100, weight: .bold) as CTFont
        var character = Array(text.utf16), glyph = CGGlyph()
        CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return CGPath(rect: .zero, transform: nil) }
        let box = path.boundingBoxOfPath
        return path.applying(CGAffineTransform(scaleX: 0.01, y: 0.01).translatedBy(x: -box.midX, y: -box.midY))
    }

    /// The file on the right grows from its bottom, cell by cell.
    private func drawCopy(in context: CGContext) {
        let there = motion.filled * Double(PortalMotion.cells), full = Int(there)
        faded(motion.copy, in: context) {
            guard full < PortalMotion.cells else { return drawPage(in: context, at: Self.right) }
            faded(0.2, in: context) { drawPage(in: context, at: Self.right) }
            @MainActor func part(_ cells: [CGRect], alpha: Double) {
                context.saveGState()
                context.clip(to: cells)
                faded(alpha, in: context) { drawPage(in: context, at: Self.right) }
                context.restoreGState()
            }
            if full > 0 { part((0..<full).map(Self.place), alpha: 1) }
            part([Self.place(ofCell: full)], alpha: ease(there - Double(full)))
        }
    }

    private static func place(ofCell cell: Int) -> CGRect {
        let whole = CGRect(x: right.x - 18, y: right.y - 22, width: 36, height: 44), width = whole.width / CGFloat(columns)
        let height = whole.height / CGFloat(PortalMotion.cells / columns)
        return CGRect(x: whole.minX + CGFloat(cell % columns) * width, y: whole.maxY - CGFloat(cell / columns + 1) * height, width: width, height: height)
    }

    private func faded(_ alpha: Double, in context: CGContext, _ draw: () -> Void) {
        guard alpha > 0 else { return }
        guard alpha < 1 else { return draw() }
        context.saveGState()
        context.setAlpha(alpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// A page with a picture, two lines of text and a folded corner.
    private func drawPage(in context: CGContext, at middle: CGPoint) {
        let page = CGRect(x: middle.x - Self.page.width / 2, y: middle.y - Self.page.height / 2, width: Self.page.width, height: Self.page.height)
        let fold: CGFloat = 11
        context.saveGState()
        context.setLineJoin(.round)
        context.setStrokeColor(Self.ink)
        let sheet = CGMutablePath()
        sheet.move(to: CGPoint(x: page.minX, y: page.midY))
        sheet.addArc(tangent1End: CGPoint(x: page.minX, y: page.minY), tangent2End: CGPoint(x: page.midX, y: page.minY), radius: 5)
        sheet.addLine(to: CGPoint(x: page.maxX - fold, y: page.minY))
        sheet.addLine(to: CGPoint(x: page.maxX, y: page.minY + fold))
        sheet.addArc(tangent1End: CGPoint(x: page.maxX, y: page.maxY), tangent2End: CGPoint(x: page.midX, y: page.maxY), radius: 5)
        sheet.addArc(tangent1End: CGPoint(x: page.minX, y: page.maxY), tangent2End: CGPoint(x: page.minX, y: page.midY), radius: 5)
        sheet.closeSubpath()
        context.setFillColor(Self.white)
        context.setLineWidth(2.5)
        context.addPath(sheet)
        context.drawPath(using: .fillStroke)

        let picture = CGRect(x: page.minX + 5, y: page.minY + 14, width: page.width - 10, height: 13.5)
        context.saveGState()
        context.addPath(CGPath(roundedRect: picture, cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.clip()
        let colors = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [Self.blue, Self.violet] as CFArray, locations: nil)!
        context.drawLinearGradient(colors, start: picture.origin, end: CGPoint(x: picture.maxX, y: picture.maxY), options: [])
        context.setFillColor(Self.white)
        context.addLines(between: [(-1, 14.5), (8, 5.5), (13, 10.5), (16.5, 8), (25, 14.5)].map { CGPoint(x: picture.minX + $0.0, y: picture.minY + $0.1) })
        context.fillPath()
        context.fillEllipse(in: CGRect(x: picture.maxX - 6.9, y: picture.minY + 2.1, width: 3.8, height: 3.8))
        context.restoreGState()

        context.setFillColor(Self.ink.copy(alpha: 0.55)!)
        context.fill([CGRect(x: picture.minX, y: page.maxY - 10, width: picture.width, height: 2),
                      CGRect(x: picture.minX, y: page.maxY - 6, width: picture.width * 0.6, height: 2)])

        context.addLines(between: [CGPoint(x: page.maxX - fold, y: page.minY), CGPoint(x: page.maxX, y: page.minY + fold), CGPoint(x: page.maxX - fold, y: page.minY + fold)])
        context.closePath()
        context.setFillColor(Self.violet)
        context.setLineWidth(2)
        context.drawPath(using: .fillStroke)
        context.restoreGState()
    }

    private func mix(_ a: Double, _ b: Double, _ part: Double) -> Double { a + (b - a) * part }
    private func ease(_ value: Double) -> Double {
        let part = max(0, min(1, value))
        return part * part * (3 - 2 * part)
    }
}

private extension CGPath {
    func applying(_ place: CGAffineTransform) -> CGPath {
        var place = place
        return copy(using: &place) ?? self
    }
}
