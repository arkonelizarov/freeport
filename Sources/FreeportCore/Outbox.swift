import Foundation

struct Begin: Codable, Sendable { var title = ""; var files = 0; var bytes: Int64 = 0 }
struct Reply: Codable {
    let problem: String?

    /// Throws what the other Mac says is wrong, if anything.
    func check() throws {
        guard let problem else { return }
        let text = Handshake.shown(problem, limit: 200)
        throw text.isEmpty ? FreeportError.declined : .refused(text)
    }
}

struct Entry: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case file, folder, link }
    let path: String          // relative, with "/"
    let kind: Kind
    var size: Int64 = 0
    var mode: UInt16 = 0
    var modified: Double = 0
    var target: String?       // where a link points

    /// Files, folders and links in one delivery.
    static let limit = 1_000_000
    /// Bytes in a path or in where a link points. macOS takes no longer ones, and they wait in memory.
    static let maxPath = 1024

    /// Whether a link at `path` can only lead to something in the same delivered folder. ".." is allowed only at the
    /// start, where it climbs out of real folders; after a name it could climb out of wherever another link leads.
    static func staysInside(_ target: String, from path: [String]) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\0") else { return false }
        let steps = target.split(separator: "/").filter { $0 != "." }
        let climbs = steps.prefix { $0 == ".." }.count
        return climbs <= path.count - 2 && !steps.dropFirst(climbs).contains("..")
    }
}

/// What will be sent: every file and folder, listed before the first byte leaves.
public struct Outbox: Sendable {
    private struct Item {
        let entry: Entry
        let source: Source
        var name: String { entry.path.components(separatedBy: "/").last ?? entry.path }
    }

    private enum Source {
        case url(URL)
        /// Under a folder that is held open, and opened again only if it is still the same file.
        case inside(Descriptor, device: Int32, inode: UInt64)
    }

    private var items: [Item] = []
    private(set) var begin = Begin()
    /// Links to something outside the folder that is sent. On the other Mac they would lead somewhere else.
    private(set) var leftOut = 0

    init(_ urls: [URL]) throws {
        var used = Set<String>()
        for url in urls {
            // Two files of the same name from different folders both arrive.
            var name = url.lastPathComponent, number = 2
            while !used.insert(name.lowercased()).inserted {
                name = numbered(url.lastPathComponent, number)
                number += 1
            }
            // If a link itself is dropped, its target is meant.
            try add(url.resolvingSymlinksInPath(), as: name)
        }
        guard let first = urls.first, !items.isEmpty else { throw FreeportError.nothingToSend }
        begin.title = urls.count == 1 ? first.lastPathComponent : "\(urls.count) items"
    }

