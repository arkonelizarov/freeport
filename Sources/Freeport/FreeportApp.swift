import FreeportCore
import Combine
import SwiftUI

@main
@MainActor
final class FreeportApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination {
    private static let shared = FreeportApp()
    private let model = AppModel()
    private let motion = LogoMotion()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var panel = Panel(model: model)
    private var watching: AnyCancellable?
    private var announcements = Announcements()
    private var keys: Any?

    static func main() {
        // First of all: Claude's program gets no icon, no window and no other copy closed.
        switch MCPMode.asked(CommandLine.arguments) {
        case .yes: MCPMode.run { ClaudeMode.app() }
        case .wrongly:
            FileHandle.standardError.write(Data("Freeport: --mcp takes no other arguments.\n".utf8))
            exit(64)
        case .no: break
        }
        // Before anything is read that another copy may still write, or taken over from one with the former name.
        OneCopy.keep(Bundle.main.bundleIdentifier ?? "", former: AppModel.formerIdentifiers)
        NSApplication.shared.delegate = shared
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        motion.onChange = { [item] in item.button?.image = Logo.menuBarImage($0) }
        item.button?.image = Logo.menuBarImage(.init())
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: .leftMouseDown)
        // Files can be dropped on the icon, or held over it until the window opens.
        item.button?.window?.registerForDraggedTypes([.fileURL])
        item.button?.window?.delegate = self
        // Escape first leaves the PIN, and only then closes the window.
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if model.pinAsked != nil { model.enter(nil) } else { hide() }
        }
        NSApp.mainMenu = menu()
        model.onNeedsWindow = { [weak self] in self?.show() }
        model.onQuestion = { [weak self] in self?.show(takingKeys: false) }
        model.close = { [weak self] in self?.hide() }
        model.listener.onPress = { [weak self] in self?.toggle() }
        watching = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.updateIcon()
            self?.announce()
        }
        updateIcon()
        let isQuiet = startedQuietly
        Task {
            guard await model.start(isQuiet: isQuiet) else { return NSApp.terminate(nil) }
            if !isQuiet { openAfterLaunch() }
        }
    }

    /// Started by macOS at login or by an update, not by a person: no window then.
    private var startedQuietly: Bool {
        if CommandLine.arguments.contains(Updater.quietly) { return true }
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// The menu bar places the icon a moment after launch. If it has not by then, the icon is hidden.
    private func openAfterLaunch() {
        Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .seconds(0.1))
                if WindowPlace.screen(of: iconFrame, in: Panel.screens) != nil { break }
            }
            // Let it come to rest there.
            try? await Task.sleep(for: .seconds(0.2))
            show()
        }
    }

    /// Opened again from Finder or Spotlight.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // It may have been moved out of sight.
        if panel.isVisible, !panel.isWholeOnScreen { panel.place(under: iconFrame) }
        show()
        return false
    }

    private func updateIcon() {
        motion.move(model.isMoving)
        // Dimmed while there is no other Mac.
        item.button?.appearsDisabled = !model.hasPeers && !model.isMoving
        item.button?.setAccessibilityLabel(model.isMoving ? "\(Program.name): moving files" : model.hasPeers ? "\(Program.name): ready" : "\(Program.name): no other Mac")
    }

    /// VoiceOver says by itself what has changed.
    private func announce() {
        guard let news = announcements.next(model.news, isWindowOpen: model.isWindowOpen) else { return }
        var text = AttributedString(news)
        text.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(text).post()
    }

    /// Never seen, because Freeport has no menu bar of its own, but macOS takes the usual keys from it: ⌘W and ⌘Q in the
    /// window, ⌘V and the others in the field for the PIN.
    private func menu() -> NSMenu {
        let app = NSMenu(), edit = NSMenu(title: "Edit"), main = NSMenu()
        app.addItem(withTitle: "Close", action: #selector(hide), keyEquivalent: "w").target = self
        app.addItem(withTitle: "Quit \(Program.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for (title, action, key) in [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste), "v"),
                                     ("Select All", #selector(NSText.selectAll), "a")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        for (title, menu) in [(Program.name, app), ("Edit", edit)] { main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu }
        return main
    }

    // MARK: - Window

    @objc private func toggle() { panel.isVisible ? hide() : show() }

    private var iconFrame: CGRect? { item.isVisible ? item.button?.window?.frame : nil }

    private func show(takingKeys: Bool = true) {
        guard !panel.isVisible else { return panel.bring(takingKeys: takingKeys) }
        panel.place(under: iconFrame)
        panel.bring(takingKeys: takingKeys)
        model.isWindowOpen = true
        // The button drops its highlight when the mouse goes up, which ends its own event loop.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { if let self, self.panel.isVisible { self.item.button?.highlight(true) } }
        }
        if keys == nil {
            keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.model.touch()
                    return event.type == .keyDown && self?.record(event) == true
                } ? nil : event
            }
        }
    }

    @objc private func hide() {
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        item.button?.highlight(false)
        model.windowClosed()
    }

    /// Takes the keys for a new shortcut. Escape leaves it as it was, Delete turns it off.
    private func record(_ event: NSEvent) -> Bool {
        guard model.isRecording else { return false }
        switch event.keyCode {
        case 53: model.isRecording = false
        case 51: model.use(nil)
        default: if let new = Shortcut(event) { model.use(new) } else { NSSound.beep() }
        }
        return true
    }

    // MARK: - Dropping on the icon

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        show()
        return .copy
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else { return false }
        model.drop(urls)
        show()
        return true
    }
}

/// The window under the menu bar icon, or in the corner of the screen if the icon is hidden. It stays over other windows until it is closed, so files can be brought from
/// anywhere, and it can be moved. It takes typing without making Freeport the app in front.
final class Panel: NSPanel {
    var onEscape: () -> Void = {}
    private var sizing: NSKeyValueObservation?

    init(model: AppModel) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let controller = NSHostingController(rootView: PanelView(model: model).clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)))
        controller.sizingOptions = .preferredContentSize
        contentViewController = controller
        // Never seen, but VoiceOver says it.
        title = Program.name
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isMovableByWindowBackground = true
        // Panels hide by default when another app comes to the front.
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        sizing = controller.observe(\.preferredContentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.fit() }
        }
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }

    func bring(takingKeys: Bool) { takingKeys ? makeKeyAndOrderFront(nil) : orderFrontRegardless() }

    /// The main screen, the one with the menu bar, comes first.
    static var screens: [WindowPlace.Screen] { NSScreen.screens.map { .init(frame: $0.frame, visible: $0.visibleFrame) } }
    var isWholeOnScreen: Bool { Self.screens.contains { $0.visible.contains(frame) } }

    func place(under icon: NSRect?) {
        guard let size = contentViewController?.view.fittingSize, let frame = WindowPlace.frame(of: size, under: icon, in: Self.screens) else { return }
        setFrame(frame, display: true)
        invalidateShadow()
    }

    /// Grows downwards: the top stays where it is.
    private func fit() {
        guard isVisible, let size = contentViewController?.preferredContentSize, size.width > 0 else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
        invalidateShadow()
    }
}
