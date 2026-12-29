import Foundation

/// Installs new releases from GitHub by itself. A download is used only if it is signed with the
/// same team's Developer ID, notarized by Apple and newer than this copy; otherwise it is ignored.
@MainActor
public final class Updater {
    /// Of the app and its download.
    private nonisolated let name: String
    private let repository: String
    private let team: String
    private let launched: Version, launchedBuild: Int
    private let installed: URL
    /// Someone may have replaced the app by hand while this copy runs on, so the disk is asked.
    private var current: Version { Release.version(of: installed) ?? launched }
    private var currentBuild: Int { Release.build(of: installed) ?? launchedBuild }
    /// Holds a download until it is installed.
    private let temporary: URL
    private nonisolated let requirement: String
    private nonisolated let session: URLSession
    private let reopen: (URL) throws -> Void
    private let quit: () -> Void
    /// Shared by the open app and Freeport --mcp, so that only one of them swaps the app at a time.
    private let lock: URL
    /// Nothing is kept between requests: no cookies and no cache.
    static var network: URLSessionConfiguration {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        // A download that takes longer is given up, and tried again at the next check.
        settings.timeoutIntervalForResource = 600
        return settings
    }
    private var isRunning = false
    private var clearing: Task<Void, Never>?
    private var isEnabled: @MainActor () -> Bool = { false }
    private var canRestart: @MainActor () -> Bool = { false }
    /// What the updater is doing, in a few words, or nil when there is nothing to say.
    public var onNote: (String?) -> Void = { _ in }

    /// Tells the new copy that an update opened it, so it shows no window.
    public static let quietly = "--quietly"

    /// `app` is the running copy. `quit` ends it.
    public convenience init(app: Bundle, repository: String, team: String, quit: @escaping () -> Void) {
        let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = (app.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Release.build) ?? 0
        self.init(name: Program.name, repository: repository, team: team, current: Version(version) ?? Version("0.0.0")!, build: build, installed: app.bundleURL,
                  requirement: Signature.requirement(identifier: app.bundleIdentifier ?? "", team: team), network: Self.network,
                  reopen: { try Reopen.start($0, named: Program.name, argument: Self.quietly) }, quit: quit,
                  lock: URL.applicationSupportDirectory.appending(path: app.bundleIdentifier ?? Program.identifier).appending(path: "update.lock"))
    }

    init(name: String, repository: String, team: String, current: Version, build: Int, installed: URL, temporary: URL = FileManager.default.temporaryDirectory,
         requirement: String, network: URLSessionConfiguration, reopen: @escaping (URL) throws -> Void, quit: @escaping () -> Void,
         lock: URL = FileManager.default.temporaryDirectory.appending(path: "freeport-update-\(UUID().uuidString).lock")) {
        self.lock = lock
        self.name = name
        (self.repository, self.team, self.launched, self.launchedBuild, self.installed) = (repository, team, current, build, installed)
        (self.temporary, self.requirement, self.reopen, self.quit) = (temporary, requirement, reopen, quit)
        session = URLSession(configuration: network)
    }

    deinit { session.invalidateAndCancel() }

