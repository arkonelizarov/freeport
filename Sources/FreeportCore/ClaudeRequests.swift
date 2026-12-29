import Darwin
import Foundation
import notify

/// What Claude asks of the open Freeport. Freeport --mcp writes it into a folder of its own, and only the app does it: the
/// app has the right to use the local network, a process started by Claude may not. See docs/SECURITY-STANDARD.md.
public struct ClaudeRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Before files are copied: whether access is on and the Mac can be reached.
        case check
        case listMacs = "list_macs", listTransfers = "list_transfers", send
    }

    public var version = 1
    public var kind: Kind
    /// Milliseconds since 1970.
    public var created: Int64
    public var mac: String?
    public var limit: Int?

    public init(kind: Kind, mac: String? = nil, limit: Int? = nil, created: Date = .now) {
        self.kind = kind
        self.mac = mac
        self.limit = limit
        self.created = Int64(created.timeIntervalSince1970 * 1000)
    }
}

/// What the app answers. Names and numbers, never where files are.
public struct ClaudeAnswer: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case done, sending, failed, accessOff = "access_off" }
    public struct Mac: Codable, Equatable, Sendable {
        public var name: String
        public var online: Bool
        /// Another paired Mac has the same name, so this name does not say which one.
        public var sameName: Bool?
        public init(name: String, online: Bool, sameName: Bool? = nil) { (self.name, self.online, self.sameName) = (name, online, sameName) }
    }

    public var version = 1
    public var state: State
    /// Milliseconds since 1970. While sending it is renewed every 2 seconds.
    public var updated: Int64
    public var message: String?
    public var macs: [Mac]?
    public var transfers: [TransferRecord]?
    public var more: Bool?
    public var name: String?
    public var files: Int?
    public var bytes: Int64?
    public var sentBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case version, state, updated, message, macs, transfers, more, name, files, bytes
        case sentBytes = "sent_bytes"
    }

    public init(_ state: State, message: String? = nil, at time: Date = .now) {
        self.state = state
        self.message = message
        updated = Int64(time.timeIntervalSince1970 * 1000)
    }

    public var isFinal: Bool { state != .sending }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// The folder Outgoing.noindex in Freeport's data folder. Every request has a folder of its own, and its name says how far
/// it is: <UUID>.part while Freeport --mcp writes it, .ready when it is complete, .taken once the app has it, .cancelled
/// if --mcp gave up first. One rename moves it on, so only one of the two gets it.
public enum ClaudeRequests {
    static let folderName = "Outgoing.noindex"
    /// Say only "look into the folder". Anyone may post them, and they carry nothing.
    public static let requestNote = "co.superdone.freeport.request"
    public static let answerNote = "co.superdone.freeport.answer"
    /// Requests in the folder at once.
    static let maxRequests = 16
    /// A request not taken by then is not done: the files could otherwise go when nobody expects it any more.
    static let maxAge: TimeInterval = 60
    /// An answer stays this long after the last word, for --mcp to read.
    static let answerKept: TimeInterval = 60
    static let maxJSON = 64 << 10

    enum Stage: String { case part, ready, taken, cancelled }

    static func name(_ id: String, _ stage: Stage) -> String { "\(id).\(stage.rawValue)" }

