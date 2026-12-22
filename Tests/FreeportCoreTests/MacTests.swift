import CryptoKit
import Foundation
import Testing
@testable import FreeportCore

/// What `MacKey` decides. Reading and writing the Keychain itself is left out: a test must not touch the user's.
@Suite struct MacKeyTests {
    @Test(arguments: [(nil, "a", .mark), ("a", "a", .keep), ("b", "a", .replace), ("moved", "a", .replace), (nil, nil, .keep), ("a", nil, .keep)]
          as [(String?, String?, MacKey.Step)])
    func aKeyStaysOnItsMac(madeFor: String?, thisMac: String?, step: MacKey.Step) { #expect(MacKey.step(madeFor: madeFor, thisMac: thisMac) == step) }

    @Test func knowsThisMac() throws {
        let mac = try #require(MacKey.thisMac())
        #expect(mac == MacKey.thisMac() && mac.count == 32)
        // What is announced does not give it away, and changes with the key.
        let key = Curve25519.Signing.PrivateKey(), mark = MacKey.mark(of: mac, key: key)
        #expect(mark == MacKey.mark(of: mac, key: key) && mark.count == 16 && !mac.contains(mark))
        #expect(mark != MacKey.mark(of: mac, key: .init()) && mark != MacKey.mark(of: "other", key: key))
    }

    @Test func onlyOneOfTwoGivesWay() {
        #expect(MacKey.givesWay("bb", to: "aa") && !MacKey.givesWay("aa", to: "bb"))
        for other in [nil, "", "a", "aaa", "bb"] as [String?] { #expect(!MacKey.givesWay("bb", to: other)) }
        #expect(!MacKey.givesWay(nil, to: "aa"))
    }

    @Test func nobodyCanMakeItReplaceTheKeyTwice() {
        let settings = Memory()
        settings.values = ["mac": "a"]
        #expect(!MacKey.replaceAfterMove(settings) && settings.values["mac"] as? String == "a", "Made by this version")
        settings.values["mayHaveTwin"] = true
        #expect(MacKey.replaceAfterMove(settings) && !MacKey.replaceAfterMove(settings))
        #expect(MacKey.step(madeFor: settings.values["mac"] as? String, thisMac: "a") == .replace)
    }
}

@Suite(.timeLimit(.minutes(1))) final class CopyTests {
    private var processes: [Process] = []
    deinit { processes.forEach { kill($0.processIdentifier, SIGKILL) } }

    /// Comes back once the process has run `script`, so that it already ignores what it should.
    private func start(_ script: String) throws -> Copy {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script + "; echo ready; while :; do /bin/sleep 0.1; done"]
        process.standardOutput = output
        try process.run()
        processes.append(process)
        #expect(output.fileHandleForReading.readData(ofLength: 5) == Data("ready".utf8))
        return try #require(Copy(pid: process.processIdentifier))
    }

    @Test func theCopyStartedLastStays() {
        let first = Copy(pid: 900, started: 1), second = Copy(pid: 50, started: 2), third = Copy(pid: 60, started: 2)
        #expect(first.toQuit(among: []) == [])
        #expect(first.toQuit(among: [first]) == [], "macOS lists this copy too")
        #expect(second.toQuit(among: [first, second]) == [first])
        #expect(first.toQuit(among: [first, second]) == nil)
        // Whatever they see of each other, in any order, exactly one stays.
        let all = [first, second, third]
        for copies in [all, all.reversed(), [second, third, first]] { #expect(copies.filter { $0.toQuit(among: copies) != nil } == [third]) }
        #expect(third.toQuit(among: all) == [first, second])
    }

    /// One with a former name goes also if it was opened later, and this one never has to go because of it.
    @Test func aFormerNameAlwaysGivesWay() {
        let old = Copy(pid: 1, started: 1), own = Copy(pid: 2, started: 2), late = Copy(pid: 3, started: 3)
        #expect(own.toQuit(among: [own], former: [late]) == [late])
        #expect(own.toQuit(among: [old], former: [late]) == [old, late])
        #expect(own.toQuit(among: [late], former: [old]) == nil)
    }

    @Test func readsWhenAProcessWasStarted() throws {
        let first = try start(":"), second = try start(":")
        #expect(second.toQuit(among: [first, second]) == [first] && first.toQuit(among: [first, second]) == nil)
        #expect(first.isRunning)
        #expect(!Copy(pid: first.pid, started: first.started - 1).isRunning, "Another process with the same number")
        #expect(Copy(pid: 1) == nil, "Not of this person")
    }

    @Test func asksFirstAndForcesOnlyWhatStays() throws {
        let polite = try start(":"), stubborn = try start("trap '' TERM")
        var forced: [Copy] = []
        #expect(Copy.quit([polite, stubborn], patience: .milliseconds(500), ask: { kill($0.pid, SIGTERM) }, force: {
            forced.append($0)
            kill($0.pid, SIGKILL)
        }))
        #expect(forced == [stubborn] && !polite.isRunning && !stubborn.isRunning)
        #expect(Copy.quit([], ask: { _ in Issue.record("Nobody to ask") }, force: { _ in Issue.record("Nobody to force") }))
    }

    @Test func doesNotWaitForever() throws {
        let copy = try start(":"), begin = ContinuousClock.now
        #expect(!Copy.quit([copy], patience: .milliseconds(200), ask: { _ in }, force: { _ in }))
        #expect(.now - begin < .seconds(10))
    }
}

@Suite struct SystemKeysTests {
    @Test func knowsWhatMacOSUses() {
        func key(_ code: Int, _ modifiers: Int, _ isOn: Bool) -> [String: Any] {
            ["kHISymbolicHotKeyCode": code, "kHISymbolicHotKeyModifiers": modifiers, "kHISymbolicHotKeyEnabled": isOn]
        }
        let list = [key(49, 256, true), key(1, 2304, false), [:], ["kHISymbolicHotKeyEnabled": true]]
        #expect(SystemKeys.use(code: 49, modifiers: 256, in: list))
        #expect(!SystemKeys.use(code: 49, modifiers: 512, in: list) && !SystemKeys.use(code: 50, modifiers: 256, in: list))
        #expect(!SystemKeys.use(code: 1, modifiers: 2304, in: list), "Turned off")
        #expect(!SystemKeys.use(code: 0, modifiers: 0, in: list))
    }
}