    /// Checks a minute after launch and then every hour, while `isEnabled` says so.
    public func start(isEnabled: @escaping @MainActor () -> Bool, canRestart: @escaping @MainActor () -> Bool) {
        allow(isEnabled: isEnabled, canRestart: canRestart)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))   // never cancelled, like the one below
            while let self {
                await self.check()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func allow(isEnabled: @escaping @MainActor () -> Bool, canRestart: @escaping @MainActor () -> Bool) {
        self.isEnabled = isEnabled
        self.canRestart = canRestart
    }

    /// Looks for a newer release right now and installs it. `evenIfOff` is for Claude's request: then Auto-update does not
    /// have to be on.
    public func check(evenIfOff: Bool = false) async {
        let saved = self.isEnabled
        let isEnabled: @MainActor () -> Bool = { evenIfOff || saved() }
        guard !repository.isEmpty, !team.isEmpty, isEnabled(), !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        clearing?.cancel()
        onNote("Checking…")
        let folder = temporary.appending(path: "Freeport-update-" + UUID().uuidString)
        defer { Unpack.remove(folder) }
        do {
            let current = current
            let release = try await latestRelease()
            if current < release.version {
                // Also when macOS runs a fresh download from a read-only place.
                guard FileManager.default.isWritableFile(atPath: installed.deletingLastPathComponent().path) else {
                    onNote("Move \(Program.name) to Applications to update")
                    return
                }
                onNote("Updating to \(release.version)…")
                let app = try await download(release, to: folder), build = currentBuild
                try await verify(app, version: release.version, above: build)
                try await Update.whenUnused(isEnabled: isEnabled, canRestart: canRestart,
                                            check: { try await verify(app, version: release.version, above: build) }, install: { try install(app, from: folder) })
                onNote(nil)
                return
            }
            onNote("Up to date · \(current) (\(currentBuild))")
        } catch {
            // Tried again at the next check; nothing the user must do.
            NSLog("Freeport update failed: %@", error.localizedDescription)
            onNote("Could not update")
        }
        // The result stays for a moment; a new check does not have to wait for it.
        clearing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.onNote(nil) }
        }
    }

    // MARK: - For Claude

    public var isSet: Bool { !repository.isEmpty && !team.isEmpty }
    /// "1.1.0 (13)", as on the disk now.
    public var installedShown: String { "\(current) (\(currentBuild))" }
    public var installedVersion: String { current.description }
    public var canReplace: Bool { FileManager.default.isWritableFile(atPath: installed.deletingLastPathComponent().path) }

    /// The newest release's version, and whether it is newer than the copy on the disk.
    public func latest() async throws -> (version: String, isNewer: Bool) {
        let release = try await latestRelease()
        return (release.version.description, current < release.version)
    }

    /// Installs the newest release now, while the app is closed: Freeport --mcp does it. The app is replaced, not opened.
    /// `mayReplace` is asked right before the swap and stops it by throwing.
    public func installClosed(mayReplace: @MainActor () throws -> Void) async throws {
        guard isSet, !isRunning else { throw FreeportError.file("An update is under way already.") }
        isRunning = true
        defer { isRunning = false }
        let folder = temporary.appending(path: "Freeport-update-" + UUID().uuidString)
        defer { Unpack.remove(folder) }
        let release = try await latestRelease()
        guard current < release.version else { return }
        let app = try await download(release, to: folder), build = currentBuild
        try await verify(app, version: release.version, above: build)
        // Checked again right before the swap, as the app does.
        try await verify(app, version: release.version, above: build)
        try replace(with: app) {
            // Under the lock: much may have changed while it was waited for.
            try mayReplace()
            guard let new = Release.build(of: app), new > currentBuild else { throw FreeportError.file("The installed copy is not older any more.") }
        }
    }

    /// Swaps the app in one step, under the update lock. `check` runs under the lock right before, and stops it by throwing.
    private func replace(with app: URL, check: () throws -> Void) throws {
        try? FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let held = FileLock(lock, waiting: .seconds(30)) else { throw FreeportError.file("Another update is being installed.") }
        defer { withExtendedLifetime(held) {} }
        try check()
        _ = try FileManager.default.replaceItemAt(installed, withItemAt: app)
    }

    /// The installed app is the one it claims to be: signed by the same team.
    public var isInstalledSigned: Bool { (try? Signature.check(installed, requirement: requirement)) != nil }

    private func latestRelease() async throws -> Release {
        var request = URLRequest(url: try Release.latest(of: repository))
        request.httpMethod = "HEAD"
        // Otherwise an answer up to a minute old may come from the cache.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await session.bytes(for: request, delegate: Redirects(areFollowed: false))
        bytes.task.cancel()
        guard let response = response as? HTTPURLResponse, response.statusCode == 302,
              let location = response.value(forHTTPHeaderField: "Location") else { throw FreeportError.file("GitHub did not answer.") }
        return try Release(location: location, repository: repository, name: name)
    }

    nonisolated private func fetch(_ url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: Redirects(areFollowed: true))
        // Leaving early, for any reason, also ends the download.
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw FreeportError.file("GitHub did not answer.") }
        let size = try Release.size(response.value(forHTTPHeaderField: "Content-Length"))
        let data = try await Data(bytes, limit: size)
        guard data.count == size else { throw FreeportError.file("The download failed.") }
        return data
    }

    /// Off the main thread, like `verify`: both take a while.
    nonisolated private func download(_ release: Release, to folder: URL) async throws -> URL {
        let zip = try await fetch(release.zip)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "download.zip")
        try zip.write(to: file)
        return try await Unpack.app(named: name + ".app", onlyOneIn: file, to: folder)
    }

    /// The right signature, the version the release promised, and a larger build number than the installed one. So an old
    /// build cannot pass for a new one.
    nonisolated private func verify(_ app: URL, version: Version, above build: Int) async throws {
        try Signature.check(app, requirement: requirement)
        guard Release.version(of: app) == version else { throw FreeportError.file("The download is not the expected version.") }
        guard let new = Release.build(of: app), new > build else { throw FreeportError.file("The download has no larger build number.") }
    }

    /// Swaps the app in one step, and opens the new copy quietly once this one is gone. If the swap fails, the old
    /// copy stays as it was.
    private func install(_ app: URL, from folder: URL) throws {
        try replace(with: app) {
            // Claude's program may have installed it meanwhile.
            guard let new = Release.build(of: app), new > currentBuild else { throw FreeportError.file("The installed copy is not older any more.") }
        }
        try reopen(installed)
        // Quitting skips the usual cleanup.
        Unpack.remove(folder)
        quit()
    }
}

/// Follows an answer to another address only where that is wanted, and only over HTTPS.
final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
    private let areFollowed: Bool
    init(areFollowed: Bool) { self.areFollowed = areFollowed }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        areFollowed && request.url?.scheme == "https" ? request : nil
    }
}