    static func parse(_ name: String) -> (id: String, stage: Stage)? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), id.uuidString == parts[0],
              let stage = Stage(rawValue: String(parts[1])) else { return nil }
        return (id.uuidString, stage)
    }

    /// The folder, if it is ours: a real folder of this user that nobody else may open.
    static func open(in data: URL, create: Bool) -> Descriptor? {
        guard let parent = Descriptor.open(data.path, in: nil, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW), parent.info?.st_uid == getuid() else { return nil }
        func ours() -> Descriptor? {
            guard let folder = Descriptor.open(folderName, in: parent, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW), let info = folder.info,
                  info.st_uid == getuid() else { return nil }
            if info.st_mode & 0o777 != 0o700 {
                guard create, fchmod(folder.fd, 0o700) == 0 else { return nil }
            }
            return folder
        }
        if let folder = ours() { return folder }
        guard create else { return nil }
        // A link goes, but only the link itself: what it leads to is not touched. So does a file. A folder that is not
        // ours stays as it is, and there is no request folder then.
        var info = stat()
        if fstatat(parent.fd, folderName, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT != S_IFDIR, unlinkat(parent.fd, folderName, 0) == 0 else { return nil }
        }
        guard mkdirat(parent.fd, folderName, 0o700) == 0 || errno == EEXIST, let folder = ours() else { return nil }
        // Copies of files have no place in backups. Also kept by the folder if it is moved.
        var url = data.appending(path: folderName)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return folder
    }

    static func readJSON<T: Decodable>(_ type: T.Type, _ name: String, in folder: Descriptor) -> T? {
        guard let file = Descriptor.open(name, in: folder, flags: O_RDONLY | O_NOFOLLOW | O_NONBLOCK), let info = file.info,
              info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxJSON else { return nil }
        var data = Data(count: Int(info.st_size) + 1)
        let count = data.withUnsafeMutableBytes { read(file.fd, $0.baseAddress, $0.count) }
        guard count >= 0, count <= maxJSON else { return nil }
        return try? ClaudeAnswer.decoder.decode(type, from: data.prefix(count))
    }

    /// Written next to it and then renamed, so a reader sees all of it or the one before.
    static func writeJSON(_ value: some Encodable, _ name: String, in folder: Descriptor) -> Bool {
        guard let data = try? ClaudeAnswer.encoder.encode(value), data.count <= maxJSON else { return false }
        let temporary = name + ".new"
        Tree.remove(temporary, in: folder)
        guard let file = Descriptor.open(temporary, in: folder, flags: O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW) else { return false }
        fchmod(file.fd, 0o600)
        let written = data.withUnsafeBytes { write(file.fd, $0.baseAddress, $0.count) }
        guard written == data.count, renameat(folder.fd, temporary, folder.fd, name) == 0 else {
            Tree.remove(temporary, in: folder)
            return false
        }
        return true
    }

    static func modified(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
}

// MARK: - In the app

/// Where the open Freeport takes requests from. It trusts nothing in the folder: another program of this user can put
/// anything there.
public final class RequestDesk {
    /// A request the app has taken. The folder stays open, so nothing can be put in its place.
    public final class Taken: Sendable {
        public let id: String
        public let request: ClaudeRequest
        let folder: Descriptor
        init(id: String, request: ClaudeRequest, folder: Descriptor) { (self.id, self.request, self.folder) = (id, request, folder) }

        /// The files to send. Every name inside is opened without following a link anywhere on the way.
        public func outbox() throws -> Outbox {
            guard let items = Descriptor.open("items", in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { throw FreeportError.nothingToSend }
            return try Outbox(inside: items)
        }
    }

    /// A transfer that was under way when Freeport ended.
    public struct Broken { public let mac: String?; public let last: ClaudeAnswer }

    private let folder: Descriptor
    private let now: () -> Date

    public init?(dataFolder: URL, now: @escaping () -> Date = Date.init) {
        guard let folder = ClaudeRequests.open(in: dataFolder, create: true) else { return nil }
        self.folder = folder
        self.now = now
    }

    /// The next request to do, oldest first. Those that are too old are removed, those that are too many are answered.
    public func next() -> Taken? {
        let all = (folder.names ?? []).compactMap { name -> (id: String, stage: ClaudeRequests.Stage, time: Date)? in
            guard let (id, stage) = ClaudeRequests.parse(name), let info = info(of: name) else { return nil }
            return (id, stage, ClaudeRequests.modified(info))
        }
        let ready = all.filter { $0.stage == .ready }.sorted { $0.time < $1.time }
        let others = all.count { $0.stage == .part || $0.stage == .taken }
        for (index, request) in ready.enumerated() {
            guard let taken = take(request.id) else { continue }
            guard others + index < ClaudeRequests.maxRequests else {
                answer(taken, ClaudeAnswer(.failed, message: "Too many requests at once. Try again in a moment."))
                continue
            }
            return taken
        }
        return nil
    }

