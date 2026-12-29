// Usage: screenshot FOLDER. Draws the window in its states, and the logo. Nothing appears on the screen.
import AppKit
import SwiftUI

/// Pixels per point. Pictures for a letter are drawn sharper.
nonisolated(unsafe) var scale = 2.0

final class SharpWindow: NSWindow {
    var scale = 2.0
    override var backingScaleFactor: CGFloat { scale }
}

func bitmap(_ size: NSSize, _ draw: () -> Void) -> NSBitmapImageRep {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return image
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let folder = URL(filePath: CommandLine.arguments[1])
    func save(_ image: NSBitmapImageRep, _ name: String) {
        try! image.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }

    @MainActor func shoot(_ model: AppModel, dark: Bool = false, hovered: FooterItem? = nil, isPointerInside: Bool = false) -> NSBitmapImageRep {
        let view = NSHostingView(rootView: PanelView(model: model, hovered: hovered, isPointerInside: isPointerInside).environment(\.controlActiveState, .key))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let size = view.bounds.size
        // Sharper than the screen: a window that says it has more pixels per point, so text and icons are drawn for it.
        var window: SharpWindow?
        if scale != 2 {
            window = SharpWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window!.scale = scale
            window!.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        }
        let shot = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: shot)
        shot.size = size
        _ = window
        let margin = 40.0, rect = NSRect(origin: NSPoint(x: margin, y: margin), size: view.bounds.size)
        return bitmap(NSSize(width: rect.width + 2 * margin, height: rect.height + 2 * margin)) {
            let shape = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12), context = NSGraphicsContext.current!.cgContext
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
            NSColor.white.set()
            shape.fill()
            context.restoreGState()
            context.saveGState()
            shape.addClip()
            shot.draw(in: rect)
            context.restoreGState()
        }
    }

    let air = Row(id: "1", name: "MacBook Air", caption: "Drop files here"), mini = Row(id: "2", name: "Mac mini", caption: "Drop files here")
    func transfer(_ state: Transfer.State, _ moved: Int64) -> Row {
        var transfer = Transfer(id: UUID(), peerID: "2", peerName: "Mac mini", isIncoming: false, title: "Holiday photos", total: 100, moved: moved)
        transfer.state = state
        return Row(id: "2", name: "Mac mini", isPaired: true, transfers: [transfer])
    }
    let sending = shoot(AppModel([air, transfer(.moving, 62)]))
    save(sending, "screenshot.png")
    @MainActor func off() -> AppModel {
        let model = AppModel([air])
        (model.autoLaunch, model.autoUpdate, model.shortcut) = (false, false, nil)
        return model
    }
    @MainActor func special(problem: String? = nil, note: String? = nil) -> AppModel {
        let model = AppModel(problem == nil ? [air] : [])
        (model.problem, model.updateNote) = (problem, note)
        return model
    }
    /// Claude access just turned on.
    @MainActor func claude() -> AppModel {
        let model = AppModel([air, mini])
        (model.claudeAccess, model.offersClaudeHelp) = (true, true)
        return model
    }
    let names = ["MacBook Air", "Mac mini", "Mac Studio", "iMac in the kitchen", "MacBook Pro"]
    let many = names.enumerated().map { $1 == "Mac mini" ? transfer(.moving, 62) : Row(id: $1, name: $1, caption: "Drop files here") }
    let shots = [
        shoot(AppModel([])), shoot(AppModel([air, mini])), sending, shoot(AppModel(many)), shoot(AppModel([air])), shoot(AppModel([transfer(.done, 100)])),
        shoot(AppModel([transfer(.waiting, 0), air])), shoot(AppModel([air], pairRequest: PairRequest(name: "Mac mini"))),
        shoot(AppModel([mini], pinShown: PINShown(name: "Mac mini", pin: "4821"))),
        shoot(AppModel([air], pinAsked: PINAsked(name: "Mac mini", isRetry: false))),
        shoot(AppModel([], isNetworkDenied: true)),
        shoot(AppModel([air, mini], message: "Allow Freeport in System Settings → General → Login Items.")),
        shoot(AppModel([air, transfer(.moving, 62)]), dark: true),
        shoot(AppModel([air], pairRequest: PairRequest(name: "Mac mini")), dark: true),
        shoot(AppModel([transfer(.moving, 62)]), dark: true), shoot(AppModel(Array(many.prefix(3)))),
        shoot(off()), shoot(off(), dark: true),
        shoot(AppModel([air], message: "Turn on Auto-launch to receive files after a restart. Pair your Macs again: this Mac has a new key. "
                + "If macOS asks, allow the local network again, so that Freeport finds your Macs.")),
        shoot(AppModel([air], message: "Catapult is now called Freeport. If macOS asks, allow the local network again, so that Freeport finds your Macs.")),
        shoot(special(note: "Move Freeport to Applications to update"), hovered: .update), shoot(off(), hovered: .shortcut), shoot(AppModel([air, mini]), hovered: .folder), {
            let folder = AppModel.folder
            AppModel.folder = URL(filePath: "/Volumes/Archive Disk/Projects 2026/Photos from the trip to the mountains/Received")
            defer { AppModel.folder = folder }
            return shoot(AppModel([air, mini]), dark: true, hovered: .folder)
        }(),
        shoot(special(problem: "Freeport could not read its key from the Keychain. Quit Freeport and open it again.")),
        shoot(AppModel([transfer(.done, 100)]), dark: true),
        shoot(AppModel([air, mini]), isPointerInside: true), shoot(AppModel([air, mini]), dark: true, isPointerInside: true),
        shoot(AppModel([air, mini]), hovered: .claude), shoot(claude(), hovered: .claude), shoot(claude()), shoot(claude(), dark: true),
    ]
    // Only the strip after Claude access is turned on makes the window taller.
    precondition(Set(shots.filter { $0.size.height > 0 }.map(\.size.height)).count <= 2, "The window must not change its size.")
    // For a letter about Claude access: one Mac, the robot on. Kept out of docs by build.sh.
    if CommandLine.arguments.count > 2 {
        let extra = URL(filePath: CommandLine.arguments[2])
        scale = 4
        defer { scale = 2 }
        let macBook = Row(id: "1", name: "MacBook", caption: "Drop files here")
        @MainActor func one(help: Bool) -> AppModel {
            let model = AppModel([macBook])
            (model.claudeAccess, model.offersClaudeHelp) = (true, help)
            return model
        }
        for (name, shot) in [("claude-macbook", shoot(one(help: false))), ("claude-macbook-help", shoot(one(help: true))),
                             ("claude-macbook-dark", shoot(one(help: false), dark: true)),
                             ("claude-macbook-help-dark", shoot(one(help: true), dark: true)),
                             ("claude-off-tip", shoot(AppModel([macBook]), hovered: .claude)),
                             ("claude-off-tip-dark", shoot(AppModel([macBook]), dark: true, hovered: .claude))] {
            try! shot.representation(using: .png, properties: [:])!.write(to: extra.appending(path: name + ".png"))
        }
    }
    let columns = 4, lines = (shots.count + 3) / 4, cell = shots[0].size
    save(bitmap(NSSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(lines))) {
        NSColor(white: 0.93, alpha: 1).set()
        NSRect(x: 0, y: 0, width: cell.width * CGFloat(columns), height: cell.height * CGFloat(lines)).fill()
        for (i, shot) in shots.enumerated() {
            shot.draw(in: NSRect(x: cell.width * CGFloat(i % columns), y: cell.height * CGFloat(lines - 1 - i / columns), width: cell.width, height: cell.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
    }, "states.png")
    save(bitmap(NSSize(width: 128, height: 128)) { Logo.drawAppIcon(in: CGRect(x: 0, y: 0, width: 128, height: 128)) }, "icon.png")
    var svg = ""
    Logo.outline.applyWithBlock { step in
        let count = [.moveToPoint: 1, .addLineToPoint: 1, .addQuadCurveToPoint: 2, .addCurveToPoint: 3][step.pointee.type] ?? 0
        let letter = [.moveToPoint: "M", .addLineToPoint: "L", .addQuadCurveToPoint: "Q", .addCurveToPoint: "C"][step.pointee.type] ?? "Z"
        svg += letter + (0..<count).map { String(format: "%.2f %.2f", step.pointee.points[$0].x, 100 - step.pointee.points[$0].y) }.joined(separator: " ")
    }
    try! "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 100\"><path d=\"\(svg)\"/></svg>\n"
        .write(to: folder.appending(path: "logo.svg"), atomically: true, encoding: .utf8)
    // The menu bar, light and dark: at rest, without another Mac, and while files move.
    save(bitmap(NSSize(width: 480, height: 120)) {
        for (line, isDark) in [false, true].enumerated() {
            let row = CGRect(x: 0, y: 60 * (1 - line), width: 480, height: 60)
            NSColor(white: isDark ? 0.16 : 0.91, alpha: 1).set()
            row.fill()
            for (i, way) in [nil, nil, 0, 0.25, 0.5, 0.75, 1, 1.5].enumerated() {
                let template = Logo.menuBarImage(way.map { Logo.Pose(way: $0, digits: 1) } ?? .init())
                let tinted = NSImage(size: template.size, flipped: false) { bounds in
                    template.draw(in: bounds)
                    (isDark ? NSColor.white : .black).set()
                    bounds.fill(using: .sourceAtop)
                    return true
                }
                let side = i == 0 || i == 2 ? 19.0 : 38
                tinted.draw(in: CGRect(x: 30 + 60 * Double(i) - side / 2, y: row.midY - side / 2, width: side, height: side), from: .zero,
                            operation: .sourceOver, fraction: i == 1 ? 0.35 : 1)
            }
        }
    }, "logo-motion.png")
}
