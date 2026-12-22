import Foundation

/// The way from Catapult to Freeport. Versions up to 0.3.2 accept only an app called Catapult, so every release also has one:
/// the same program, with the released Freeport.zip inside. It puts Freeport next to itself, leaves it what only Catapult can
/// read, opens it and quits. Freeport then takes over the rest, see `FormerName`.
///
/// Whatever fails, Catapult goes on working as before and tries again at its next start. The same after a cut at any point.
@MainActor
public struct Handover {
    /// What Freeport has on this Mac already.
    public enum Stage: Equatable, Sendable {
        case unused
        /// It has data of its own, perhaps another key, but has not taken over everything.
        case begun
        case done

        public init(settings: [String: Any], hasList: Bool) {
            self = settings["tookOver"] != nil ? .done : hasList || settings["started"] != nil || settings["mac"] != nil ? .begun : .unused
        }
    }

    /// The key of this Mac under Freeport's name.
    public protocol Key {
        var exists: Bool { get }
        func remove() throws
        /// Leaves a copy that this app and `app` may read.
        func leave(readableBy app: URL) throws
    }

    nonisolated static let app = "Freeport.app"
    private let installed: URL, archive: URL, version: Version, temporary: URL
    private let check: @Sendable (URL) throws -> Void
    private let settings: any Settings, stage: () -> Stage, key: any Key, login: any LoginItem, open: (URL) async -> Bool

    /// Nil if this is not the Catapult that has Freeport inside. `open` returns false if Freeport does not run afterwards.
    public init?(app: Bundle, team: String, settings: any Settings, stage: @escaping () -> Stage, login: any LoginItem, open: @escaping (URL) async -> Bool) {
        guard Program.isFormer, !team.isEmpty, let archive = app.url(forResource: "Freeport", withExtension: "zip"),
              let version = Release.version(of: app.bundleURL) else { return nil }
        let requirement = Signature.requirement(identifier: Program.identifier, team: team)
        self.init(installed: app.bundleURL, archive: archive, version: version, temporary: FileManager.default.temporaryDirectory,
                  check: { try Signature.check($0, requirement: requirement) }, settings: settings, stage: stage,
                  key: KeychainHandover(), login: login, open: open)
    }

    init(installed: URL, archive: URL, version: Version, temporary: URL, check: @escaping @Sendable (URL) throws -> Void, settings: any Settings,
         stage: @escaping () -> Stage, key: any Key, login: any LoginItem, open: @escaping (URL) async -> Bool) {
        (self.installed, self.archive, self.version, self.temporary, self.check) = (installed, archive, version, temporary, check)
        (self.settings, self.stage, self.key, self.login, self.open) = (settings, stage, key, login, open)
    }

    /// Call this after the data of this copy has been read, and before it goes to the network.
    /// - Returns: true if Freeport runs now, so that this copy has to quit.
    public func run() async -> Bool {
        // Freeport was opened before, but did not get to its end.
        restoreLogin()
        do {
            let freeport = try await Self.place(nextTo: installed, from: archive, version: version, temporary: temporary, check: check)
            // A Freeport that has been used has its own key, and other Macs may know it.
            if stage() == .unused { try leaveKey(readableBy: freeport) }
            // Written down before it is turned off, and kept until Freeport has read it.
            let opensAtLogin = login.state == .on
            settings.set(opensAtLogin || settings.object(forKey: "autoLaunch") as? Bool == true, forKey: "autoLaunch")
            if opensAtLogin { try login.turnOff() }
            guard await open(freeport) else { throw FreeportError.file("It does not open.") }
            return true
        } catch {
            NSLog("Freeport is not in place yet: %@", error.localizedDescription)
            restoreLogin()
            return false
        }
    }

    private func restoreLogin() {
        if settings.object(forKey: "autoLaunch") as? Bool == true, login.state == .off {
            try? login.turnOn()
            // Still written down, for the next try.
            if login.state == .off { return }
        }
        settings.set(nil, forKey: "autoLaunch")
    }

    /// Replaces only a key that this app has left there itself. Any other is Freeport's own.
    private func leaveKey(readableBy app: URL) throws {
        if key.exists {
            guard settings.object(forKey: "leftKey") as? Bool == true else { return }
            try key.remove()
        }
        settings.set(true, forKey: "leftKey")
        try key.leave(readableBy: app)
    }

    /// Makes sure that Freeport in at least this version lies next to this app. Off the main thread, because it takes a while.
    nonisolated private static func place(nextTo installed: URL, from archive: URL, version: Version, temporary: URL,
                                          check: @Sendable (URL) throws -> Void) async throws -> URL {
        let files = FileManager.default, applications = installed.deletingLastPathComponent(), target = applications.appending(path: app)
        for name in try files.contentsOfDirectory(atPath: applications.path) where isDraft(name) { Unpack.remove(applications.appending(path: name)) }
        // Also a link that leads nowhere is there.
        let isThere = (try? files.attributesOfItem(atPath: target.path)) != nil
        if isThere {
            // Something else may have this name, and is not touched then.
            guard Unpack.app(named: app, in: applications) != nil else { throw FreeportError.file("Something else is called \(app).") }
            try check(target)
            if let present = Release.version(of: target), !(present < version) { return target }
        }
        func verify(_ app: URL) throws {
            try check(app)
            guard Release.version(of: app) == version else { throw FreeportError.file("It is not the expected version.") }
        }
        let folder = temporary.appending(path: "Freeport-handover-" + UUID().uuidString), draft = applications.appending(path: ".Freeport-\(UUID().uuidString).app")
        defer {
            Unpack.remove(folder)
            Unpack.remove(draft)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let unpacked = try await Unpack.app(named: app, onlyOneIn: archive, to: folder)
        try verify(unpacked)
        try files.copyItem(at: unpacked, to: draft)
        try verify(draft)
        // In one step, so that there is always either nothing, the old one or the new one.
        if isThere {
            _ = try files.replaceItemAt(target, withItemAt: draft)
        } else if renamex_np(draft.path, target.path, UInt32(RENAME_EXCL)) != 0 {
            throw FreeportError.file("It could not be put in place.")
        }
        return target
    }

    /// Left by a cut while Freeport was being put in place.
    nonisolated static func isDraft(_ name: String) -> Bool {
        name.hasPrefix(".Freeport-") && name.hasSuffix(".app") && UUID(uuidString: String(name.dropFirst(10).dropLast(4))) != nil
    }
}
