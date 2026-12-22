import Foundation
import Testing
@testable import FreeportCore

@Suite(.timeLimit(.minutes(1))) struct ReleaseTests {
    @Test func readsTheNewestRelease() throws {
        let release = try Release(location: "https://github.com/a/b/releases/tag/v0.2.10", repository: "a/b", name: "Freeport")
        #expect(release.version == Version("0.2.10"))
        #expect(release.zip.absoluteString == "https://github.com/a/b/releases/download/v0.2.10/Freeport.zip")
        #expect(try Release.latest(of: "a/b").absoluteString == "https://github.com/a/b/releases/latest")
    }

    @Test(arguments: ["", "https://github.com/a/b/releases", "/a/b/releases/tag/v0.2.0", "http://github.com/a/b/releases/tag/v0.2.0",
                      "https://example.com/a/b/releases/tag/v0.2.0", "https://github.com.example.com/a/b/releases/tag/v0.2.0",
                      "https://github.com@example.com/a/b/releases/tag/v0.2.0", "https://github.com:444/a/b/releases/tag/v0.2.0",
                      "https://github.com/c/b/releases/tag/v0.2.0", "https://github.com/a/c/releases/tag/v0.2.0",
                      "https://github.com/a/b/releases/tag/v0.2.0/", "https://github.com/a/b/releases/tag/v0.2.0/more",
                      "https://github.com/a/b/releases/tag/v0.2.0?x", "https://github.com/a/b/releases/tag/v0.2.0#x",
                      "https://github.com/a/b/releases/tag/v0.2.0 ", "https://github.com/a/b/releases/tag/0.2.0",
                      "https://github.com/a/b/releases/tag/vv0.2.0", "https://github.com/a/b/releases/tag/v", "https://github.com/a/b/releases/tag/vlatest",
                      "https://github.com/a/b/releases/tag/v1.0", "https://github.com/a/b/releases/tag/v1", "https://github.com/a/b/releases/tag/v1.0.0.0", "https://github.com/a/b/releases/tag/v0.02.0", "https://github.com/a/b/releases/tag/v0.+2.0", "https://github.com/a/b/releases/tag/v0.2.0-beta",
                      "https://github.com/a/b/releases/tag/v../../../c"])
    func refusesAnotherAddress(_ location: String) {
        #expect(throws: FreeportError.self) { try Release(location: location, repository: "a/b", name: "Freeport") }
    }

    @Test func needsTheSizeOfTheDownload() throws {
        #expect(try Release.size("1") == 1 && Release.size("\(Release.maxSize)") == Release.maxSize)
        for wrong in [nil, "", "0", "-1", "many", "1.5", "\(Release.maxSize + 1)", "99999999999999999999"] {
            #expect(throws: FreeportError.self) { try Release.size(wrong) }
        }
    }

    @Test func followsOnlyHTTPS() async throws {
        let from = try #require(URL(string: "https://github.com/a")), task = URLSession.shared.dataTask(with: from)
        let answer = try #require(HTTPURLResponse(url: from, statusCode: 302, httpVersion: nil, headerFields: nil))
        func follows(_ to: String, _ redirects: Redirects) async throws -> Bool {
            await redirects.urlSession(.shared, task: task, willPerformHTTPRedirection: answer, newRequest: URLRequest(url: try #require(URL(string: to)))) != nil
        }
        #expect(try await follows("https://example.com/a", Redirects(areFollowed: true)))
        for wrong in ["http://github.com/a", "file:///a", "ftp://github.com/a"] { #expect(try await !follows(wrong, Redirects(areFollowed: true))) }
        #expect(try await !follows("https://github.com/b", Redirects(areFollowed: false)))
    }

    @Test func comparesVersions() throws {
        let current = try #require(Version("0.3.1"))
        for newer in ["0.3.2", "0.3.10", "0.4.0", "1.0.0"] { #expect(current < Version(newer)!) }
        for other in ["0.3.0", "0.2.9", "0.3.1", "0.0.0"] { #expect(!(current < Version(other)!)) }
        for damaged in ["", "v", "0..1", "0.3.", "0.-3", "0.3.1-beta", "1.2.3.4", "1.0", "1", "v1.0.0", "99999999999999999999", " 1"] { #expect(Version(damaged) == nil) }
    }

    @Test func reportsAnAnswerThatBreaksOff() async throws {
        let broken = AsyncThrowingStream<UInt8, any Error> { $0.yield(1); $0.finish(throwing: URLError(.networkConnectionLost)) }
        await #expect(throws: URLError.self) { try await Data(broken, limit: 3) }
    }

    /// Turned off while Freeport is in use: nothing is checked or installed any more.
    @Test @MainActor func turningAutoUpdateOffStopsTheWait() async throws {
        var looks = 0, isEnabled = true
        try await Update.whenUnused(isEnabled: { isEnabled }, canRestart: { looks += 1; if looks == 3 { isEnabled = false }; return false }, pause: .milliseconds(1),
                                    check: { Issue.record("Checked") }, install: { Issue.record("Installed") })
        #expect(looks == 3)
    }

    @Test func stopsReadingAnAnswerThatIsTooLong() async throws {
        let exact = AsyncStream<UInt8> { for byte in 1...3 { $0.yield(UInt8(byte)) }; $0.finish() }
        #expect(try await Data(exact, limit: 3) == Data([1, 2, 3]))
        // Without the limit, this would never end.
        await #expect(throws: FreeportError.self) { try await Data(AsyncStream<UInt8> { 0 }, limit: 3) }
    }

    @Test func readsTheVersionFromTheDiskEveryTime() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "catapult-release-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        #expect(Release.version(of: app) == nil)
        for version in ["0.2.0", "0.1.0"] {
            let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            try info.write(to: app.appending(path: "Contents/Info.plist"))
            #expect(Release.version(of: app) == Version(version))
        }
    }

    /// The second check takes a moment, and a transfer may begin or auto-update be turned off during it.
    @Test @MainActor func looksAgainAfterTheSecondCheck() async throws {
        var isEnabled = true, isUnused = false, checks = 0, installs = 0
        func run(_ during: @escaping @MainActor () -> Void) async throws {
            try await Update.whenUnused(isEnabled: { isEnabled }, canRestart: { defer { isUnused = true }; return isUnused }, pause: .milliseconds(1),
                                        check: { checks += 1; during() }, install: { installs += 1 })
        }
        try await run { if checks == 1 { isUnused = false } }
        #expect(checks == 2 && installs == 1)
        try await run { isEnabled = false }
        #expect(checks == 3 && installs == 1)
        // Nothing is installed if the second check fails.
        isEnabled = true
        await #expect(throws: FreeportError.self) {
            try await Update.whenUnused(isEnabled: { true }, canRestart: { true }, check: { throw FreeportError.badData }, install: { installs += 1 })
        }
        #expect(installs == 1)
    }
}
