import Foundation
import Testing
@testable import FreeportCore

private final class FakeLogin: LoginItem {
    enum Refusal: Error { case no }
    var state: LoginItemState, whenTurnedOn: LoginItemState, refuses: Bool, calls: [String] = []
    init(_ state: LoginItemState, whenTurnedOn: LoginItemState = .on, refuses: Bool = false) { (self.state, self.whenTurnedOn, self.refuses) = (state, whenTurnedOn, refuses) }
    func turnOn() throws { calls.append("on"); try turn(whenTurnedOn) }
    func turnOff() throws { calls.append("off"); try turn(.off) }
    private func turn(_ new: LoginItemState) throws {
        if !refuses { state = new }
        if refuses || new == .needsApproval { throw Refusal.no }
    }
}

@Suite struct AutoLaunchTests {
    private func former(_ settings: Memory, _ old: [String: Any]) -> FormerName {
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "catapult-nowhere")
        return FormerName(settings: settings, places: [.init(identifier: "old", settings: old, folder: nowhere)], folder: nowhere)
    }

    /// What is done at a start.
    private func atStart(_ settings: Memory, _ old: [String: Any], isOnReadOnlyVolume: Bool = false) -> AutoLaunch.Start? {
        var steps: [AutoLaunch.Start] = []
        AutoLaunch.atStart(settings, former: former(settings, old), isOnReadOnlyVolume: isOnReadOnlyVolume) { steps.append($0) }
        return steps.count == 1 ? steps[0] : nil
    }

    @Test func turnsOnOnlyAtTheFirstStart() {
        let settings = Memory()
        #expect(atStart(settings, [:]) == .turnOn)
        // After a restart or an update the user decides.
        for _ in 0..<2 { #expect(atStart(settings, [:]) == .leave) }
    }

    @Test(arguments: [(true, .turnOn), (false, .leave), (nil, .leaveAndTell)] as [(Bool?, AutoLaunch.Start)])
    func keepsTheFormerChoice(wasOn: Bool?, start: AutoLaunch.Start) {
        let settings = Memory()
        var old: [String: Any] = ["started": true]
        if let wasOn { old["autoLaunch"] = wasOn }
        #expect(atStart(settings, old) == start)
        #expect(atStart(settings, old) == .leave)
    }

    /// Cut off while it is being turned on.
    @Test func isStillTheFirstStartUntilItIsDone() {
        let settings = Memory()
        AutoLaunch.atStart(settings, former: former(settings, ["autoLaunch": true]), isOnReadOnlyVolume: false) { #expect($0 == .turnOn && settings.values.isEmpty) }
        #expect(settings.values["started"] as? Bool == true)
        // Decided anew by the user, so there is nothing left to restore.
        settings.values["autoLaunch"] = true
        AutoLaunch.remember(false, in: settings, isOnReadOnlyVolume: false)
        #expect(settings.values["autoLaunch"] == nil)
    }

    /// Opened from the disk image first, and from Applications later.
    @Test func waitsUntilItIsInApplications() {
        let settings = Memory()
        for _ in 0..<2 { #expect(atStart(settings, [:], isOnReadOnlyVolume: true) == .leave && settings.values.isEmpty) }
        #expect(atStart(settings, [:]) == .turnOn)
        // What the user has decided since stays, also if the image is opened again.
        for isReadOnly in [true, false] { #expect(atStart(settings, [:], isOnReadOnlyVolume: isReadOnly) == .leave) }
    }

    @Test(arguments: [[:], ["autoLaunch": false], ["autoUpdate": true]])
    func turnedOnInTheImageIsTurnedOnAgain(old: [String: Bool]) {
        for wasStarted in [false, true] {
            let settings = Memory()
            func start(isOnReadOnlyVolume: Bool) -> AutoLaunch.Start? {
                atStart(settings, old, isOnReadOnlyVolume: isOnReadOnlyVolume)
            }
            if wasStarted { _ = start(isOnReadOnlyVolume: false) }
            AutoLaunch.remember(true, in: settings, isOnReadOnlyVolume: true)
            #expect(start(isOnReadOnlyVolume: true) == .leave)
            #expect(start(isOnReadOnlyVolume: false) == .turnOn, "The image may be gone at login")
            #expect(start(isOnReadOnlyVolume: false) == .leave)
            // Turned off in the image, also after it was turned on there.
            AutoLaunch.remember(true, in: settings, isOnReadOnlyVolume: true)
            AutoLaunch.remember(false, in: settings, isOnReadOnlyVolume: true)
            #expect(start(isOnReadOnlyVolume: true) == .leave && start(isOnReadOnlyVolume: false) == .leave, "Turned off stays off")
        }
        // In an ordinary place the login item itself says it all.
        let settings = Memory()
        for isOn in [true, false] { AutoLaunch.remember(isOn, in: settings, isOnReadOnlyVolume: false) }
        #expect(settings.values.isEmpty)
    }

    @Test func replacesALoginItemThatIsAlreadyThere() {
        let item = FakeLogin(.on)
        #expect(AutoLaunch.set(true, item) == nil && item.calls == ["off", "on"] && item.state == .on)
        let stuck = FakeLogin(.on, refuses: true)
        #expect(AutoLaunch.set(true, stuck) == "Could not change Auto-launch." && stuck.calls == ["off"], "It may still lead to the image")
    }

    /// A real image: macOS does not call its own system volume read-only.
    @Test func knowsAReadOnlyVolume() throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appending(path: "catapult-place-" + UUID().uuidString)
        let content = folder.appending(path: "content"), place = folder.appending(path: "place"), image = folder.appending(path: "test.dmg")
        defer { try? files.removeItem(at: folder) }
        for name in ["content/Some.app", "place"] { try files.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        try run("/usr/bin/hdiutil", "create", "-quiet", "-srcfolder", content.path, "-volname", "FreeportTest", "-format", "UDZO", image.path)
        try run("/usr/bin/hdiutil", "attach", "-quiet", image.path, "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", place.path)
        defer { try? run("/usr/bin/hdiutil", "detach", "-quiet", place.path, "-force") }
        #expect(AutoLaunch.isOnReadOnlyVolume(place.appending(path: "Some.app")))
        // A folder that may not be written to is something else.
        let closed = folder.appending(path: "closed")
        try files.createDirectory(at: closed, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        #expect(!AutoLaunch.isOnReadOnlyVolume(closed.appending(path: "Some.app")) && !AutoLaunch.isOnReadOnlyVolume(folder))
    }

    @Test func saysWhatMacOSRefuses() {
        let allow = "Allow Freeport in System Settings → General → Login Items.", failed = "Could not change Auto-launch."
        #expect(AutoLaunch.set(true, FakeLogin(.off)) == nil)
        #expect(AutoLaunch.set(false, FakeLogin(.on)) == nil)
        #expect(AutoLaunch.set(true, FakeLogin(.off, whenTurnedOn: .needsApproval)) == allow)
        #expect(AutoLaunch.set(true, FakeLogin(.needsApproval, refuses: true)) == allow)
        #expect(AutoLaunch.set(true, FakeLogin(.off, refuses: true)) == failed)
        #expect(AutoLaunch.set(false, FakeLogin(.on, refuses: true)) == failed)
        for item in [FakeLogin(.off), FakeLogin(.needsApproval)] {
            #expect(AutoLaunch.set(false, item) == nil && item.calls.isEmpty, "There is nothing to change.")
        }
    }
}

@Suite struct ChoicesTests {
    private struct Keys: Codable, Equatable { let code: Int; var key = "S" }
    private let home = URL.homeDirectory.appending(path: "Freeport").path

    @Test func startsWithTheStandardOnes() {
        let choices = Choices(Memory())
        #expect(choices.autoUpdate && choices.folder.path == home)
        #expect(choices.shortcut(standard: Keys(code: 1)) == Keys(code: 1))
    }

    @Test func keepsWhatWasChosen() {
        let settings = Memory()
        Choices(settings).autoUpdate = false
        Choices(settings).folder = URL(filePath: "/Volumes/Files")
        Choices(settings).setShortcut(Keys(code: 7))
        let choices = Choices(settings)
        #expect(!choices.autoUpdate && choices.folder.path == "/Volumes/Files" && choices.shortcut(standard: Keys(code: 1)) == Keys(code: 7))
        choices.setShortcut(nil as Keys?)
        #expect(choices.shortcut(standard: Keys(code: 1)) == nil, "Turned off")
    }

    @Test func closesTheStandardFolderOnce() throws {
        let files = FileManager.default, settings = Memory()
        let folder = files.temporaryDirectory.appending(path: "catapult-folder-" + UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        func mode() throws -> Int? { try files.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int }
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        ReceivedFolder.closeOnce(settings, folder: folder)
        #expect(try mode() == 0o700)
        // Opened again on purpose.
        chmod(folder.path, 0o755)
        ReceivedFolder.closeOnce(settings, folder: folder)
        try ReceivedFolder.make(folder)
        #expect(try mode() == 0o755)
    }

    /// Who used the app under its former name still has the folder of that time.
    @Test func theFormerFolderStays() {
        #expect(ReceivedFolder.former == URL.homeDirectory.appending(path: "Catapult") && ReceivedFolder.standard.lastPathComponent == "Freeport")
    }

    /// One damaged setting costs only itself.
    @Test func readsAroundDamage() {
        let settings = Memory()
        for damaged in [Data("{".utf8), "text", 7, [1], ""] as [Any] {
            for key in ["autoUpdate", "folder", "shortcut"] {
                settings.values = ["autoUpdate": false, "folder": "/x", "shortcut": Data(#"{"code":7,"key":"S"}"#.utf8)]
                settings.values[key] = damaged
                let choices = Choices(settings), shortcut = choices.shortcut(standard: Keys(code: 1))
                if key == "folder" { #expect(choices.folder.path == home) }
                if key == "shortcut" { #expect(shortcut == Keys(code: 1)) }
                if key != "autoUpdate" { #expect(!choices.autoUpdate) }
                if key != "folder" { #expect(choices.folder.path == "/x") }
                if key != "shortcut" { #expect(shortcut == Keys(code: 7)) }
            }
        }
    }

    @Test func showsTheFolderAsPeopleReadIt() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        #expect(ReceivedFolder.shown(home.appending(path: "Freeport"), home: home) == "~/Freeport")
        #expect(ReceivedFolder.shown(home.appending(path: "Catapult"), home: home) == "~/Catapult")
        #expect(ReceivedFolder.shown(URL(filePath: "/Users/someone/Desktop/In box/"), home: home) == "~/Desktop/In box")
        #expect(ReceivedFolder.shown(home, home: home) == "~")
        #expect(ReceivedFolder.shown(URL(filePath: "/Users/someone2/Freeport"), home: home) == "/Users/someone2/Freeport")
        #expect(ReceivedFolder.shown(URL(filePath: "/Volumes/Disk/Freeport"), home: home) == "/Volumes/Disk/Freeport")
        #expect(ReceivedFolder.shown(ReceivedFolder.standard) == "~/Freeport")
    }
}
