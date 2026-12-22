import Foundation
import Testing
@testable import FreeportCore

private var files: FileManager { .default }

/// A Mac with Catapult on it, as far as the handover can see it. Every change calls `onChange`, so that a test can look at
/// what would be left if the power went out right then.
@MainActor private final class FakeMac: @preconcurrency Settings, @preconcurrency LoginItem, @preconcurrency Handover.Key {
    struct Left { var settings: [String: Any], login: LoginItemState, key: String?, freeport: Handover.Stage }
    enum Refusal: Error { case no }

    let root: URL
    var applications: URL { root.appending(path: "Applications") }
    var catapult: URL { applications.appending(path: "Catapult.app") }
    var freeport: URL { applications.appending(path: "Freeport.app") }
    private var archive: URL { catapult.appending(path: "Contents/Resources/Freeport.zip") }

    var left: Left
    /// Names of steps that fail.
    var broken: Set<String> = []
    var opened = 0
    var onChange: () throws -> Void = {}

    init(login: LoginItemState = .on, key: String? = nil, freeport: Handover.Stage = .unused) throws {
        root = files.temporaryDirectory.appending(path: "freeport-handover-test-" + UUID().uuidString)
        left = Left(settings: ["started": true], login: login, key: key, freeport: freeport)
        try Self.makeApp(catapult, identifier: "co.superdone.catapult", version: "1.0.0")
        try pack()
    }

    /// The same Mac after a cut.
    init(after left: Left, files copy: URL) {
        (self.left, root) = (left, copy)
    }

