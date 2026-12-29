import Foundation

/// Takes one delivery. Everything is written to a hidden folder first and appears in the real one only when it is
/// complete, so there are never half files. Nothing that is already there is replaced.
struct Arrivals: Sendable {
    /// The former name, so that what an old version left there is also removed.
    static let prefix = ".catapult-"

    let folder: URL
    var freeSpace: @Sendable (URL) -> Int64? = { url in
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    func receive(from channel: SecureChannel, began: @Sendable (Begin) -> Void, progress: @Sendable (Int64) -> Void) async throws -> [URL] {
        let begin = try await channel.receive(.begin, as: Begin.self)
        let staging = folder.appending(path: Self.prefix + UUID().uuidString)
        // Gone already if all went well. Otherwise the next start tries again.
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            guard begin.bytes >= 0, begin.files >= 0 else { throw FreeportError.badData }
            try ReceivedFolder.make(folder)
            // Only a delivery that fits is announced.
            if let free = freeSpace(folder), free < begin.bytes { throw FreeportError.noSpace }
            began(begin)
            let urls = try await local {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try await channel.send(.reply, json: Reply(problem: nil))
                return try await unpack(channel, into: staging, limit: begin.bytes, progress: progress)
            }
            // The files are here; if the sender left in this very moment, that does not matter.
            try? await channel.send(.reply, json: Reply(problem: nil))
            return urls
        } catch let error as FreeportError {
            switch error {
            case .interrupted, .cancelled, .timedOut: break
            default:
                // It may have left, and then there is nobody to tell.
                try? await channel.send(.reply, json: Reply(problem: error.localizedDescription))
                // Keep reading until the sender has seen the reason and hangs up.
                try? await withTimeout(.seconds(5)) { while true { _ = try await channel.receive() } }
            }
            throw error
        }
    }

    /// Errors of this Mac's file system become readable ones.
    private func local<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as FreeportError { throw error } catch {
            let code = (error as NSError).underlyingErrors.first.map { ($0 as NSError).code } ?? (error as NSError).code
            throw code == Int(ENOSPC) ? FreeportError.noSpace : FreeportError.file(error.localizedDescription)
        }
    }

    private func unpack(_ channel: SecureChannel, into staging: URL, limit: Int64, progress: @Sendable (Int64) -> Void) async throws -> [URL] {
        var received: Int64 = 0, count = 0, folderPaths = Set<String>()
        var names: [String] = [], links: [(URL, String)] = [], folders: [(URL, Entry)] = []
        while true {
            let message = try await channel.receive()
            if message.kind == .end { break }
            guard message.kind == .entry else { throw FreeportError.badData }
            let entry = try decode(Entry.self, message.data)
            count += 1
            guard count <= Entry.limit else { throw FreeportError.tooMany }
            let parts = try Self.parts(of: entry.path)
            if parts.count == 1 { names.append(parts[0]) } else {
                // Only into a real folder of this delivery, never through a link: where an item lies is what its path says.
                guard folderPaths.contains(parts.dropLast().joined(separator: "/")) else { throw FreeportError.badData }
            }
            let url = parts.reduce(staging) { $0.appending(path: $1) }
            switch entry.kind {
            case .folder:
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                try quarantine(url.path)
                folders.append((url, entry))
                folderPaths.insert(entry.path)
            case .link:
                // Made last, so that no file can be written through one to another place.
                guard let target = entry.target, target.utf8.count <= Entry.maxPath, Entry.staysInside(target, from: parts) else { throw FreeportError.badData }
                links.append((url, target))
            case .file:
                guard entry.size >= 0, entry.size <= limit - received else { throw FreeportError.badData }
                let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? file.close() }   // `write` has already told of every problem
                try quarantine(url.path)
                var left = entry.size
                while left > 0 {
                    let data = try await channel.receive(.data)
                    guard !data.isEmpty, data.count <= left else { throw FreeportError.badData }
                    try file.write(contentsOf: data)
                    left -= Int64(data.count)
                    received += Int64(data.count)
                    progress(received)
                }
                setAttributes(url, mode: entry.mode & 0o777, modified: entry.modified)
            }
        }
        guard received == limit else { throw FreeportError.badData }
        for (url, target) in links { try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target) }
        // From the inside out: filling a folder changes its date. The owner can always open and delete it.
        for (url, entry) in folders.reversed() { setAttributes(url, mode: entry.mode & 0o777 | 0o700, modified: entry.modified) }
        try Task.checkCancellation()
        return try names.map { try publish(staging.appending(path: $0)) }
    }

    private static func parts(of path: String) throws -> [String] {
        guard path.utf8.count <= Entry.maxPath else { throw FreeportError.unsafePath(Handshake.shown(path, limit: 80)) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 200, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw FreeportError.unsafePath(Handshake.shown(path, limit: 80))
        }
        return parts
    }

    /// Marks what came from another Mac, as AirDrop does, so that macOS checks an app before its first start.
    private func quarantine(_ path: String) throws {
        let mark = Data("0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));\(Program.name);".utf8)
        guard mark.withUnsafeBytes({ setxattr(path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func setAttributes(_ url: URL, mode: UInt16, modified: Double) {
        // A wrong date or mode is no reason to lose the file.
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
        chmod(url.path, mode)
    }

    /// Moves a finished item into place, as "Name 2" if the name is taken.
    private func publish(_ item: URL) throws -> URL {
        var number = 1
        while true {
            let name = number == 1 ? item.lastPathComponent : numbered(item.lastPathComponent, number)
            let destination = folder.appending(path: name)
            if renamex_np(item.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code == ENOTSUP {   // some network volumes
                if (try? destination.checkResourceIsReachable()) != true {
                    try FileManager.default.moveItem(at: item, to: destination)
                    return destination
                }
            } else if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
            number += 1
        }
    }

    /// Removes what a crash may have left behind. If the folder is not there now, there is nothing to remove.
    static func clean(_ folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}
