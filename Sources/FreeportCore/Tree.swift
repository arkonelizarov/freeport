import Darwin
import Foundation

/// An open file or folder, closed when it is no longer needed. Unchecked is right here: the number never changes, and
/// the calls on it may come from any thread.
final class Descriptor: @unchecked Sendable {
    let fd: Int32

    init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    /// nil if there is nothing there, or something else than wanted.
    static func open(_ name: String, in folder: Descriptor?, flags: Int32) -> Descriptor? {
        let fd = openat(folder?.fd ?? AT_FDCWD, name, flags | O_CLOEXEC)
        return fd < 0 ? nil : Descriptor(fd)
    }

    var info: stat? {
        var info = stat()
        return fstat(fd, &info) == 0 ? info : nil
    }

    /// The names in a folder, without "." and "..".
    var names: [String]? {
        let copy = dup(fd)
        guard copy >= 0, let folder = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return nil
        }
        defer { closedir(folder) }
        rewinddir(folder)
        var names: [String] = []
        while let entry = readdir(folder) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }
}

/// Files and folders handled by what was opened, never by a path that another program could change into a link.
public enum Tree {
    /// Removes `name` in `folder` and all it holds. Locked files and folders without the right to write are opened up
    /// first, so a copy that has kept such a flag goes too. False if something stayed.
    @discardableResult
    static func remove(_ name: String, in folder: Descriptor) -> Bool {
        // O_SYMLINK opens a link itself, so its flags can be cleared as well. A socket cannot be opened: it is only unlinked.
        if let item = Descriptor.open(name, in: folder, flags: O_RDONLY | O_SYMLINK | O_NONBLOCK), let info = item.info {
            if info.st_flags != 0 { fchflags(item.fd, 0) }
            if info.st_mode & S_IFMT == S_IFDIR {
                fchmod(item.fd, 0o700)
                for inner in item.names ?? [] { remove(inner, in: item) }
                return unlinkat(folder.fd, name, AT_REMOVEDIR) == 0 || errno == ENOENT
            }
        }
        return unlinkat(folder.fd, name, 0) == 0 || errno == ENOENT
    }

    /// Copies one file or folder that the caller has opened, under `name` in `folder`.
    public struct Copier {
        /// Bytes that may still be copied byte by byte. A clone takes no room and does not count.
        var budget: Int64
        /// That much space has to stay free after a copy.
        let reserve: Int64
        /// Whatever copying is tried, it has not left more than this.
        private(set) var files = 0, bytes: Int64 = 0
        /// Off in tests, to copy byte by byte where a clone would work.
        var mayClone = true

        static let maxCopy: Int64 = 20 << 30
        static let freeSpace: Int64 = 1 << 30

        init(budget: Int64 = Copier.maxCopy, reserve: Int64 = Copier.freeSpace) {
            self.budget = budget
            self.reserve = reserve
        }

        public enum Problem: Error, Equatable {
            case unreadable(String), changed(String), tooLarge, noSpace, tooMany, other(String)
        }

        mutating func copy(_ source: Descriptor, as name: String, into folder: Descriptor) throws(Problem) {
            guard let info = source.info else { throw .unreadable(name) }
            switch info.st_mode & S_IFMT {
            case S_IFREG: try copyFile(source, info, as: name, into: folder)
            case S_IFDIR:
                guard mkdirat(folder.fd, name, 0o700) == 0, let target = Descriptor.open(name, in: folder, flags: O_RDONLY | O_DIRECTORY | O_NOFOLLOW) else {
                    throw .other(name)
                }
                guard let names = source.names else { throw .unreadable(name) }
                for inner in names.sorted() where inner != ".DS_Store" {
                    // Links are left out, like the window leaves out those that lead outside. Pipes would never end.
                    guard let item = Descriptor.open(inner, in: source, flags: O_RDONLY | O_NOFOLLOW | O_NONBLOCK) else {
                        if errno == ELOOP || errno == EOPNOTSUPP || errno == ENXIO { continue }
                        throw .unreadable(inner)
                    }
                    guard let kind = item.info.map({ $0.st_mode & S_IFMT }), kind == S_IFREG || kind == S_IFDIR else { continue }
                    try copy(item, as: inner, into: target)
                }
            default: throw .unreadable(name)
            }
        }

        private mutating func copyFile(_ source: Descriptor, _ info: stat, as name: String, into folder: Descriptor) throws(Problem) {
            guard files < Entry.limit else { throw .tooMany }
            // O_NONBLOCK was only for opening: reading waits for the data, also of a file still in iCloud.
            _ = fcntl(source.fd, F_SETFL, 0)
            if mayClone, fclonefileat(source.fd, folder.fd, name, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 {
                guard let copy = Descriptor.open(name, in: folder, flags: O_RDONLY | O_NOFOLLOW) else { throw .other(name) }
                // A clone keeps the flags: a locked one could not be removed again. Freeport must be able to read it.
                fchflags(copy.fd, 0)
                fchmod(copy.fd, info.st_mode & 0o777 | 0o600)
                files += 1
                bytes += info.st_size
                return
            }
            guard info.st_size <= budget else { throw .tooLarge }
            var space = statfs()
            guard fstatfs(folder.fd, &space) == 0, Int64(space.f_bavail) * Int64(space.f_bsize) - info.st_size >= reserve else { throw .noSpace }
            guard let copy = Descriptor.open(name, in: folder, flags: O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW) else { throw .other(name) }
            var left = info.st_size
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            while left > 0 {
                let count = read(source.fd, &buffer, min(buffer.count, Int(left)))
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { throw .unreadable(name) }
                guard count > 0 else { throw .changed(name) }
                var written = 0
                while written < count {
                    let done = buffer.withUnsafeBytes { write(copy.fd, $0.baseAddress! + written, count - written) }
                    if done < 0, errno == EINTR { continue }
                    guard done > 0 else { throw errno == ENOSPC ? .noSpace : .other(name) }
                    written += done
                }
                left -= Int64(count)
            }
            // More than fstat said: it is being written to.
            var extra: UInt8 = 0
            guard read(source.fd, &extra, 1) == 0 else { throw .changed(name) }
            fchmod(copy.fd, info.st_mode & 0o777 | 0o600)
            budget -= info.st_size
            files += 1
            bytes += info.st_size
        }
    }
}