    func clean() {
        // macOS remembers an app that was put in place of another one. If it knows none here, this fails, which is fine.
        let forget = Process()
        forget.executableURL = URL(filePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        forget.arguments = ["-u", freeport.path]
        (forget.standardOutput, forget.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        if (try? forget.run()) != nil { try? end(of: forget, "lsregister", seconds: 10) }
        try? files.removeItem(at: root)
    }

    static func makeApp(_ app: URL, identifier: String = "co.superdone.freeport", version: String) throws {
        let contents = app.appending(path: "Contents"), info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version]
        try files.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
    }

    /// Puts an archive into Catapult.
    func pack(identifier: String = "co.superdone.freeport", version: String = "1.0.0", extra: String? = nil) throws {
        let source = root.appending(path: "source"), zip = Process()
        defer { try? files.removeItem(at: source) }
        try Self.makeApp(source.appending(path: "Freeport.app"), identifier: identifier, version: version)
        if let extra { try Data().write(to: source.appending(path: extra)) }
        try? files.removeItem(at: archive)
        zip.executableURL = URL(filePath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--norsrc", source.path, archive.path]
        try zip.run()
        try end(of: zip, "ditto", seconds: 20)
    }

    private func change(_ step: String, _ change: () -> Void) throws {
        if broken.contains(step) { throw Refusal.no }
        change()
        try onChange()
    }

    func object(forKey key: String) -> Any? { left.settings[key] }
    func set(_ value: Any?, forKey key: String) { try! change("settings") { left.settings[key] = value } }
    var state: LoginItemState { left.login }
    func turnOn() throws { try change("turnOn") { left.login = .on } }
    func turnOff() throws { try change("turnOff") { left.login = .off } }
    var exists: Bool { left.key != nil }
    func remove() throws { try change("remove") { left.key = nil } }
    func leave(readableBy app: URL) throws {
        // In place already, so that macOS lets this very app read the key.
        #expect(app == freeport && left.key == nil && Release.version(of: app) != nil)
        try change("leave") { left.key = "copy" }
    }

    /// Stands for the signature: only the identifier counts here.
    private nonisolated static func check(_ app: URL) throws {
        let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == "co.superdone.freeport" else { throw Refusal.no }
    }

    func handOver() async -> Bool {
        let temporary = root.appending(path: "temporary")
        return await Handover(installed: catapult, archive: archive, version: Version("1.0.0")!, temporary: temporary, check: Self.check, settings: self,
                              stage: { self.left.freeport }, key: self, login: self, open: { [self] app in
            #expect(app == freeport)
            try? onChange()
            if broken.contains("open") { return false }
            opened += 1
            return true
        }).run()
    }

    var names: [String] { ((try? files.contentsOfDirectory(atPath: applications.path)) ?? []).sorted() }
    var isClean: Bool { (try? files.contentsOfDirectory(atPath: root.appending(path: "temporary").path))?.isEmpty ?? true }
    /// The choice of the user is never lost: either macOS has it, or it is written down.
    var keepsAutoLaunch: Bool { left.login == .on || left.settings["autoLaunch"] as? Bool == true }
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct HandoverTests {
    private func on(_ mac: FakeMac, _ body: (FakeMac) async throws -> Void) async throws {
        defer { mac.clean() }
        try await body(mac)
    }

    @Test func putsFreeportInPlace() async throws {
        for login in [LoginItemState.on, .off, .needsApproval] {
            try await on(FakeMac(login: login)) { mac in
                #expect(await mac.handOver())
                #expect(mac.names == ["Catapult.app", "Freeport.app"] && mac.isClean && mac.opened == 1)
                #expect(mac.left.key == "copy" && mac.left.settings["autoLaunch"] as? Bool == (login == .on))
                #expect(mac.left.login != .on, "Only Freeport opens at login then")
            }
        }
    }

    /// Whatever is left at any moment, the next start gets to the same end.
    @Test(arguments: [false, true]) func survivesACutAfterEveryStep(isOlderThere: Bool) async throws {
        try await on(FakeMac()) { mac in
            if isOlderThere { try FakeMac.makeApp(mac.freeport, version: "0.9.0") }
            var cuts: [(left: FakeMac.Left, files: URL)] = []
            mac.onChange = {
                let copy = mac.root.appendingPathExtension("cut\(cuts.count)")
                try files.copyItem(at: mac.root, to: copy)
                cuts.append((mac.left, copy))
            }
            #expect(await mac.handOver())
            #expect(cuts.count >= 5)
            for cut in cuts {
                try await on(FakeMac(after: cut.left, files: cut.files)) { mac in
                    #expect(mac.keepsAutoLaunch && mac.names.contains("Catapult.app"))
                    #expect(mac.left.key == nil || mac.left.settings["leftKey"] as? Bool == true, "Otherwise it would count as Freeport's own")
                    // What a cut in the middle of copying leaves.
                    try FakeMac.makeApp(mac.applications.appending(path: ".Freeport-\(UUID().uuidString).app"), version: "1.0.0")
                    #expect(await mac.handOver())
                    #expect(mac.names == ["Catapult.app", "Freeport.app"] && mac.left.key == "copy" && mac.left.login == .off)
                    #expect(mac.left.settings["autoLaunch"] as? Bool == true && Release.version(of: mac.freeport) == Version("1.0.0"))
                }
            }
        }
    }

    @Test(arguments: ["leave", "turnOff", "open"]) func goesOnAsCatapultIfAStepFails(step: String) async throws {
        try await on(FakeMac()) { mac in
            mac.broken = [step]
            for _ in 0..<2 {
                #expect(await !mac.handOver())
                #expect(mac.left.login == .on && mac.left.settings["autoLaunch"] == nil && mac.names.contains("Catapult.app") && mac.isClean)
            }
            mac.broken = []
            #expect(await mac.handOver())
            #expect(mac.left.key == "copy" && mac.left.settings["autoLaunch"] as? Bool == true)
        }
    }

    /// Freeport was opened, but ended before it had taken everything over. The login item could not be restored at first.
    @Test func restoresAutoLaunch() async throws {
        try await on(FakeMac()) { mac in
            #expect(await mac.handOver())
            mac.left.freeport = .begun
            mac.broken = ["turnOn", "open"]
            #expect(await !mac.handOver())
            #expect(mac.keepsAutoLaunch && mac.left.login == .off)
            mac.broken = ["open"]
            #expect(await !mac.handOver())
            #expect(mac.left.login == .on)
        }
    }

    /// Freeport was installed by hand and paired, and has its own key.
    @Test func neverTouchesAKeyOfFreeport() async throws {
        for stage in [Handover.Stage.begun, .done] {
            try await on(FakeMac(key: "own", freeport: stage)) { mac in
                // Also if this Catapult has left one before.
                mac.left.settings["leftKey"] = true
                #expect(await mac.handOver())
                #expect(mac.left.key == "own" && mac.opened == 1)
            }
        }
        // Made by a Freeport that had no time to write down anything else.
        try await on(FakeMac(key: "own")) { mac in
            #expect(await mac.handOver())
            #expect(mac.left.key == "own")
        }
        try await on(FakeMac(key: "cut off")) { mac in
            mac.left.settings["leftKey"] = true
            #expect(await mac.handOver())
            #expect(mac.left.key == "copy", "This one it has left itself")
        }
    }

    @Test func knowsWhetherFreeportHasBeenUsed() {
        #expect(Handover.Stage(settings: [:], hasList: false) == .unused)
        #expect(Handover.Stage(settings: ["NSWindow Frame": "x"], hasList: false) == .unused)
        #expect(Handover.Stage(settings: [:], hasList: true) == .begun)
        for key in ["started", "mac"] { #expect(Handover.Stage(settings: [key: "x"], hasList: false) == .begun) }
        #expect(Handover.Stage(settings: ["started": true, "tookOver": true], hasList: true) == .done)
    }

    @Test func keepsAFreeportThatIsThereAlready() async throws {
        for (version, expected) in [("1.0.0", "1.0.0"), ("1.2.0", "1.2.0"), ("0.9.0", "1.0.0")] {
            try await on(FakeMac()) { mac in
                try FakeMac.makeApp(mac.freeport, version: version)
                #expect(await mac.handOver())
                #expect(Release.version(of: mac.freeport) == Version(expected) && mac.names == ["Catapult.app", "Freeport.app"])
            }
        }
    }

    @Test func leavesSomethingElseWithThatNameAlone() async throws {
        let put: [(FakeMac) throws -> Void] = [
            { try FakeMac.makeApp($0.freeport, identifier: "com.example.other", version: "0.1.0") },
            { try Data("x".utf8).write(to: $0.freeport) },
            { try files.createSymbolicLink(at: $0.freeport, withDestinationURL: $0.catapult) },
            { try files.createSymbolicLink(atPath: $0.freeport.path, withDestinationPath: "/nowhere") },
            // It leads to an app that is right in every other way.
            { mac in
                let elsewhere = mac.root.appending(path: "Elsewhere.app")
                try FakeMac.makeApp(elsewhere, version: "1.0.0")
                try files.createSymbolicLink(at: mac.freeport, withDestinationURL: elsewhere)
            },
        ]
        for put in put {
            try await on(FakeMac()) { mac in
                try put(mac)
                let before = try files.attributesOfItem(atPath: mac.freeport.path)[.systemFileNumber] as? Int
                #expect(await !mac.handOver())
                #expect(try files.attributesOfItem(atPath: mac.freeport.path)[.systemFileNumber] as? Int == before)
                #expect(mac.left.key == nil && mac.left.login == .on && mac.opened == 0 && mac.names == ["Catapult.app", "Freeport.app"])
            }
        }
    }

    @Test func takesOnlyTheExpectedApp() async throws {
        let pack: [(FakeMac) throws -> Void] = [
            { try $0.pack(identifier: "co.superdone.catapult") }, { try $0.pack(version: "0.9.0") }, { try $0.pack(version: "1.0.1") },
            { try $0.pack(extra: "More.txt") }, { try $0.pack(extra: "._hidden") },
            { try Data("no archive".utf8).write(to: $0.catapult.appending(path: "Contents/Resources/Freeport.zip")) },
            { try files.removeItem(at: $0.catapult.appending(path: "Contents/Resources/Freeport.zip")) },
        ]
        for (i, pack) in pack.enumerated() {
            try await on(FakeMac()) { mac in
                try pack(mac)
                #expect(await !mac.handOver(), "case \(i)")
                #expect(mac.names == ["Catapult.app"] && mac.isClean && mac.left.login == .on && mac.left.key == nil && mac.opened == 0, "case \(i)")
            }
        }
    }

    @Test func staysCatapultWhereNothingCanBeWritten() async throws {
        try await on(FakeMac()) { mac in
            chmod(mac.applications.path, 0o500)
            defer { chmod(mac.applications.path, 0o700) }
            #expect(await !mac.handOver())
            #expect(mac.names == ["Catapult.app"] && mac.left.login == .on && mac.isClean)
        }
    }

    @Test func clearsOnlyItsOwnDrafts() {
        #expect(Handover.isDraft(".Freeport-\(UUID().uuidString).app"))
        for name in ["Freeport.app", ".Freeport-.app", ".Freeport-mine.app", "Freeport-\(UUID().uuidString).app", ".Freeport-\(UUID().uuidString)"] {
            #expect(!Handover.isDraft(name), "\(name)")
        }
    }

    /// What Freeport reads is what Catapult has left.
    @Test func freeportContinuesWhereCatapultStopped() async throws {
        try await on(FakeMac()) { mac in
            mac.left.settings.merge(["autoUpdate": false, "mac": "this", "tookOver": true]) { $1 }
            #expect(await mac.handOver())
            let settings = Memory(), nowhere = mac.root.appending(path: "nowhere")
            let former = FormerName(settings: settings, places: [.init(identifier: "c", settings: mac.left.settings, folder: nowhere)], folder: nowhere)
            former.takeSettings()
            var steps: [AutoLaunch.Start] = []
            AutoLaunch.atStart(settings, former: former, isOnReadOnlyVolume: false) { steps.append($0) }
            #expect(steps == [.turnOn] && settings.values["autoUpdate"] as? Bool == false && settings.values["mac"] as? String == "this")
            #expect(settings.values["leftKey"] == nil && settings.values["autoLaunch"] == nil)
        }
    }
}
