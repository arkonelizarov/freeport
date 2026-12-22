import Foundation
import Testing
@testable import FreeportCore

/// Settings in memory.
final class Memory: Settings {
    var values: [String: Any] = [:]
    var isStuck = false
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { if !isStuck { values[key] = value } }
}

@Suite final class FormerNameTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "catapult-former-" + UUID().uuidString)
    private let settings = Memory(), list = Data("[]".utf8)
    private var folder: URL { root.appending(path: "new") }
    private var formerFolder: URL { root.appending(path: "old") }
    private let old: [String: Any] = ["autoUpdate": false, "folder": "/x", "shortcut": Data(), "autoLaunch": false, "leftLogin": true, "started": true]

    deinit { try? FileManager.default.removeItem(at: root) }

    private func former(_ old: [String: Any], receivedFiles: URL? = nil) -> FormerName {
        FormerName(settings: settings, places: [.init(identifier: "old", settings: old, folder: formerFolder)], folder: folder, receivedFiles: receivedFiles)
    }
    private func leaveList() throws {
        try FileManager.default.createDirectory(at: formerFolder, withIntermediateDirectories: true)
        try list.write(to: formerFolder.appending(path: "paired.json"))
    }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func takesEverythingOverOnce() throws {
        try leaveList()
        let name = former(old)
        #expect(name.isDue && name.autoLaunch == false)
        name.takeSettings()
        try name.takeList()
        // Both are there until everything new has been read.
        #expect(exists(formerFolder))
        #expect(try Data(contentsOf: folder.appending(path: "paired.json")) == list)
        var removals = 0
        name.finish { removals += 1 }
        name.finish { removals += 1 }
        #expect(removals == 1 && !name.isDue && !exists(formerFolder))
        #expect(settings.values["autoUpdate"] as? Bool == false && settings.values["folder"] as? String == "/x" && settings.values["shortcut"] as? Data == Data())
        // The app decides about these itself.
        #expect(settings.values["autoLaunch"] == nil && settings.values["leftLogin"] == nil && settings.values["started"] == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "paired.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aNewMacHasNothingToTakeOver() throws {
        let name = former([:])
        name.takeSettings()
        try name.takeList()
        name.finish { Issue.record("There is nothing to remove.") }
        #expect(!name.isDue && settings.values.isEmpty && !exists(folder))
    }

    /// Cut off after the first steps, and used in the meantime.
    @Test func keepsWhatWasChosenSince() throws {
        try leaveList()
        former(old).takeSettings()
        try former(old).takeList()
        settings.values["autoUpdate"] = true
        let newer = Data("[1]".utf8)
        try newer.write(to: folder.appending(path: "paired.json"))
        let again = former(old)
        #expect(again.isDue)
        again.takeSettings()
        try again.takeList()
        again.finish {}
        #expect(settings.values["autoUpdate"] as? Bool == true)
        #expect(try Data(contentsOf: folder.appending(path: "paired.json")) == newer)
    }

    @Test func removesNothingThatWasNotTakenOver() throws {
        try leaveList()
        settings.isStuck = true
        let name = former(old)
        name.takeSettings()
        name.finish { Issue.record("The settings are not there yet.") }
        settings.isStuck = false
        name.takeSettings()
        // The list is still missing: its folder cannot be made.
        try Data().write(to: folder)
        #expect(throws: (any Error).self) { try name.takeList() }
        name.finish { Issue.record("The list is not there yet.") }
        #expect(name.isDue && exists(formerFolder.appending(path: "paired.json")))
    }

    @Test func leavesOtherFilesAlone() throws {
        try leaveList()
        let other = formerFolder.appending(path: "paired.json.damaged")
        try Data().write(to: other)
        let name = former([:])
        #expect(name.isDue && name.autoLaunch == nil)
        try name.takeList()
        name.finish {}
        #expect(exists(other) && !exists(formerFolder.appending(path: "paired.json")))
    }

    /// Without "mac" the key would look like one from before 1.0.0, and anyone on the network could have it replaced once.
    @Test func whatBelongsToTheKeyComesAlong() {
        former(["mac": "this", "mayHaveTwin": true, "closedFolder": true]).takeSettings()
        #expect(settings.values["mac"] as? String == "this" && settings.values["mayHaveTwin"] as? Bool == true && settings.values["closedFolder"] as? Bool == true)
        settings.values = [:]
        former(["mac": "this"]).takeSettings()
        #expect(settings.values["mac"] as? String == "this" && settings.values["mayHaveTwin"] == nil)
        #expect(MacKey.step(madeFor: settings.values["mac"] as? String, thisMac: "this") == .keep && !MacKey.replaceAfterMove(settings))
        // Versions before 1.0.0 wrote down neither.
        settings.values = [:]
        former(["autoUpdate": true]).takeSettings()
        #expect(MacKey.step(madeFor: settings.values["mac"] as? String, thisMac: "this") == .mark)
        // Freeport has its own key already, which was made for this Mac.
        settings.values = ["mac": "this"]
        former(["mac": "old", "mayHaveTwin": true]).takeSettings()
        #expect(settings.values["mac"] as? String == "this" && settings.values["mayHaveTwin"] == nil)
    }

    /// A new key removes "mayHaveTwin", and the window removes what it has told. Neither may keep this from ending.
    @Test func endsAlsoWithANewKey() {
        let name = former(["mac": "this", "mayHaveTwin": true, "notice": "Catapult says hello."])
        name.takeSettings()
        #expect(settings.values["notice"] as? String == "Freeport says hello.")
        settings.values["mayHaveTwin"] = nil
        settings.values["notice"] = nil
        name.finish {}
        #expect(!name.isDue)
    }

    @Test func receivedFilesStayWhereTheyWere() {
        let before = URL(filePath: "/Users/me/Catapult")
        former([:], receivedFiles: before).takeSettings()
        #expect(settings.values.isEmpty, "A new Mac gets the new folder")
        former(["started": true], receivedFiles: before).takeSettings()
        #expect(Choices(settings).folder.path == before.path)
        settings.values = [:]
        former(["folder": "/x"], receivedFiles: before).takeSettings()
        #expect(Choices(settings).folder.path == "/x")
    }

    /// Versions were skipped, or the last change of the name was cut off.
    @Test func takesFromSeveralFormerNames() throws {
        let oldest = root.appending(path: "oldest"), files = FileManager.default
        func name(_ newer: [String: Any], _ older: [String: Any]) -> FormerName {
            FormerName(settings: settings, places: [.init(identifier: "newer", settings: newer, folder: formerFolder), .init(identifier: "older", settings: older, folder: oldest)], folder: folder)
        }
        try files.createDirectory(at: oldest, withIntermediateDirectories: true)
        try list.write(to: oldest.appending(path: "paired.json"))
        let skipped = name([:], ["autoUpdate": false, "autoLaunch": true])
        #expect(skipped.isDue && skipped.autoLaunch == true)
        skipped.takeSettings()
        try skipped.takeList()
        #expect(settings.values["autoUpdate"] as? Bool == false && exists(folder.appending(path: "paired.json")))
        // The newest counts.
        settings.values = [:]
        name(["autoUpdate": true], ["autoUpdate": false, "folder": "/x"]).takeSettings()
        #expect(settings.values["autoUpdate"] as? Bool == true && settings.values["folder"] as? String == "/x")
        // It had taken over everything, so what is older is of no use.
        settings.values = [:]
        let done = name(["tookOver": true], ["autoUpdate": false, "autoLaunch": false])
        #expect(done.isDue && done.autoLaunch == nil)
        done.takeSettings()
        #expect(settings.values.isEmpty)
        settings.values = [:]
        skipped.takeSettings()
        skipped.finish {}
        #expect(!exists(oldest) && !skipped.isDue)
    }

    @Test func discardsOnlyTheRealFormerApp() throws {
        enum Refusal: Error { case no }
        let files = FileManager.default, freeport = root.appending(path: "Freeport.app"), catapult = root.appending(path: "Catapult.app")
        var checked = 0, trashed: [URL] = []
        func discard(nextTo app: URL, isOurs: Bool = true, fails: Bool = false) {
            FormerName.discardApp(nextTo: app, check: {
                #expect($0.path == catapult.path)
                checked += 1
                if !isOurs { throw Refusal.no }
            }, trash: {
                if fails { throw Refusal.no }
                trashed.append($0)
            })
        }
        try files.createDirectory(at: freeport, withIntermediateDirectories: true)
        discard(nextTo: freeport)
        try files.createSymbolicLink(at: catapult, withDestinationURL: freeport)
        discard(nextTo: freeport)
        #expect(checked == 0, "Nothing there, or only a link")
        try files.removeItem(at: catapult)
        try files.createDirectory(at: catapult, withIntermediateDirectories: true)
        discard(nextTo: catapult)
        #expect(checked == 0, "Never itself")
        discard(nextTo: freeport, isOurs: false)
        discard(nextTo: freeport, fails: true)
        #expect(checked == 2 && trashed.isEmpty)
        discard(nextTo: freeport)
        #expect(trashed.map(\.path) == [catapult.path])
    }
}