    private mutating func add(_ url: URL, as path: String) throws {
        try Task.checkCancellation()
        guard items.count < Entry.limit else { throw FreeportError.tooMany }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw FreeportError.unreadable(url.lastPathComponent) }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        func append(_ kind: Entry.Kind, size: Int64 = 0, target: String? = nil) {
            items.append(Item(entry: Entry(path: path, kind: kind, size: size, mode: info.st_mode & 0o777, modified: modified, target: target), source: .url(url)))
        }
        do {
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                append(.file, size: info.st_size)
                begin.files += 1
                begin.bytes += info.st_size
            case S_IFLNK:
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                if Entry.staysInside(target, from: path.components(separatedBy: "/")) { append(.link, target: target) } else { leftOut += 1 }
            case S_IFDIR:
                append(.folder)
                for name in try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() where name != ".DS_Store" {
                    try add(url.appending(path: name), as: path + "/" + name)
                }
            default: break   // sockets and devices are not files
            }
        } catch let error as FreeportError { throw error }
        catch is CancellationError { throw FreeportError.cancelled }
        catch { throw FreeportError.unreadable(url.lastPathComponent) }
    }

    /// What Claude asked to send: the copies in a request's folder. Anything else than files and folders refuses all of it,
    /// because another program could have put it there.
    init(inside folder: Descriptor) throws {
        let names = (folder.names ?? []).filter { $0 != ".DS_Store" }.sorted()
        for name in names { try add(name, inside: folder) }
        guard let first = names.first, !items.isEmpty else { throw FreeportError.nothingToSend }
        begin.title = names.count == 1 ? first : "\(names.count) items"
    }

    private mutating func add(_ path: String, inside folder: Descriptor) throws {
        try Task.checkCancellation()
        let name = path.components(separatedBy: "/").last ?? path
        guard items.count < Entry.limit else { throw FreeportError.tooMany }
        guard path.utf8.count <= Entry.maxPath, let item = Descriptor.open(path, in: folder, flags: O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK),
              let info = item.info else { throw FreeportError.unsafePath(name) }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        let entry = { (kind: Entry.Kind, size: Int64) in Entry(path: path, kind: kind, size: size, mode: info.st_mode & 0o777, modified: modified) }
        switch info.st_mode & S_IFMT {
        case S_IFREG where info.st_nlink == 1:
            items.append(Item(entry: entry(.file, info.st_size), source: .inside(folder, device: info.st_dev, inode: info.st_ino)))
            begin.files += 1
            begin.bytes += info.st_size
        case S_IFDIR:
            items.append(Item(entry: entry(.folder, 0), source: .inside(folder, device: info.st_dev, inode: info.st_ino)))
            guard let names = item.names else { throw FreeportError.unreadable(name) }
            for inner in names.sorted() where inner != ".DS_Store" { try add(path + "/" + inner, inside: folder) }
        default: throw FreeportError.unsafePath(name)
        }
    }

    /// The name and size of what is sent.
    public var summary: (title: String, files: Int, bytes: Int64) { (begin.title, begin.files, begin.bytes) }

    /// Opens the first file as sending does. For tests.
    func readFirstFile() throws {
        guard let item = items.first(where: { $0.entry.kind == .file }) else { return }
        _ = try open(item)
    }

    private func open(_ item: Item) throws -> FileHandle {
        switch item.source {
        case .url(let url):
            guard let file = try? FileHandle(forReadingFrom: url) else { throw FreeportError.unreadable(item.name) }
            return file
        case .inside(let folder, let device, let inode):
            let fd = openat(folder.fd, item.entry.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw FreeportError.unsafePath(item.name) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_dev == device, info.st_ino == inode else {
                throw FreeportError.changed(item.name)
            }
            _ = fcntl(fd, F_SETFL, 0)
            return file
        }
    }

    func send(over channel: SecureChannel, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await channel.send(.begin, json: begin)
        try await Self.expectOK(channel)
        // Listen while sending, to learn at once that the other Mac ran into a problem.
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { try await stream(to: channel, progress: progress); return false }
            group.addTask { try await Self.expectOK(channel); return true }
            guard try await group.next() == false else { throw FreeportError.badData }
            _ = try await group.next()
        }
    }

    private static func expectOK(_ channel: SecureChannel) async throws {
        try await channel.receive(.reply, as: Reply.self).check()
    }

    private func stream(to channel: SecureChannel, progress: @Sendable (Int64) -> Void) async throws {
        var sent: Int64 = 0
        for item in items {
            let entry = item.entry
            try await channel.send(.entry, json: entry)
            guard entry.kind == .file, entry.size > 0 else { continue }
            let file = try open(item)
            defer { try? file.close() }   // only read, so nothing can be lost
            var left = entry.size
            while left > 0 {
                guard let data = try? file.read(upToCount: Int(min(left, Int64(SecureChannel.chunk)))) else {
                    throw FreeportError.unreadable(item.name)
                }
                guard !data.isEmpty else { throw FreeportError.changed(item.name) }
                try await channel.send(.data, data)
                left -= Int64(data.count)
                sent += Int64(data.count)
                progress(sent)
            }
        }
        try await channel.send(.end)
    }
}

/// "Report.pdf" → "Report 2.pdf"
func numbered(_ name: String, _ number: Int) -> String {
    let url = URL(filePath: "/" + name)
    let ext = url.pathExtension
    return ext.isEmpty ? "\(name) \(number)" : "\(url.deletingPathExtension().lastPathComponent) \(number).\(ext)"
}
