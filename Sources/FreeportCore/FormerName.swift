import Foundation

/// Where settings are kept. Tests use one in memory.
public protocol Settings: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}
extension UserDefaults: Settings {}

/// With another bundle identifier this is a new app to macOS, without any settings. Takes over what was left under the
/// former ones. Nothing old is removed before the new can be read, and what is cut off is finished at the next start.
public struct FormerName {
    /// What one former identifier left.
    public struct Place {
        let identifier: String, settings: [String: Any], list: URL

        /// `folder` may hold a list of paired Macs.
        public init(identifier: String, settings: [String: Any], folder: URL) {
            (self.identifier, self.settings) = (identifier, settings)
            list = folder.appending(path: "paired.json")
        }

        var hasList: Bool { FileManager.default.fileExists(atPath: list.path) }
        var isUsed: Bool { !settings.isEmpty || hasList }
    }

    /// "started" and "tookOver" are not among them: they say what each app has done itself.
    private static let choices = ["autoUpdate", "shortcut", "folder", "closedFolder"]

    private let settings: any Settings, places: [Place], list: URL, receivedFiles: URL?

    /// `places` come newest first. Both the new `folder` and the former ones may hold a list. `receivedFiles` is where files
    /// went for everyone who did not choose a folder, if that has changed since.
    public init(settings: any Settings, places: [Place], folder: URL, receivedFiles: URL? = nil) {
        (self.settings, self.receivedFiles) = (settings, receivedFiles)
        // What was left before a former app had taken everything over is of no use any more.
        self.places = Array(places.prefix { $0.settings["tookOver"] == nil }) + places.drop { $0.settings["tookOver"] == nil }.prefix(1)
        list = folder.appending(path: "paired.json")
    }

    /// The app was used on this Mac under a former name, and not everything is taken over yet.
    public var isDue: Bool { settings.object(forKey: "tookOver") == nil && places.contains(where: \.isUsed) }

    /// Whether the former app opened at login. nil if it did not write that down.
    public var autoLaunch: Bool? { former("autoLaunch") as? Bool }

    private func former(_ key: String) -> Any? { places.lazy.compactMap { $0.settings[key] }.first }

    /// What has been chosen under the new name stays.
    public func takeSettings() {
        guard isDue else { return }
        for key in Self.choices where settings.object(forKey: key) == nil {
            if let value = former(key) { settings.set(value, forKey: key) }
        }
        if let receivedFiles, settings.object(forKey: "folder") == nil { settings.set(receivedFiles.path, forKey: "folder") }
        if settings.object(forKey: "notice") == nil, let notice = former("notice") as? String {
            settings.set(notice.replacing("Catapult", with: Program.name), forKey: "notice")
        }
        // These two belong to the key, and only together. Without them a key that was made for this Mac would look like one
        // from before 1.0.0. "mac" comes last, because it says that both are there.
        if settings.object(forKey: "mac") == nil, let mac = former("mac") {
            settings.set(former("mayHaveTwin"), forKey: "mayHaveTwin")
            settings.set(mac, forKey: "mac")
        }
    }

    public func takeList() throws {
        guard isDue, let former = places.first(where: \.hasList), !FileManager.default.fileExists(atPath: list.path) else { return }
        let data = try Data(contentsOf: former.list)
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: list, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list.path)
        guard try Data(contentsOf: list) == data else {
            try? FileManager.default.removeItem(at: list)   // so that the next start tries again
            throw FreeportError.file("The list of paired Macs could not be taken over.")
        }
    }

    /// Call this once everything new has been read. `removeOthers` removes what is not in the folders.
    public func finish(removeOthers: () -> Void) {
        guard isDue else { return }
        for key in Self.choices + ["mac"] where former(key) != nil && settings.object(forKey: key) == nil { return }
        guard !places.contains(where: \.hasList) || FileManager.default.fileExists(atPath: list.path) else { return }
        settings.set(true, forKey: "tookOver")
        // What stays behind does no harm: it is not looked at again.
        for place in places {
            try? FileManager.default.removeItem(at: place.list)
            let folder = place.list.deletingLastPathComponent()
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? FileManager.default.removeItem(at: folder) }
        }
        removeOthers()
    }

    /// The same with the real Trash. Off the main thread, because looking at the signature takes a while.
    public static func discardApp(nextTo app: URL, team: String) {
        let requirement = Signature.requirement(identifier: Program.formerIdentifiers[0], Program.formerIdentifiers[1], team: team)
        Task.detached {
            discardApp(nextTo: app, check: { try Signature.check($0, requirement: requirement) },
                       trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        }
    }

    /// Puts the former app, which lies next to this one, into the Trash. Only if it is really ours: something else may have
    /// its name. Called once, after `finish`: if it does not work, the app stays, and this one quits it whenever it is opened.
    static func discardApp(nextTo app: URL, check: (URL) throws -> Void, trash: (URL) throws -> Void) {
        let folder = app.deletingLastPathComponent()
        guard app.lastPathComponent != Program.formerApp, let former = Unpack.app(named: Program.formerApp, in: folder) else { return }
        do {
            try check(former)
            try trash(former)
        } catch { NSLog("The former app stays: %@", error.localizedDescription) }
    }
}
