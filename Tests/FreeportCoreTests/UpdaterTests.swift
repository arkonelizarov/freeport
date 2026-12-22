import Foundation
import Testing
@testable import FreeportCore

/// GitHub, without the network. It knows each address only with the right method.
private final class FakeGitHub: URLProtocol {
    struct Answer {
        var status = 200, headers: [String: String] = [:], data = Data()
        var problem: URLError.Code?

        static func zip(_ data: Data, size: Int? = nil) -> Answer { Answer(headers: ["Content-Length": "\(size ?? data.count)"], data: data) }
        static func redirect(_ location: String) -> Answer { Answer(status: 302, headers: ["Location": location]) }
        static func release(_ version: String) -> Answer { redirect("https://github.com/example/example/releases/tag/v" + version) }
    }
    static let latest = "HEAD https://github.com/example/example/releases/latest"
    static func zip(_ version: String = "0.2.0") -> String { "GET https://github.com/example/example/releases/download/v\(version)/Freeport.zip" }
    nonisolated(unsafe) static var answers: [String: Answer] = [:]
    nonisolated(unsafe) static var asked: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, question = "\(request.httpMethod ?? "") \(url.absoluteString)"
        Self.asked.append(question)
        let answer = Self.answers[question] ?? Answer(problem: .notConnectedToInternet)
        if answer.problem == nil || !answer.data.isEmpty {
            let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
            if answer.status == 302, let to = answer.headers["Location"].flatMap({ URL(string: $0) }) {
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: response)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: answer.data)
        }
        if let problem = answer.problem { client?.urlProtocol(self, didFailWithError: URLError(problem)) } else { client?.urlProtocolDidFinishLoading(self) }
    }
}

private var files: FileManager { .default }

/// Gives a folder in the archive the permissions 0300.
private func lock(_ name: String, in zip: Data) throws -> Data {
    var bytes = [UInt8](zip), count = 0
    let name = Array(name.utf8)
    // The list at the end of a zip has the permissions 38 bytes into each entry, and the name after 46.
    for start in bytes.indices.dropLast(46 + name.count) where bytes[start..<start + 4] == [0x50, 0x4B, 1, 2] && Array(bytes[start + 46..<start + 46 + name.count]) == name
        && Int(bytes[start + 28]) == name.count {
        (bytes[start + 40], bytes[start + 41]) = (0o300, 0x40)
        count += 1
    }
    #expect(count == 1)
    return Data(bytes)
}

