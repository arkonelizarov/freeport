import CoreGraphics

/// Where the window goes. macOS and the person can hide the icon in the menu bar, so the window cannot rely on it.
public enum WindowPlace {
    public struct Screen: Sendable {
        /// The whole screen, and the part without the menu bar and the Dock.
        public let frame, visible: CGRect
        public init(frame: CGRect, visible: CGRect) {
            self.frame = frame
            self.visible = visible
        }
    }

    private static let side = 8.0, gap = 6.0

    /// The screen on whose top edge the icon can be seen. A hidden icon may lie anywhere, also in the middle of nowhere.
    public static func screen(of icon: CGRect?, in screens: [Screen]) -> Screen? {
        guard let icon, icon.width > 0, icon.height > 0 else { return nil }
        return screens.first { screen in
            // A menu bar that hides itself is not left out of the visible part, so the icon may lie inside it.
            screen.frame.contains(CGPoint(x: icon.midX, y: icon.midY)) && icon.minY >= screen.visible.maxY - icon.height - 1
        }
    }

    /// Under the icon, or in the top right corner of the first screen, the main one, if the icon is not there. Always inside the screen.
    /// The top edge does not depend on the height, so it stays where it is when the height changes.
    public static func frame(of size: CGSize, under icon: CGRect?, in screens: [Screen]) -> CGRect? {
        let shown = screen(of: icon, in: screens)
        guard let area = (shown ?? screens.first)?.visible else { return nil }
        let icon = shown == nil ? nil : icon
        let x = icon.map { $0.midX - size.width / 2 } ?? .infinity
        let top = min(icon?.minY ?? .infinity, area.maxY) - gap
        return CGRect(x: max(min(x, area.maxX - size.width - side), area.minX + side),
                      y: max(top - size.height, area.minY), width: size.width, height: size.height)
    }
}