    private func info(of name: String) -> stat? {
        var info = stat()
        return fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
    }

    private func take(_ id: String) -> Taken? {
        let name = ClaudeRequests.name(id, .taken)
        guard renameat(folder.fd, ClaudeRequests.name(id, .ready), folder.fd, name) == 0 else { return nil }
        guard let request = Descriptor.open(name, in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW), let info = request.info, info.st_uid == getuid() else {
            Tree.remove(name, in: folder)
            return nil
        }
        guard let asked = ClaudeRequests.readJSON(ClaudeRequest.self, "request.json", in: request), asked.version == 1 else {
            let taken = Taken(id: id, request: ClaudeRequest(kind: .check), folder: request)
            answer(taken, ClaudeAnswer(.failed, message: "Freeport could not read the request. Update Freeport."))
            return nil
        }
        // Whichever is later. One from the future is not believed.
        let written = max(Date(timeIntervalSince1970: Double(asked.created) / 1000), ClaudeRequests.modified(info))
        guard written <= now().addingTimeInterval(5), now().timeIntervalSince(written) <= ClaudeRequests.maxAge else {
            Tree.remove(name, in: folder)
            return nil
        }
        return Taken(id: id, request: asked, folder: request)
    }

    /// False if it could not be written. A final answer also removes the copies of the files.
    @discardableResult
    public func answer(_ taken: Taken, _ answer: ClaudeAnswer) -> Bool {
        if answer.isFinal { Tree.remove("items", in: taken.folder) }
        let isWritten = ClaudeRequests.writeJSON(answer, "answer.json", in: taken.folder)
        notify_post(ClaudeRequests.answerNote)
        return isWritten
    }


    /// Removes what is done or left behind. `everything` is for when access is turned off: then all goes but `keep`.
    /// - Returns: transfers that were under way when Freeport ended, to be written down as failed.
    @discardableResult
    public func clean(keep: Set<String> = [], everything: Bool = false) -> [Broken] {
        var broken: [Broken] = []
        for name in folder.names ?? [] {
            guard let (id, stage) = ClaudeRequests.parse(name), let info = info(of: name), info.st_mode & S_IFMT == S_IFDIR else {
                Tree.remove(name, in: folder)
                continue
            }
            let age = now().timeIntervalSince(ClaudeRequests.modified(info))
            switch stage {
            case .part:
                // Still written while --mcp holds the lock. That ends with --mcp, also when it is killed.
                guard everything || isAbandoned(name, age: age) else { continue }
            case .ready:
                guard everything || age > ClaudeRequests.maxAge else { continue }
            case .taken:
                guard !keep.contains(id) else { continue }
                let request = Descriptor.open(name, in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                let last = request.flatMap { ClaudeRequests.readJSON(ClaudeAnswer.self, "answer.json", in: $0) }
                if let last, last.isFinal, !everything, now().timeIntervalSince1970 * 1000 - Double(last.updated) < ClaudeRequests.answerKept * 1000 { continue }
                if let last, !last.isFinal, let request {
                    broken.append(Broken(mac: ClaudeRequests.readJSON(ClaudeRequest.self, "request.json", in: request)?.mac, last: last))
                }
            case .cancelled: break
            }
            Tree.remove(name, in: folder)
        }
        return broken
    }

    private func isAbandoned(_ name: String, age: TimeInterval) -> Bool {
        guard let request = Descriptor.open(name, in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW),
              let lock = Descriptor.open("lock", in: request, flags: O_RDONLY | O_NOFOLLOW | O_NONBLOCK) else {
            // --mcp makes the folder first and the lock right after.
            return age > ClaudeRequests.maxAge
        }
        return flock(lock.fd, LOCK_EX | LOCK_NB) == 0
    }
}

// MARK: - In Freeport --mcp

/// A request that Freeport --mcp writes. Copies of the files are made with its own rights, so the app reads nothing that
/// Claude could not read.
public final class RequestDraft {
    public enum Problem: Error, Equatable {
        /// No folder: Freeport has not been opened since this version, or it is not ours.
        case notOpen
        case tooMany
        case badPath(String)
        case copy(Tree.Copier.Problem)
        case failed
    }

