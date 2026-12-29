import Foundation
import Network
import Testing
@testable import FreeportCore

/// Random numbers that can be repeated. To repeat a failure, start the tests with the seed it names:
/// `TEST_RUNNER_FREEPORT_SEED=123 scripts/build.sh --test`
struct Dice: RandomNumberGenerator {
    let seed: UInt64
    private var state: UInt64

    init() {
        seed = ProcessInfo.processInfo.environment["FREEPORT_SEED"].flatMap { UInt64($0) } ?? .random(in: 0 ... .max)
        state = seed
        // Also here, because a crash names nothing.
        print("Random data with FREEPORT_SEED=\(seed)")
    }

    /// SplitMix64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    mutating func pick<T>(_ list: [T]) -> T { list.randomElement(using: &self)! }
    mutating func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &self) == 0 }
    mutating func bytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &self) }) }

    /// Good data with a few bytes changed, taken out or put in.
    mutating func damage(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        for _ in 0..<Int.random(in: 1...4, using: &self) where !bytes.isEmpty {
            let at = Int.random(in: 0..<bytes.count, using: &self)
            switch Int.random(in: 0..<3, using: &self) {
            case 0: bytes[at] = .random(in: 0...255, using: &self)
            case 1: bytes.remove(at: at)
            default: bytes.insert(.random(in: 0...255, using: &self), at: at)
            }
        }
        return Data(bytes)
    }

    mutating func path(_ names: [String]) -> String {
        (0..<Int.random(in: 1...5, using: &self)).map { _ in pick(names) }.joined(separator: "/")
    }
}

