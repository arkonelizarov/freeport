import Foundation

/// What the user has chosen. A setting that cannot be read counts as not chosen, and the others stay.
public struct Choices {
    private let settings: any Settings
    public init(_ settings: any Settings) { self.settings = settings }

    public var autoUpdate: Bool {
        get { settings.object(forKey: "autoUpdate") as? Bool ?? true }
        nonmutating set { settings.set(newValue, forKey: "autoUpdate") }
    }

    /// Where received files go.
    public var folder: URL {
        get {
            guard let path = settings.object(forKey: "folder") as? String, path.hasPrefix("/") else { return ReceivedFolder.standard }
            return URL(filePath: path)
        }
        nonmutating set { settings.set(newValue.path, forKey: "folder") }
    }

    /// nil if it is turned off, which is kept as empty data. The standard one if it cannot be read.
    public func shortcut<Shortcut: Decodable>(standard: Shortcut) -> Shortcut? {
        guard let data = settings.object(forKey: "shortcut") as? Data else { return standard }
        return data.isEmpty ? nil : (try? JSONDecoder().decode(Shortcut.self, from: data)) ?? standard
    }

    /// Encoding plain numbers and a text cannot fail.
    public func setShortcut(_ new: (some Encodable)?) {
        settings.set(new.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: "shortcut")
    }
}

/// The folder for received files. Nobody else who uses this Mac can look into one that Freeport makes.
public enum ReceivedFolder {
    static let standard = URL.homeDirectory.appending(path: Program.name)
    /// It stays for everyone who used the app under its former name.
    public static let former = URL.homeDirectory.appending(path: "Catapult")

    /// The folder as people read it: "~/Freeport" in the home folder, the whole path elsewhere.
    public static func shown(_ folder: URL, home: URL = .homeDirectory) -> String {
        func plain(_ url: URL) -> String {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        let path = plain(folder), base = plain(home)
        guard base != "/", path == base || path.hasPrefix(base + "/") else { return path }
        return "~" + path.dropFirst(base.count)
    }

    /// Makes it if it is not there. It may be on a disk that is not connected now.
    public static func make(_ folder: URL) throws {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw FreeportError.noFolder }
    }

    /// Does the same once for a standard folder that is already there. After that, and for a folder that the user chose,
    /// the user decides.
    public static func closeOnce(_ settings: any Settings) {
        closeOnce(settings, folder: Choices(settings).folder.path == former.path ? former : standard)
    }

    static func closeOnce(_ settings: any Settings, folder: URL) {
        guard settings.object(forKey: "closedFolder") == nil else { return }
        var info = stat()
        if lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 != 0 {
            guard chmod(folder.path, info.st_mode & 0o700) == 0 else { return }
        }
        settings.set(true, forKey: "closedFolder")
    }
}
