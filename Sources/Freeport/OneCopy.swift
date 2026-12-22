import AppKit
import FreeportCore

/// Makes sure that only one copy of the app runs. The rule is in `Copy`.
@MainActor
enum OneCopy {
    /// Called before the settings are read, because the other copy may still save something while it quits.
    /// `former` are identifiers of former names.
    static func keep(_ identifier: String, former: [String]) {
        // From here on other copies see this one. Of two that start together, at least the second one to get here sees the other.
        _ = NSApplication.shared
        guard let own = Copy(pid: getpid()) else { return }
        let same = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        let older = former.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:)), apps = same + older
        func copies(_ apps: [NSRunningApplication]) -> [Copy] { apps.compactMap { Copy(pid: $0.processIdentifier) } }
        guard let others = own.toQuit(among: copies(same), former: copies(older)) else { exit(0) }
        func app(_ copy: Copy) -> NSRunningApplication? { apps.first { $0.processIdentifier == copy.pid } }
        if !Copy.quit(others, ask: { app($0)?.terminate() }, force: { app($0)?.forceTerminate() }) {
            NSLog("Another copy does not quit.")
        }
        // One with a former name may also be opened later, and does not know about this one. macOS sends no message about
        // apps without a Dock icon, but this list has them.
        watching = NSWorkspace.shared.observe(\.runningApplications, options: .new) { _, change in
            for app in change.newValue ?? [] where former.contains(app.bundleIdentifier ?? "") {
                app.terminate()
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    if !app.isTerminated { app.forceTerminate() }
                }
            }
        }
    }

    private static var watching: NSKeyValueObservation?
}