/// Whatever comes from outside is either taken correctly or refused. Nothing crashes, hangs or leaves its place.
@Suite(.serialized, .timeLimit(.minutes(2))) struct RandomDataTests {
    private let odd = ["a", "b", "T", "..", ".", "", "é", "a b", "\0", "x\0y", "~", "A", ".catapult-x", String(repeating: "n", count: 300)]

    @Test func linksNeverLeadOutside() {
        var dice = Dice()
        var accepted = 0
        for _ in 0..<20_000 {
            let path = (0..<Int.random(in: 1...5, using: &dice)).map { _ in "d" }
            let target = (dice.chance(8) ? "/" : "") + dice.path(["..", "..", ".", "", "a", "b"])
            guard Entry.staysInside(target, from: path) else { continue }
            accepted += 1
            // Walked step by step, it never gets above the folder that is sent.
            var depth = path.count - 1
            for step in target.split(separator: "/") where step != "." {
                depth += step == ".." ? -1 : 1
                #expect(depth >= 1, "\(target) from \(path.count) levels, seed \(dice.seed)")
            }
            #expect(!target.hasPrefix("/"), "\(target), seed \(dice.seed)")
        }
        #expect(accepted > 100, "seed \(dice.seed)")
    }

    @Test func answersFromGitHub() throws {
        var dice = Dice()
        let start = "https://github.com/a/b/releases/tag/v", good = Data((start + "0.4.10").utf8)
        for _ in 0..<5000 {
            let location = String(decoding: dice.chance(10) ? dice.bytes(.random(in: 0...200, using: &dice)) : dice.damage(good), as: UTF8.self)
            guard let release = try? Release(location: location, repository: "a/b", name: "Freeport") else { continue }
            #expect(location == start + release.version.description, "seed \(dice.seed)")
            #expect(release.version.parts.count == 3 && release.version.parts.allSatisfy { $0 >= 0 }, "seed \(dice.seed)")
            #expect(release.zip.absoluteString == "https://github.com/a/b/releases/download/v\(release.version)/Freeport.zip", "seed \(dice.seed)")
        }
    }

    @Test func textsFromOtherMacs() {
        var dice = Dice()
        let unwanted = CharacterSet.controlCharacters.union(.newlines)
        for _ in 0..<2000 {
            let text = String(decoding: dice.bytes(.random(in: 0...300, using: &dice)), as: UTF8.self)
            let name = Handshake.clean(text)
            #expect(!name.isEmpty && name.unicodeScalars.count <= 60 && !name.unicodeScalars.contains { unwanted.contains($0) }, "seed \(dice.seed)")
        }
    }

    @Test func damagedListsOfMacs() throws {
        var dice = Dice()
        let folder = FileManager.default.temporaryDirectory.appending(path: "catapult-random-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = folder.appending(path: "paired.json"), key = try DeviceStore(folder: folder, key: .init()).key
        let good = try JSONEncoder().encode([Device(name: "A", key: dice.bytes(32)), Device(name: "B", key: dice.bytes(32))])
        for _ in 0..<300 {
            let data = dice.damage(good)
            try data.write(to: list)
            let store = try DeviceStore(folder: folder, key: key)
            if !FileManager.default.fileExists(atPath: list.path) {
                #expect(store.paired.isEmpty, "seed \(dice.seed)")
                #expect(try Data(contentsOf: list.appendingPathExtension("damaged")) == data, "seed \(dice.seed)")
            }
        }
    }

    /// Anyone on the network can send this, before showing who they are.
    @Test func bytesFromStrangers() async throws {
        var dice = Dice()
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        for _ in 0..<60 {
            let wire = try await connect(port)
            let hello = Data("CTPT".utf8) + [1]
            var data = dice.chance(4) ? Data() : hello
            data += dice.bytes(.random(in: 32...200, using: &dice))
            try? await wire.write(data)
            wire.close()
        }
        // They are gone, nothing arrived, and Macs that know each other still get through.
        var isThrough = false
        for _ in 0..<20 where !isThrough {
            await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
            if case .success = await a.end() { isThrough = true } else { try await Task.sleep(for: .milliseconds(200)) }
        }
        #expect(isThrough, "seed \(dice.seed)")
        _ = try await b.end().get()
        #expect(b.inboxNames == ["x.txt"], "seed \(dice.seed)")
    }

    /// A paired Mac that has been taken over can send anything in the right envelope.
    @Test func deliveriesFromAPairedMac() async throws {
        var dice = Dice()
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let around = try FileManager.default.contentsOfDirectory(atPath: b.root.path).sorted()
        var arrived = 0, refused = 0
        for number in 0..<150 {
            let comment = Comment(rawValue: "delivery \(number), seed \(dice.seed)")
            // Every third one is well formed, so that the checks after the first ones are reached too.
            let messages = delivery(&dice, isWild: number % 3 != 0)
            let (wire, channel) = try await greet(a, port: port)
            try await channel.send(messages[0].kind, messages[0].data)
            // Once refused, there is no second answer.
            if try await answer(channel) {
                for message in messages.dropFirst() { try await channel.send(message.kind, message.data) }
                _ = try await answer(channel)
            }
            wire.close()
            switch await b.end() {
            case .success(let urls):
                arrived += 1
                for url in urls {
                    #expect(url.deletingLastPathComponent().path == b.inboxFolder.path, comment)
                    try expectInside(url, comment)
                }
            case .failure: refused += 1
            }
            // Nothing next to the folder, and nothing unfinished in it.
            #expect(try FileManager.default.contentsOfDirectory(atPath: b.root.path).sorted() == around, comment)
            #expect(!b.inboxNames.contains { $0.hasPrefix(Arrivals.prefix) && $0 != ".catapult-x" && !$0.hasPrefix(".catapult-x ") }, comment)
        }
        #expect(arrived > 10 && refused > 10, "\(arrived) arrived, \(refused) refused, seed \(dice.seed)")
    }

    /// Whether the other Mac has no objection. It must say so, or hang up, in time.
    private func answer(_ channel: SecureChannel) async throws -> Bool {
        do { return try await channel.reply().problem == nil } catch FreeportError.interrupted { return false }
    }

    private func delivery(_ dice: inout Dice, isWild: Bool) -> [(kind: SecureChannel.Kind, data: Data)] {
        var entries: [(kind: SecureChannel.Kind, data: Data)] = [], bytes: Int64 = 0, folders = ["T"], isFirst = true
        func json(_ value: some Encodable) -> Data { try! JSONEncoder().encode(value) }
        for number in 0..<Int.random(in: 1...8, using: &dice) {
            var kind: Entry.Kind = isFirst ? .folder : dice.pick([.file, .folder, .link])
            var path = isFirst ? "T" : "\(dice.pick(folders))/\(number)"
            var size: Int64 = kind == .file ? .random(in: 0...3000, using: &dice) : 0
            if isWild, dice.chance(3) { path = dice.path(odd) }
            if isWild, dice.chance(8) { size = dice.pick([-1, .max, .min, 1, 5]) }
            if isWild, dice.chance(8) { kind = dice.pick([.file, .folder, .link]) }
            if kind == .folder { folders.append(path) }
            isFirst = false
            let target = kind == .link ? dice.pick(["1", "./2", "../T", "a/..", "/etc/hosts", "../../x"].dropLast(isWild ? 0 : 4)) : nil
            let entry = Entry(path: path, kind: kind, size: size, mode: .random(in: 0 ... .max, using: &dice),
                              modified: dice.pick([0, 1e9, -1e9, 1e18, 1e308, -1e308, 0.5]), target: target)
            let data = json(entry)
            entries.append((.entry, isWild && dice.chance(12) ? dice.damage(data) : data))
            if kind == .file, size > 0, size <= 3000 {
                entries.append((.data, dice.bytes(Int(size) + (isWild && dice.chance(10) ? 1 : 0))))
                bytes += size
            }
        }
        if isWild, dice.chance(10) { entries.append((dice.pick([.identity, .trust, .pin, .begin, .data, .reply]), dice.bytes(20))) }
        if isWild, dice.chance(10) { bytes = dice.pick([-1, 0, bytes + 1, .max]) }
        let begin = json(Begin(title: dice.pick(odd), files: isWild && dice.chance(10) ? -1 : 1, bytes: bytes))
        return [(.begin, isWild && dice.chance(15) ? dice.damage(begin) : begin)] + entries + [(.end, Data())]
    }

    /// Everything in `item` is where it seems to be: no link in it leads out of it.
    private func expectInside(_ item: URL, _ comment: Comment) throws {
        let home = item.resolvingSymlinksInPath().path
        let all = FileManager.default.enumerator(atPath: item.path)?.compactMap { $0 as? String } ?? []
        for path in all {
            let real = item.appending(path: path).resolvingSymlinksInPath().path
            #expect(real == home || real.hasPrefix(home + "/"), comment)
        }
    }
}
