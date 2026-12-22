import AppKit
import Carbon.HIToolbox
import FreeportCore

/// Keys that open and close the window from any app.
struct Shortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt
    let key: String

    static let standard = Shortcut(code: UInt32(kVK_ANSI_S), modifiers: NSEvent.ModifierFlags([.option, .command]).rawValue, key: "S")

    init(code: UInt32, modifiers: UInt, key: String) {
        self.code = code
        self.modifiers = modifiers
        self.key = key
    }

    /// Needs ⌘, ⌥ or ⌃, so that plain typing never opens the window. Function keys type nothing, so they work alone.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let function = Self.functionKeys.firstIndex(of: Int(event.keyCode)).map { "F\($0 + 1)" }
        guard function != nil || !flags.isDisjoint(with: [.command, .option, .control]),
              let key = function ?? Self.names[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else { return nil }
        self.init(code: UInt32(event.keyCode), modifiers: flags.rawValue, key: key)
    }

    var text: String { Self.symbols.filter { flags.contains($0.0) }.map(\.1).joined() + key }
    fileprivate var carbon: UInt32 { Self.symbols.filter { flags.contains($0.0) }.reduce(0) { $0 | UInt32($1.2) } }
    private var flags: NSEvent.ModifierFlags { .init(rawValue: modifiers) }

    private static let symbols: [(NSEvent.ModifierFlags, String, Int)] =
        [(.control, "⌃", controlKey), (.option, "⌥", optionKey), (.shift, "⇧", shiftKey), (.command, "⌘", cmdKey)]
    /// F1 to F20. Their characters are private ones that show as nothing.
    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                       kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
    private static let names = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ForwardDelete: "⌦", kVK_ANSI_KeypadEnter: "⌤"]
}

/// Listens for one shortcut in every app. macOS tells only about these keys, so no permission is needed.
@MainActor final class ShortcutListener {
    var onPress: () -> Void = {}
    private var registered: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// False if macOS or another app has these keys. An app that did not ask for them alone stays unnoticed: macOS does
    /// not tell about it.
    @discardableResult
    func listen(for shortcut: Shortcut?) -> Bool {
        if let registered { UnregisterEventHotKey(registered) }
        registered = nil
        guard let shortcut else { return true }
        var used: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&used) == noErr, let list = used?.takeRetainedValue() as? [[String: Any]],
           SystemKeys.use(code: shortcut.code, modifiers: shortcut.carbon, in: list) { return false }
        if handler == nil {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
                MainActor.assumeIsolated { Unmanaged<ShortcutListener>.fromOpaque(me!).takeUnretainedValue().onPress() }
                return noErr
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        return RegisterEventHotKey(shortcut.code, shortcut.carbon, EventHotKeyID(signature: 0x4354_504C, id: 1),
                                   GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &registered) == noErr
    }
}
