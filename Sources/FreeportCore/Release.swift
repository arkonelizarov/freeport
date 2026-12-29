import Foundation

extension Data {
    /// Collects an answer from the network and stops as soon as it is longer than it may be.
    init<Bytes: AsyncSequence>(_ bytes: Bytes, limit: Int) async throws where Bytes.Element == UInt8 {
        self.init()
        for try await byte in bytes {
            guard count < limit else { throw FreeportError.file("The answer is too long.") }
            append(byte)
        }
    }
}

/// The newest release. Taken from GitHub's website, because its API answers only 60 questions an hour for everyone
/// behind the same address.
public struct Release: Equatable, Sendable {
    let version: Version
    let zip: URL
    /// Freeport is about 1 MB, and Catapult, which has it inside, twice that. Anything far larger is neither.
    static let maxSize = 50_000_000

    /// GitHub answers with a redirect to the newest release.
    static func latest(of repository: String) throws -> URL { try url("\(repository)/releases/latest") }

    /// `name` is that of the download, without its ending. Reads the version from where `latest` leads. The address of the download is never taken from an answer.
    init(location: String, repository: String, name: String) throws {
        let start = try Self.url("\(repository)/releases/tag/v").absoluteString
        let text = String(location.dropFirst(start.count))
        guard location.hasPrefix(start), let version = Version(text), version.description == text else {
            throw FreeportError.file("GitHub named no release.")
        }
        self.version = version
        zip = try Self.url("\(repository)/releases/download/v\(text)/\(name).zip")
    }

    /// The exact size of the download, which GitHub says before it begins.
    static func size(_ text: String?) throws -> Int {
        guard let size = text.flatMap({ Int($0) }), (1...maxSize).contains(size) else { throw FreeportError.file("The download has a wrong size.") }
        return size
    }

    private static func url(_ path: String) throws -> URL {
        guard let url = URL(string: "https://github.com/" + path) else { throw FreeportError.file("The address for updates is wrong.") }
        return url
    }

    /// Read from the disk every time. `Bundle` remembers its first answer for a path.
    static func version(of app: URL) -> Version? {
        (info(of: app)?["CFBundleShortVersionString"] as? String).flatMap(Version.init)
    }

    /// The build number, which grows by one with every release and never starts again.
    public static func build(of app: URL) -> Int? {
        (info(of: app)?["CFBundleVersion"] as? String).flatMap(build)
    }

    /// Only plain digits, as the build script writes them.
    public static func build(_ text: String) -> Int? {
        guard !text.isEmpty, text.count < 10, text.allSatisfy({ ("0"..."9").contains($0) }), let number = Int(text), number > 0 else { return nil }
        return number
    }

    private static func info(of app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }
}