    public let id = UUID().uuidString
    private let folder: Descriptor
    private let draft: Descriptor
    /// Held until the request is complete, so the app knows it is still being written.
    private let lock: Descriptor
    var copier = Tree.Copier()
    private var names = Set<String>()
    public static let maxPaths = 20

    public init(dataFolder: URL) throws(Problem) {
        guard let folder = ClaudeRequests.open(in: dataFolder, create: false) else { throw .notOpen }
        guard (folder.names ?? []).count < ClaudeRequests.maxRequests else { throw .tooMany }
        let name = ClaudeRequests.name(id, .part)
        guard mkdirat(folder.fd, name, 0o700) == 0, let draft = Descriptor.open(name, in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { throw .failed }
        guard let lock = Descriptor.open("lock", in: draft, flags: O_RDONLY | O_CREAT | O_EXCL | O_NOFOLLOW), flock(lock.fd, LOCK_EX | LOCK_NB) == 0 else {
            Tree.remove(name, in: folder)
            throw .failed
        }
        fchmod(lock.fd, 0o600)
        (self.folder, self.draft, self.lock) = (folder, draft, lock)
    }

    /// What has been copied so far.
    public var files: Int { copier.files }
    public var bytes: Int64 { copier.bytes }

    /// Copies a file or folder given by its full path. A link given here is not followed: the link itself is not a file.
    public func add(_ path: String) throws(Problem) {
        guard path.hasPrefix("/"), path.utf8.count <= Entry.maxPath, !path.contains("\0"), names.count < Self.maxPaths else { throw .badPath(path) }
        guard let source = Descriptor.open(path, in: nil, flags: O_RDONLY | O_NOFOLLOW | O_NONBLOCK) else { throw .badPath(path) }
        guard let kind = source.info.map({ $0.st_mode & S_IFMT }), kind == S_IFREG || kind == S_IFDIR else { throw .badPath(path) }
        if Descriptor.open("items", in: draft, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) == nil, mkdirat(draft.fd, "items", 0o700) != 0 { throw .failed }
        guard let items = Descriptor.open("items", in: draft, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { throw .failed }
        let original = URL(filePath: path).lastPathComponent
        var name = original, number = 2
        while !names.insert(name.lowercased()).inserted {
            name = numbered(original, number)
            number += 1
        }
        do { try copier.copy(source, as: name, into: items) } catch { throw .copy(error) }
    }

    /// Hands the request over. From now on only `cancel` or the app's answer.
    public func submit(_ request: ClaudeRequest) throws(Problem) {
        guard ClaudeRequests.writeJSON(request, "request.json", in: draft),
              renameat(folder.fd, ClaudeRequests.name(id, .part), folder.fd, ClaudeRequests.name(id, .ready)) == 0 else { throw .failed }
        flock(lock.fd, LOCK_UN)
        notify_post(ClaudeRequests.requestNote)
    }

    /// True if the app had not taken it yet: then it will never be done.
    public func cancel() -> Bool {
        let cancelled = ClaudeRequests.name(id, .cancelled)
        guard renameat(folder.fd, ClaudeRequests.name(id, .ready), folder.fd, cancelled) == 0 else { return false }
        Tree.remove(cancelled, in: folder)
        return true
    }

    /// The app's latest word, nil before it has taken the request.
    public var answer: ClaudeAnswer? {
        guard let taken = Descriptor.open(ClaudeRequests.name(id, .taken), in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else { return nil }
        return ClaudeRequests.readJSON(ClaudeAnswer.self, "answer.json", in: taken)
    }

    /// Whatever is left of it.
    public func remove() {
        for stage in [ClaudeRequests.Stage.part, .ready, .taken, .cancelled] { Tree.remove(ClaudeRequests.name(id, stage), in: folder) }
    }
}
