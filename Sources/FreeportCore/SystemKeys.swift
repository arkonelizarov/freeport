/// The shortcuts of macOS itself, as `CopySymbolicHotKeys` lists them.
public enum SystemKeys {
    /// Whether macOS uses these keys. Those that are turned off in System Settings are free.
    public static func use(code: UInt32, modifiers: UInt32, in list: [[String: Any]]) -> Bool {
        list.contains {
            $0["kHISymbolicHotKeyEnabled"] as? Bool == true && ($0["kHISymbolicHotKeyCode"] as? Int).map { $0 == Int(code) } == true
                && ($0["kHISymbolicHotKeyModifiers"] as? Int).map { $0 == Int(modifiers) } == true
        }
    }
}
