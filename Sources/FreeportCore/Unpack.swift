import Foundation

/// Unpacks a downloaded zip before its signature can be checked, so within limits of size and time.
public enum Unpack {
    public enum Failure: LocalizedError {
        case tooLarge, tooSlow, damaged, wrongContent

        public var errorDescription: String? {
            switch self {
            case .tooLarge: "The download is too large."
            case .tooSlow: "Unpacking the download took too long."
            case .damaged: "The download could not be unpacked."
            case .wrongContent: "The download is not the expected app."
            }
        }
    }

    /// `maxSize` is how many bytes the files may take together. After a failure the folder may hold a part of them.
    public static func zip(_ file: URL, to folder: URL, maxSize: Int, timeout: Duration = .seconds(60)) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/ditto")
        // Without these, data hidden beside a file would not count towards the size, and rules of the archive could forbid the removal.
        unzip.arguments = ["-x", "-k", "--norsrc", "--noextattr", "--noacl", file.path, folder.path]
        try unzip.run()
        defer {
            // Nothing should be written any more once the caller removes the folder. This waits for the end, but at most five seconds.
            if unzip.isRunning {
                kill(unzip.processIdentifier, SIGKILL)
                // Not `waitUntilExit`: here it sometimes never returned, although the process had ended.
                for _ in 0..<500 where unzip.isRunning { usleep(10_000) }
            }
        }
        let end = ContinuousClock.now + timeout
        while unzip.isRunning {
            guard try size(of: folder) <= maxSize else { throw Failure.tooLarge }
            guard .now < end else { throw Failure.tooSlow }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard unzip.terminationStatus == 0 else { throw Failure.damaged }
        guard try size(of: folder) <= maxSize else { throw Failure.tooLarge }
    }

    /// The app right inside the folder. A link with its name does not count: it could lead anywhere.
    public static func app(named name: String, in folder: URL) -> URL? {
        let app = folder.appending(path: name)
        let type = try? FileManager.default.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType
        return type == .typeDirectory ? app : nil
    }

    /// Unpacks an app into `folder`. The archive must hold it and nothing else.
    static func app(named name: String, onlyOneIn zip: URL, to folder: URL) async throws -> URL {
        let unpacked = folder.appending(path: "unpacked")
        try await self.zip(zip, to: unpacked, maxSize: Release.maxSize)
        guard try names(in: unpacked) == [name], let app = app(named: name, in: unpacked) else { throw Failure.wrongContent }
        return app
    }

    /// Every name in a folder. Not `FileManager`: it does not tell about names that begin with "._".
    private static func names(in folder: URL) throws -> [String] {
        guard let stream = opendir(folder.path) else { throw Failure.damaged }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            names.append(withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            })
        }
        return names.filter { $0 != "." && $0 != ".." }
    }

    /// Removes what was unpacked, also folders that the archive made unreadable.
    public static func remove(_ folder: URL) {
        unlock(folder)
        try? FileManager.default.removeItem(at: folder)
    }

    private static func unlock(_ folder: URL) {
        // A folder is named before it is opened, so it can still be unlocked. Links are not followed.
        _ = walk(folder) { if Int32($0.fts_info) == FTS_D { chmod($0.fts_path, 0o700) } }
    }

    /// A folder that cannot be looked into could hold anything, so it counts as damaged.
    private static func size(of folder: URL) throws -> Int {
        var size = 0, isHidden = false
        let isComplete = walk(folder) { entry in
            switch Int32(entry.fts_info) {
            // Something that was just renamed or removed is no reason: the next look counts it.
            case FTS_DNR, FTS_ERR, FTS_NS: if entry.fts_errno != ENOENT { isHidden = true }
            case FTS_D, FTS_DP: break
            default: size += Int(entry.fts_statp.pointee.st_size)
            }
        }
        guard isComplete, !isHidden else { throw Failure.damaged }
        return size
    }

    /// Everything inside, and whether the end was reached. Not `FileManager`: it does not tell about files named “._something”.
    private static func walk(_ folder: URL, _ visit: (FTSENT) -> Void) -> Bool {
        let path = strdup(folder.path)
        defer { free(path) }
        var paths = [path, nil]
        guard path != nil, let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return false }
        defer { fts_close(tree) }
        errno = 0
        while let entry = fts_read(tree) {
            visit(entry.pointee)
            errno = 0
        }
        return errno == 0
    }
}
