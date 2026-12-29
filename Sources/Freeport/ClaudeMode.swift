import AppKit
import FreeportCore

/// Freeport as Claude starts it, with `--mcp`: no icon, no window, no network and no Keychain. It asks the open app,
/// which sends the files, through the folder of requests. For an update it asks the open app, or installs by itself when
/// Freeport is closed.
@MainActor
enum ClaudeMode {
    /// Without content: a program that sends it can only make Freeport install a signed release, which it does anyway.
    static let updateNow = Notification.Name("co.superdone.freeport.updateNow")

    private static let bundleID = Bundle.main.bundleIdentifier ?? Program.identifier
    private static let dataFolder = URL.applicationSupportDirectory.appending(path: bundleID)
    private static func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
    private static let ownBuild = Release.build(of: Bundle.main.bundleURL)
    static var shown: String { "\(info("CFBundleShortVersionString")) (\(info("CFBundleVersion")))" }

    /// Only whether a record is written: without the Keychain this process cannot check more, and the app checks it
    /// before every request. Forging it gets nothing but a real update.
    private static func isAllowed() -> Bool { ClaudeAccess.isRecorded(bundleID: bundleID) }

    static func app() -> MCPApp {
        let tools = FreeportTools.tools(client: { RequestClient(.init(dataFolder: dataFolder, isAppOpen: { isAppOpen })) },
                                        check: { await updates.check($0) }, update: { await updates.update($0) })
        return FreeportTools.app(version: shown, tools: tools, isAllowed: { isAllowed() }, replacedBy: replacedBy)
    }

    private static func replacedBy() -> String? {
        guard let build = Release.build(of: Bundle.main.bundleURL), build != ownBuild else { return nil }
        let version = Bundle(url: Bundle.main.bundleURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return "\(version) (\(build))"
    }

    /// The app that a person opened. This program never counts: it has no `NSApplication`, so macOS does not list it.
    private static var isAppOpen: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { $0.processIdentifier != getpid() }
    }

    private static let updater = Updater(app: .main, repository: info("FreeportUpdateRepository"), team: info("FreeportTeam"), quit: {})

    private static let updates = ClaudeUpdate(ClaudeUpdate.World(
        isSet: { updater.isSet },
        shown: { updater.installedShown },
        installedVersion: { updater.installedVersion },
        latest: { try await updater.latest() },
        canReplace: { updater.canReplace },
        isAppOpen: { isAppOpen },
        isAllowed: { isAllowed() },
        askApp: { DistributedNotificationCenter.default().postNotificationName(updateNow, object: nil, userInfo: nil, deliverImmediately: true) },
        installClosed: { try await updater.installClosed(mayReplace: $0) },
        isInstalledSigned: { updater.isInstalledSigned }))
}