/// Whatever goes wrong with an update, the installed copy stays. The apps here are made up: they have another identifier
/// and are signed by nobody, which is all that the real requirement would not accept.
@Suite(.serialized, .timeLimit(.minutes(2))) @MainActor final class UpdaterTests {
    private let folder: URL, installed: URL
    private static let accepted = "identifier \"com.example.catapult\""
    private var opened: [URL] = [], quits = 0, isEnabled = true, isUnused = true
    private var leftAtQuit: [String]?

    init() throws {
        folder = files.temporaryDirectory.appending(path: "catapult-updater-" + UUID().uuidString)
        installed = folder.appending(path: "Applications/Freeport.app")
        try files.createDirectory(at: folder.appending(path: "downloads"), withIntermediateDirectories: true)
        try makeApp(installed, version: "0.1.0", build: "1")
    }
    deinit {
        // macOS remembers an app that was put in place of another one. If it knows none here, this fails, which is fine.
        let forget = Process()
        forget.executableURL = URL(filePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        forget.arguments = ["-u", installed.path]
        (forget.standardOutput, forget.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        if (try? forget.run()) != nil { try? end(of: forget, "lsregister", seconds: 10) }
        try? files.removeItem(at: folder)
    }

    private func downloads() throws -> [String] {
        try files.contentsOfDirectory(atPath: folder.appending(path: "downloads").path)
    }

    private func makeApp(_ app: URL, version: String, build: String? = "2", identifier: String = "com.example.catapult") throws {
        try? files.removeItem(at: app)
        let contents = app.appending(path: "Contents")
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.copyItem(at: URL(filePath: "/usr/bin/true"), to: contents.appending(path: "MacOS/Example"))
        var info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "Example", "CFBundlePackageType": "APPL"]
        info["CFBundleVersion"] = build
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try run("/usr/bin/codesign", "--force", "--sign", "-", app.path)
    }

    /// `change` gets the app before it is packed.
    private func makeZip(version: String = "0.2.0", build: String? = "2", identifier: String = "com.example.catapult", hidden: String? = nil, change: (URL) throws -> Void = { _ in }) throws -> Data {
        let source = folder.appending(path: "new"), zip = folder.appending(path: "new.zip")
        try? files.removeItem(at: source)
        let app = source.appending(path: "Freeport.app")
        try makeApp(app, version: version, build: build, identifier: identifier)
        try change(app)
        try run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", source.path, zip.path)
        if let hidden {
            try Data("x".utf8).write(to: source.appending(path: hidden))
            try run("/usr/bin/zip", "-q", zip.path, hidden, in: source)
        }
        return try Data(contentsOf: zip)
    }

    /// A release with this archive.
    private func release(_ zip: Data, version: String = "0.2.0") -> [String: FakeGitHub.Answer] {
        [FakeGitHub.latest: .release(version), FakeGitHub.zip(version): .zip(zip)]
    }

    private func updater(team: String = "ABCDE12345", requirement: String = accepted, reopen: ((URL) throws -> Void)? = nil) -> Updater {
        let network = Updater.network
        network.protocolClasses = [FakeGitHub.self]
        let updater = Updater(name: "Freeport", repository: "example/example", team: team, current: Version("0.1.0")!, build: 1, installed: installed, temporary: folder.appending(path: "downloads"), requirement: requirement,
                              network: network, reopen: reopen ?? { [unowned self] in opened.append($0) }, quit: { [unowned self] in
                                  quits += 1
                                  leftAtQuit = try? downloads()
                              })
        updater.allow(isEnabled: { [unowned self] in isEnabled }, canRestart: { [unowned self] in isUnused })
        return updater
    }

    private func notes(_ updater: Updater) async -> [String] {
        var notes: [String] = []
        updater.onNote = { if let note = $0 { notes.append(note) } }
        await updater.check()
        return notes
    }

    /// The installed copy is whole, nothing was opened or ended, and nothing is left behind.
    private func expectUntouched(_ comment: Comment) throws {
        #expect(Release.version(of: installed) == Version("0.1.0"), comment)
        try run("/usr/bin/codesign", "--verify", "--strict", installed.path)
        #expect(try files.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path) == ["Freeport.app"], comment)
        #expect(opened.isEmpty && quits == 0, comment)
        #expect(try downloads().isEmpty, comment)
    }

    @Test func installsANewerRelease() async throws {
        let zip = try makeZip()
        FakeGitHub.answers = release(zip)
        #expect(await notes(updater()) == ["Checking…", "Updating to 0.2.0…"])
        #expect(Release.version(of: installed) == Version("0.2.0"))
        try run("/usr/bin/codesign", "--verify", "--strict", installed.path)
        #expect(opened == [installed] && quits == 1)
        #expect(try files.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path) == ["Freeport.app"])
        #expect(leftAtQuit == [], "Quitting skips the usual cleanup, and the archive must go too.")
    }

    /// As GitHub does it: the download comes from another server.
    @Test func followsTheDownloadToAnotherServer() async throws {
        let zip = try makeZip(), elsewhere = "https://example.com/Freeport.zip"
        FakeGitHub.asked = []
        FakeGitHub.answers = [FakeGitHub.latest: .release("0.2.0"), FakeGitHub.zip(): .redirect(elsewhere), "GET " + elsewhere: .zip(zip)]
        #expect(await notes(updater()) == ["Checking…", "Updating to 0.2.0…"])
        #expect(Release.version(of: installed) == Version("0.2.0"))
        #expect(FakeGitHub.asked == [FakeGitHub.latest, FakeGitHub.zip(), "GET " + elsewhere])
    }

    @Test func loadsOnlyWhatIsNewer() async throws {
        for version in ["0.1.0", "0.0.9"] {
            let zip = try makeZip(version: version)
            FakeGitHub.answers = release(zip, version: version)
            #expect(await notes(updater()) == ["Checking…", "Up to date · 0.1.0 (1)"])
            try expectUntouched("\(version)")
        }
    }

    /// Someone put a newer build in place by hand: the release has a larger version but no larger build number.
    @Test func needsALargerBuildNumberThanTheCopyOnTheDisk() async throws {
        try makeApp(installed, version: "0.1.0", build: "5")
        FakeGitHub.answers = release(try makeZip(build: "3"))
        #expect(await notes(updater()) == ["Checking…", "Updating to 0.2.0…", "Could not update"])
        #expect(Release.build(of: installed) == 5)
        FakeGitHub.answers = release(try makeZip(build: "6"))
        #expect(await notes(updater()) == ["Checking…", "Updating to 0.2.0…"])
        #expect(Release.version(of: installed) == Version("0.2.0") && Release.build(of: installed) == 6)
    }

    @Test func readsOnlyPlainBuildNumbers() {
        #expect(Release.build("12") == 12 && Release.build("1") == 1)
        for text in ["", "0", "-1", "1.0", " 12", "12a", "١٢", "99999999999"] { #expect(Release.build(text) == nil, "\(text)") }
    }

    /// Someone put a newer copy in place by hand while the old one runs on.
    @Test func looksAtTheCopyOnTheDisk() async throws {
        try makeApp(installed, version: "0.2.0")
        FakeGitHub.asked = []
        FakeGitHub.answers = [FakeGitHub.latest: .release("0.2.0")]
        #expect(await notes(updater()) == ["Checking…", "Up to date · 0.2.0 (2)"])
        #expect(FakeGitHub.asked == [FakeGitHub.latest])
    }

    @Test func aBadDownloadIsNotInstalled() async throws {
        let zip = try makeZip()
        func other(_ zip: Data) -> [String: FakeGitHub.Answer] { release(zip) }
        func latest(_ answer: FakeGitHub.Answer) -> [String: FakeGitHub.Answer] { release(zip).merging([FakeGitHub.latest: answer]) { $1 } }
        func answer(_ answer: FakeGitHub.Answer) -> [String: FakeGitHub.Answer] { release(zip).merging([FakeGitHub.zip(): answer]) { $1 } }
        let address = "https://github.com/example/example/releases/tag/v0.2.0"
        let cases: [(String, [String: FakeGitHub.Answer], isFound: Bool)] = [
            ("offline", [:], false),
            ("too many questions", latest(.init(status: 429)), false),
            ("a page instead of a redirect", latest(.init(headers: ["Location": address])), false),
            ("another kind of redirect", latest(.init(status: 301, headers: ["Location": address])), false),
            ("a redirect to nowhere", latest(.init(status: 302)), false),
            ("another repository", latest(.redirect("https://github.com/example/other/releases/tag/v0.2.0")), false),
            ("no release yet", latest(.redirect("https://github.com/example/example/releases")), false),
            ("offline during the download", [FakeGitHub.latest: .release("0.2.0")], true),
            ("no such file", answer(.init(status: 404, headers: ["Content-Length": "\(zip.count)"], data: zip)), true),
            ("no size", answer(.init(data: zip)), true),
            ("too large", answer(.zip(zip, size: Release.maxSize + 1)), true),
            ("sent on without encryption", answer(.redirect("http://example.com/Freeport.zip")).merging(["GET http://example.com/Freeport.zip": .zip(zip)]) { $1 }, true),
            ("cut off", answer(.init(headers: ["Content-Length": "\(zip.count)"], data: zip.prefix(200), problem: .networkConnectionLost)), true),
            ("too short", answer(.zip(zip.dropLast(), size: zip.count)), true),
            ("longer than promised", answer(.zip(zip + [0], size: zip.count)), true),
            ("not a zip", other(Data("no zip".utf8)), true),
            ("another version inside", other(try makeZip(version: "0.3.0")), true),
            ("an older version inside", other(try makeZip(version: "0.0.9")), true),
            ("another identifier", other(try makeZip(identifier: "com.example.other")), true),
            ("the same build number", other(try makeZip(build: "1")), true),
            ("a smaller build number", other(try makeZip(build: "0")), true),
            ("no build number", other(try makeZip(build: nil)), true),
            ("a build number that is not plain digits", other(try makeZip(build: "2.0")), true),
            ("changed after it was signed", other(try makeZip { try Data("x".utf8).write(to: $0.appending(path: "Contents/more")) }), true),
            ("something next to the app", other(try makeZip { try Data().write(to: $0.deletingLastPathComponent().appending(path: "more")) }), true),
            ("something hidden next to the app", other(try makeZip(hidden: "._more")), true),
            ("a locked folder", other(try lock("Freeport.app/locked/", in: makeZip {
                try files.createDirectory(at: $0.appending(path: "locked"), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: $0.appending(path: "locked/file"))
            })), true),
            ("a link instead of the app", other(try makeZip {
                // It leads to an app that is right in every other way.
                let elsewhere = self.folder.appending(path: "Elsewhere.app")
                try files.moveItem(at: $0, to: elsewhere)
                try files.createSymbolicLink(at: $0, withDestinationURL: elsewhere)
            }), true),
        ]
        for (name, answers, isFound) in cases {
            FakeGitHub.answers = answers
            #expect(await notes(updater()) == ["Checking…"] + (isFound ? ["Updating to 0.2.0…"] : []) + ["Could not update"], "\(name)")
            try expectUntouched("\(name)")
        }
    }

    /// The same download that the other tests install, with the real requirement.
    @Test func needsTheDevelopersSignature() async throws {
        let zip = try makeZip()
        FakeGitHub.answers = release(zip)
        let requirement = Signature.requirement(identifier: "com.example.catapult", team: "ABCDE12345")
        #expect(await notes(updater(requirement: requirement)) == ["Checking…", "Updating to 0.2.0…", "Could not update"])
        try expectUntouched("signed by nobody")
        // Signed by Apple, but not by the team.
        let apple = URL(filePath: "/System/Applications/Calculator.app")
        try Signature.check(apple, requirement: "anchor apple")
        #expect(throws: FreeportError.self) { try Signature.check(apple, requirement: Signature.requirement(identifier: "com.apple.calculator", team: "ABCDE12345")) }
        #expect(throws: FreeportError.self) { try Signature.check(folder.appending(path: "nowhere.app"), requirement: Self.accepted) }
        for part in ["anchor apple generic", "(identifier \"com.example.catapult\")", "subject.OU] = \"ABCDE12345\"", "1.2.840.113635.100.6.2.6] exists", "notarized"] {
            #expect(requirement.components(separatedBy: " and ").contains { $0.hasSuffix(part) }, "\(part)")
        }
    }

    @Test func doesNothingWithoutATeamOrWhenTurnedOff() async throws {
        FakeGitHub.answers = [:]
        #expect(await notes(updater(team: "")).isEmpty)
        isEnabled = false
        #expect(await notes(updater()).isEmpty)
    }

    @Test func turningItOffWhileItWaitsKeepsTheOldCopy() async throws {
        let zip = try makeZip()
        FakeGitHub.answers = release(zip)
        isUnused = false
        let updater = updater()
        updater.allow(isEnabled: { [unowned self] in isEnabled }, canRestart: { [unowned self] in isEnabled = false; return isUnused })
        #expect(await notes(updater) == ["Checking…", "Updating to 0.2.0…"])
        try expectUntouched("turned off")
    }

    @Test func saysWhenItCannotReplaceItself() async throws {
        let applications = installed.deletingLastPathComponent().path
        chmod(applications, 0o555)
        defer { chmod(applications, 0o755) }
        FakeGitHub.answers = release(Data(count: 10))
        #expect(await notes(updater()) == ["Checking…", "Move Freeport to Applications to update"])
        try expectUntouched("read-only")
    }

    /// The folder can no longer be written to when the swap begins.
    @Test func aFailedSwapKeepsTheOldCopy() async throws {
        let zip = try makeZip(), applications = installed.deletingLastPathComponent().path
        FakeGitHub.answers = release(zip)
        let updater = updater()
        updater.allow(isEnabled: { true }, canRestart: { chmod(applications, 0o555); return true })
        defer { chmod(applications, 0o755) }
        #expect(await notes(updater) == ["Checking…", "Updating to 0.2.0…", "Could not update"])
        try expectUntouched("failed swap")
    }

    /// The new copy is in place, and the one that runs goes on until it is opened again.
    @Test func doesNotQuitIfTheNewCopyCannotBeOpened() async throws {
        let zip = try makeZip()
        FakeGitHub.answers = release(zip)
        #expect(await notes(updater(reopen: { _ in throw FreeportError.file("No shell") })) == ["Checking…", "Updating to 0.2.0…", "Could not update"])
        #expect(quits == 0)
        try run("/usr/bin/codesign", "--verify", "--strict", installed.path)
        #expect(try downloads().isEmpty)
    }
}

@Suite(.serialized, .timeLimit(.minutes(2))) final class UnpackTests {
    private let folder = files.temporaryDirectory.appending(path: "catapult-unpack-" + UUID().uuidString)
    init() throws { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? files.removeItem(at: folder) }

    private func makeZip(_ content: Data) throws -> URL {
        let source = folder.appending(path: "Some.app"), zip = folder.appending(path: "Some.zip")
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        try content.write(to: source.appending(path: "big"))
        try run("/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", source.path, zip.path)
        return zip
    }

    @Test func staysWithinItsLimits() async throws {
        let zip = try makeZip(Data(count: 3_000_000))
        // The archive itself is tiny: only its contents are large.
        #expect(try Data(contentsOf: zip).count < 100_000)
        try await Unpack.zip(zip, to: folder.appending(path: "good"), maxSize: 3_000_000)
        #expect(files.fileExists(atPath: folder.appending(path: "good/Some.app/big").path))
        await #expect(throws: Unpack.Failure.tooLarge) { try await Unpack.zip(zip, to: folder.appending(path: "large"), maxSize: 2_999_999) }
    }

    /// Nobody ever writes to this pipe, so every try has to be stopped. Waiting for the stopped tool once hung now and then.
    @Test func comesBackAfterStopping() async throws {
        let pipe = folder.appending(path: "Never.zip"), folder = folder
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let (stopped, output) = AsyncStream<Bool>.makeStream()
        // One thread stays free, so that the test can end even if all others hang.
        let lanes = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1)), tries = 200 / lanes
        for lane in 0..<lanes {
            Task.detached {
                for number in 0..<tries {
                    do { try await Unpack.zip(pipe, to: folder.appending(path: "\(lane)-\(number)"), maxSize: 1000, timeout: .milliseconds(1)) } catch {
                        output.yield(error as? Unpack.Failure == .tooSlow)
                    }
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { output.finish() }
        var count = 0
        for await isRight in stopped {
            #expect(isRight)
            count += 1
            if count == lanes * tries { break }
        }
        #expect(count == lanes * tries)
    }

    @Test func writesNothingOutsideItsFolder() async throws {
        let inner = folder.appending(path: "a/b")
        try files.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "a/outside"))
        let zip = folder.appending(path: "out.zip")
        try run("/usr/bin/zip", "-q", zip.path, "../outside", in: inner)
        #expect(try Data(contentsOf: zip).range(of: Data("../outside".utf8)) != nil)
        // Refused or put inside: either is fine.
        try? await Unpack.zip(zip, to: folder.appending(path: "in"), maxSize: 1000)
        #expect(!files.fileExists(atPath: folder.appending(path: "outside").path))
    }

    @Test func countsHiddenDataAndIgnoresRulesOfTheArchive() async throws {
        let inner = folder.appending(path: "inner"), file = inner.appending(path: "file"), zip = folder.appending(path: "hidden.zip"), out = folder.appending(path: "out")
        defer {
            try? run("/bin/chmod", "-R", "-N", folder.path)
            Unpack.remove(folder)
        }
        try files.createDirectory(at: inner.appending(path: "kept"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        try Data("x".utf8).write(to: inner.appending(path: "kept/file"))
        try Data(count: 3_000_000).write(to: file.appending(path: "..namedfork/rsrc"))
        try run("/bin/chmod", "+a", "everyone deny delete,delete_child,writesecurity", inner.appending(path: "kept").path)
        try run("/usr/bin/ditto", "-c", "-k", "--rsrc", "--acl", "--sequesterRsrc", inner.path, zip.path)
        await #expect(throws: Unpack.Failure.tooLarge) { try await Unpack.zip(zip, to: out, maxSize: 1_000_000) }
        Unpack.remove(out)
        #expect(!files.fileExists(atPath: out.path))
        // Without the limit in the way, the rules must not survive either.
        try await Unpack.zip(zip, to: out, maxSize: 10_000_000)
        #expect(files.fileExists(atPath: out.appending(path: "kept/file").path))
        Unpack.remove(out)
        #expect(!files.fileExists(atPath: out.path))
    }

    /// `FileManager` does not tell about files with such names.
    @Test func countsAndRemovesWhatMacOSDoesNotShow() async throws {
        defer { Unpack.remove(folder) }
        let inner = folder.appending(path: "inner"), out = folder.appending(path: "out")
        try files.createDirectory(at: inner.appending(path: "._locked"), withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: inner.appending(path: "._large"))
        try Data("x".utf8).write(to: inner.appending(path: "._locked/file"))
        let large = folder.appending(path: "large.zip"), locked = folder.appending(path: "locked.zip")
        try run("/usr/bin/zip", "-q", large.path, "._large", in: inner)
        await #expect(throws: Unpack.Failure.tooLarge) { try await Unpack.zip(large, to: out, maxSize: 1_000_000) }
        try await Unpack.zip(large, to: out, maxSize: 3_000_000)
        try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: inner.appending(path: "._locked").path)
        try run("/usr/bin/zip", "-q", locked.path, "._locked", "._locked/file", in: inner)
        await #expect(throws: Unpack.Failure.damaged) { try await Unpack.zip(locked, to: out, maxSize: 3_000_000) }
        Unpack.remove(out)
        #expect(!files.fileExists(atPath: out.path))
    }

    @Test func refusesAndRemovesALockedFolder() async throws {
        let locked = folder.appending(path: "Some.app/locked"), zip = folder.appending(path: "locked.zip"), out = folder.appending(path: "out")
        try files.createDirectory(at: locked, withIntermediateDirectories: true)
        try lock("Some.app/locked/", in: Data(contentsOf: makeZip(Data("x".utf8)))).write(to: zip)
        await #expect(throws: Unpack.Failure.damaged) { try await Unpack.zip(zip, to: out, maxSize: 1_000_000) }
        let unpacked = try files.attributesOfItem(atPath: out.appending(path: "Some.app/locked").path)
        #expect(unpacked[.posixPermissions] as? Int == 0o300, "The test zip must be a right one.")
        Unpack.remove(out)
        #expect(!files.fileExists(atPath: out.path))
    }

    /// It could lead to another app on this Mac.
    @Test func aLinkIsNotTheApp() throws {
        #expect(Unpack.app(named: "Some.app", in: folder) == nil)
        try files.createSymbolicLink(at: folder.appending(path: "Some.app"), withDestinationURL: URL(filePath: "/System/Applications/Calculator.app"))
        #expect(Unpack.app(named: "Some.app", in: folder) == nil)
        try files.createDirectory(at: folder.appending(path: "Other.app"), withIntermediateDirectories: true)
        #expect(Unpack.app(named: "Other.app", in: folder) != nil)
    }

    @Test func randomArchives() async throws {
        var dice = Dice()
        let good = try Data(contentsOf: makeZip(dice.bytes(5000))), zip = folder.appending(path: "random.zip")
        let before = try files.contentsOfDirectory(atPath: folder.path).count + 1
        for number in 0..<40 {
            let out = folder.appending(path: "random")
            try dice.damage(good).write(to: zip)
            do { try await Unpack.zip(zip, to: out, maxSize: 10_000, timeout: .seconds(20)) } catch {
                let failure = error as? Unpack.Failure
                #expect(failure != nil && failure != .tooSlow, "\(number), seed \(dice.seed)")
            }
            try? files.removeItem(at: out)
            #expect(try files.contentsOfDirectory(atPath: folder.path).count == before, "\(number), seed \(dice.seed)")
        }
    }
}
