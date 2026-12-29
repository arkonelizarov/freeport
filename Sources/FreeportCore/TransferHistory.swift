import Foundation

/// One finished transfer, as Claude may see it. Names only, never where the files are.
public struct TransferRecord: Codable, Equatable, Sendable {
    public enum Direction: String, Codable, Sendable { case sent, received }
    public enum Result: String, Codable, Sendable { case done, failed, cancelled }
    public enum Via: String, Codable, Sendable { case window, claude }

    public var time: Date
    public var direction: Direction
    public var mac: String
    /// The top file or folder, or "3 items".
    public var name: String
    public var files: Int
    public var bytes: Int64
    public var result: Result
    public var via: Via

    public init(time: Date = .now, direction: Direction, mac: String, name: String, files: Int, bytes: Int64, result: Result, via: Via) {
        (self.time, self.direction, self.mac, self.name, self.files, self.bytes, self.result, self.via) = (time, direction, mac, name, files, bytes, result, via)
    }
}

/// The last transfers, for Claude. Kept only while Claude access is on, and only Freeport writes it.
public struct TransferHistory {
    static let maxCount = 100
    static let maxAge: TimeInterval = 30 * 24 * 3600
    /// Far more than 100 records take. A larger file is not ours.
    private static let maxSize = 256 << 10

    let file: URL
    private let now: () -> Date

    public init(folder: URL, now: @escaping () -> Date = Date.init) {
        file = folder.appending(path: "transfers.json")
        self.now = now
    }

    /// The newest first. A damaged file counts as empty.
    public var records: [TransferRecord] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maxSize + 1), data.count <= Self.maxSize,
              let all = try? Self.decoder.decode([TransferRecord].self, from: data) else { return [] }
        return kept(all)
    }

    public func recent(_ limit: Int) -> (records: [TransferRecord], more: Bool) {
        let all = records
        return (Array(all.prefix(limit)), all.count > limit)
    }

    public func add(_ record: TransferRecord) throws {
        try save(kept([record] + records))
    }

    /// True if nothing is left.
    @discardableResult
    public func clear() -> Bool {
        do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {} catch { return false }
        return true
    }

    private func kept(_ all: [TransferRecord]) -> [TransferRecord] {
        let start = now().addingTimeInterval(-Self.maxAge)
        return Array(all.filter { $0.time >= start }.sorted { $0.time > $1.time }.prefix(Self.maxCount))
    }

    private func save(_ records: [TransferRecord]) throws {
        try Self.encoder.encode(records).write(to: file, options: .atomic)
        // The folder is already closed to other users.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
