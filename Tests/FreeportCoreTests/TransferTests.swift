import CryptoKit
import Foundation
import Network
import Testing
@testable import FreeportCore

/// What the person at a Mac will type when asked for a PIN.
private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String?] = []
    private var count = 0
    var asked: Int { lock.withLock { count } }

    func add(_ pins: [String?]) { lock.withLock { list += pins } }

    private func take() -> String?? {
        lock.withLock { list.isEmpty ? nil : { count += 1; return .some(list.removeFirst()) }() }
    }

    /// The PIN appears on the other Mac a moment before or after the question.
    func next() async -> String? {
        for _ in 0..<500 {
            if let answer = take() { return answer }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
}

/// Two complete Macs on localhost, each with its own key, folder and pairing.
final class Mac: @unchecked Sendable {
    let root: URL, inboxFolder: URL, store: DeviceStore, node: Node
    var events: AsyncStream<TransferEvent>.Iterator
    private let answers = Answers()
    var asked: Int { answers.asked }

    init(_ name: String, freeSpace: Int64? = nil, limits: Node.Limits = .init(), askPIN: (@Sendable () async -> String?)? = nil) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "catapult-test-" + UUID().uuidString)
        inboxFolder = root.appending(path: "inbox")
        try FileManager.default.createDirectory(at: inboxFolder, withIntermediateDirectories: true)
        store = try DeviceStore(folder: root.appending(path: "store"), key: .init())
        let folder = inboxFolder
        node = Node(store: store, name: name, inbox: {
            var inbox = Arrivals(folder: folder)
            if let freeSpace { inbox.freeSpace = { _ in freeSpace } }
            return inbox
        }, limits: limits, askPIN: { [answers] _, _ in if let askPIN { await askPIN() } else { await answers.next() } })
        events = node.events.makeAsyncIterator()
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func type(_ pins: String?...) { answers.add(pins) }

    func peer(port: UInt16) -> Peer { Peer(id: store.id, name: "Receiver", port: port) }

    func file(_ path: String, _ data: Data) throws -> URL {
        let url = root.appending(path: "outbox").appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    var inboxNames: [String] { (try? FileManager.default.contentsOfDirectory(atPath: inboxFolder.path).sorted()) ?? [] }
    func received(_ path: String) throws -> Data { try Data(contentsOf: inboxFolder.appending(path: path)) }

    /// The next news. If there is none in time, the test fails there and says what it was waiting for.
    func next(_ step: String) async -> TransferEvent? {
        do { return try await waiting(for: step) { await self.events.next() } } catch {
            Issue.record(error)
            return nil
        }
    }

    /// Waits until another Mac wants to pair.
    func request() async -> UUID? {
        while let event = await next("a request to pair") { if case .wantsToPair = event.step { return event.transfer } }
        return nil
    }

    /// Lets the other Mac pair and waits for the next PIN.
    func pin() async -> String? {
        while let event = await next("a PIN") {
            if case .wantsToPair = event.step { await node.answer(event.transfer, allow: true) }
            if case .showPIN(let pin) = event.step { return pin }
            if case .failed = event.step { return nil }
        }
        return nil
    }

    /// Waits until the current transfer is over.
    func end() async -> Result<[URL], FreeportError> {
        while let event = await next("the end of a transfer") {
            if case .finished(let urls) = event.step { return .success(urls) }
            if case .failed(let error) = event.step { return .failure(error) }
        }
        return .failure(.file("No end came."))
    }

    /// Waits until some bytes have moved.
    func moving() async -> UUID? {
        while let event = await next("the first bytes") {
            if case .progress = event.step { return event.transfer }
            if case .failed = event.step { return nil }
        }
        return nil
    }
}

func introduce(_ a: Mac, _ b: Mac) throws {
    try a.store.pair(Device(name: "B", key: b.store.key.publicKey.rawRepresentation))
    try b.store.pair(Device(name: "A", key: a.store.key.publicKey.rawRepresentation))
}

private func random(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, count) }
    return data
}

func connect(_ port: UInt16) async throws -> Wire {
    let wire = Wire(NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp))
    try await waiting(for: "a connection") { try await wire.open() }
    return wire
}

/// Listens on this Mac only and gives each connection to `body`.
func listen(_ body: @escaping @Sendable (Wire) async throws -> Void) async throws -> NWListener {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { connection in
        _ = Task {
            let wire = Wire(connection)
            defer { wire.close() }
            try await wire.open()
            try await body(wire)
        }
    }
    let (states, output) = AsyncStream<NWListener.State>.makeStream()
    listener.stateUpdateHandler = { output.yield($0) }
    listener.start(queue: Wire.queue)
    try await waiting(for: "a listener") { for await state in states { if case .ready = state { return } } }
    return listener
}

/// Connects as `mac` and leaves the rest to the test.
func greet(_ mac: Mac, port: UInt16) async throws -> (wire: Wire, channel: SecureChannel) {
    let wire = try await connect(port)
    return (wire, try await waiting(for: "the greeting") { try await Handshake(store: mac.store, name: "A").greet(wire, isSender: true) }.channel)
}

/// A large file made of random data, with its hash.
private func bigFile(_ mac: Mac, megabytes: Int) throws -> (URL, SHA256.Digest) {
    let url = try mac.file("big.bin", Data())
    let handle = try FileHandle(forWritingTo: url)
    var hash = SHA256()
    for _ in 0..<megabytes / 16 {
        let block = random(16 << 20)
        hash.update(data: block)
        try handle.write(contentsOf: block)
    }
    try handle.close()
    return (url, hash.finalize())
}

private func hash(_ url: URL) throws -> SHA256.Digest {
    let handle = try FileHandle(forReadingFrom: url)
    var hash = SHA256()
    while let data = try handle.read(upToCount: 16 << 20), !data.isEmpty { hash.update(data: data) }
    return hash.finalize()
}

/// Sits between two Macs and passes their messages on.
final class Relay: Sendable {
    enum Damage: CaseIterable { case none, changed, repeated, swapped, cutShort, stalled }

    private let listener: NWListener

    init(to target: UInt16, damage: Damage) async throws {
        listener = try await listen { near in
            let far = Wire(NWConnection(host: "127.0.0.1", port: .init(rawValue: target)!, using: .tcp))
            defer { far.close() }
            try await far.open()
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await Self.pass(from: near, to: far, damage) }
                group.addTask { try await Self.pass(from: far, to: near, .none) }
                try await group.next()
                if damage == .cutShort { group.cancelAll() } else { try await group.next() }
            }
        }
    }

    var port: UInt16 { listener.port!.rawValue }
    func stop() { listener.cancel() }

    private static func pass(from: Wire, to: Wire, _ damage: Damage) async throws {
        try await to.write(try await from.read(5 + 32))   // version and key
        func message() async throws -> Data {
            let header = try await from.read(5)
            return header + (try await from.read(header.prefix(4).reduce(0) { $0 << 8 | Int($1) }))
        }
        // Who it is, trust, what comes and the file's name go before: the fifth message is its first data.
        for number in 1... {
            var data = try await message()
            if number == 5 {
                switch damage {
                case .none: break
                case .changed: data[data.startIndex + 100] ^= 1
                case .repeated: try await to.write(data)
                case .swapped: try await to.write(try await message())
                case .cutShort: return
                // Both connections stay, as if a program hung.
                case .stalled: try await Task.sleep(for: .seconds(60))
                }
            }
            try await to.write(data)
        }
    }
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct TransferTests {
    @Test func pairsOnceAndSendsAFolder() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let port = try await b.node.startLocal()
        let nested = random(3_000_000)
        _ = try a.file("Trip/photos/one.bin", nested)
        _ = try a.file("Trip/empty.txt", Data())
        _ = try a.file("Trip/Ünïcode – файл 🎯.txt", Data("привет".utf8))
        let tool = try a.file("Trip/run.sh", Data("#!/bin/sh\n".utf8))
        chmod(tool.path, 0o755)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: tool.path)
        let trip = a.root.appending(path: "outbox/Trip")
        try FileManager.default.createDirectory(at: trip.appending(path: "nothing here"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: trip.appending(path: "link").path, withDestinationPath: "photos/one.bin")

        await a.node.send([trip], to: b.peer(port: port))
        a.type(await b.pin())
        #expect(try await b.end().get().map(\.lastPathComponent) == ["Trip"])
        _ = try await a.end().get()

        #expect(try b.received("Trip/photos/one.bin") == nested)
        #expect(try b.received("Trip/link") == nested)
        #expect(try b.received("Trip/empty.txt").isEmpty)
        #expect(try b.received("Trip/Ünïcode – файл 🎯.txt") == Data("привет".utf8))
        let copy = b.inboxFolder.appending(path: "Trip/run.sh").path
        #expect(FileManager.default.isExecutableFile(atPath: copy))
        #expect(try FileManager.default.attributesOfItem(atPath: copy)[.modificationDate] as? Date == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.inboxFolder.path + "/Trip/nothing here").isEmpty)

        // The second time no PIN is asked, and what is already there is kept.
        await a.node.send([trip], to: b.peer(port: port))
        _ = try await a.end().get()
        _ = try await b.end().get()
        #expect(a.asked == 1)
        #expect(b.inboxNames == ["Trip", "Trip 2"])
    }

    @Test func sendsALargeFile() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let (url, digest) = try bigFile(a, megabytes: 1024)
        let start = ContinuousClock.now
        await a.node.send([url], to: b.peer(port: port))
        _ = try await a.end().get()
        let time = ContinuousClock.now - start
        print("1 GB in \(time), \(Int(1024 / (Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18))) MB/s")
        _ = try await b.end().get()
        #expect(try hash(b.inboxFolder.appending(path: "big.bin")) == digest)
    }

    @Test func sendsManySmallFiles() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        for i in 0..<3000 { _ = try a.file("many/\(i % 30)/\(i).txt", Data("\(i)".utf8)) }
        await a.node.send([a.root.appending(path: "outbox/many")], to: b.peer(port: port))
        _ = try await b.end().get()
        #expect(try b.received("many/29/2999.txt") == Data("2999".utf8))
    }

    @Test(arguments: [true, false]) func cancelLeavesNothing(bySender: Bool) async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let (url, _) = try bigFile(a, megabytes: 1024)
        await a.node.send([url], to: b.peer(port: port))
        let one = bySender ? a : b, other = bySender ? b : a
        await one.node.cancel(try #require(await one.moving()))
        #expect(await one.end() == .failure(.cancelled))
        #expect(await other.end() == .failure(.interrupted))
        #expect(b.inboxNames.isEmpty)
        // Both still work.
        await a.node.send([try a.file("after.txt", Data("ok".utf8))], to: b.peer(port: port))
        _ = try await b.end().get()
        #expect(try b.received("after.txt") == Data("ok".utf8))
    }

    @Test func unpairingStopsWhatIsOnItsWay() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let (url, _) = try bigFile(a, megabytes: 1024)
        await a.node.send([url], to: b.peer(port: port))
        _ = try #require(await b.moving())
        try await b.node.unpair(a.store.id)
        #expect(await b.end() == .failure(.cancelled))
        #expect(await a.end() == .failure(.interrupted))
        #expect(b.inboxNames.isEmpty && b.store.paired.isEmpty)
        // From then on the person is asked again, although the other Mac still knows this one.
        await a.node.send([try a.file("after.txt", Data("ok".utf8))], to: b.peer(port: port))
        await b.node.answer(try #require(await b.request()), allow: false)
        #expect(await a.end() == .failure(.refused(FreeportError.declined.localizedDescription)))
        #expect(b.inboxNames.isEmpty)
    }

    /// Someone in between who passes everything on, but changes, repeats, swaps or withholds one message.
    @Test(arguments: Relay.Damage.allCases.filter { $0 != .stalled }) func noticesATamperedConnection(damage: Relay.Damage) async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let relay = try await Relay(to: try await b.node.startLocal(), damage: damage)
        defer { relay.stop() }
        let data = random(3 << 20)
        await a.node.send([try a.file("x.bin", data)], to: b.peer(port: relay.port))
        let end = await b.end()
        if damage == .none {
            _ = try end.get()
            #expect(try b.received("x.bin") == data)
        } else {
            #expect(end == .failure(damage == .cutShort ? .interrupted : .badData))
            #expect(b.inboxNames.isEmpty)
        }
    }

    @Test func wrongPINSendsNothing() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let port = try await b.node.startLocal()
        let url = try a.file("secret.txt", Data("secret".utf8))
        for _ in 0..<3 {
            await a.node.send([url], to: b.peer(port: port))
            let pin = try #require(await b.pin())
            let wrong = pin == "0000" ? "1111" : "0000"
            a.type(wrong, wrong, wrong)
            #expect(await a.end() == .failure(.wrongPIN))
            #expect(await b.end() == .failure(.wrongPIN))
        }
        #expect(a.store.paired.isEmpty && b.store.paired.isEmpty && b.inboxNames.isEmpty)
        // After that, guessing is paused.
        await a.node.send([url], to: b.peer(port: port))
        #expect(await a.end() == .failure(.refused(FreeportError.pairingPaused.localizedDescription)))
    }

    @Test func aTypoCanBeCorrected() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let port = try await b.node.startLocal()
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        let pin = try #require(await b.pin())
        a.type(pin == "0000" ? "1111" : "0000", pin)
        _ = try await b.end().get()
        #expect(b.inboxNames == ["x.txt"])
        #expect(a.store.isPaired(b.store.id) && b.store.isPaired(a.store.id))
    }

    @Test func closingThePINQuestionCancels() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let port = try await b.node.startLocal()
        a.type(nil)
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        _ = await b.pin()
        #expect(await a.end() == .failure(.cancelled))
        #expect(await b.end() == .failure(.interrupted))
    }

    /// Hanging up at any moment is a try like a wrong PIN: after three, pairing is paused.
    @Test(arguments: ["unanswered", "PIN shown", "one guess"]) func brokenOffTriesCount(moment: String) async throws {
        let b = try Mac("B")
        let port = try await b.node.startLocal()
        for _ in 0..<3 {
            let (wire, channel) = try await greet(try Mac("A"), port: port)   // a new identity each time does not help
            if moment == "unanswered" { _ = try #require(await b.request()) } else {
                _ = try #require(await b.pin())
                #expect(try await channel.reply().problem == nil)
                if moment == "one guess" {
                    try await channel.send(.pin, try PINExchange(pin: "0000", session: Data()).share)
                    #expect(try await channel.next(.pin).count == 64)
                }
            }
            wire.close()
            #expect(await b.end() == .failure(.interrupted))
        }
        let (wire, channel) = try await greet(try Mac("A"), port: port)
        #expect(try await channel.reply().problem == FreeportError.pairingPaused.localizedDescription)
        wire.close()
    }

    @Test func nobodyPairsWithoutAYes() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let port = try await b.node.startLocal()
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        await b.node.answer(try #require(await b.request()), allow: false)
        #expect(await a.end() == .failure(.refused(FreeportError.declined.localizedDescription)))
        #expect(await b.end() == .failure(.cancelled))
        #expect(a.asked == 0 && a.store.paired.isEmpty && b.store.paired.isEmpty && b.inboxNames.isEmpty)
        // A guess sent before the answer ends the try.
        let (wire, channel) = try await greet(a, port: port)
        _ = try #require(await b.request())
        try await channel.send(.pin, Data(count: 32))
        #expect(await b.end() == .failure(.cancelled))
        wire.close()
    }

    /// Many silent connections neither pile up nor stop Macs for good.
    @Test func silentConnectionsAreLimited() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        var wires: [Wire] = []
        for _ in 0..<40 { wires.append(try await connect(port)) }
        // Which ones get through is up to chance, but not how many.
        let refused = await withTaskGroup(of: Bool.self) { group in
            for wire in wires { group.addTask { (try? await withTimeout(.seconds(3)) { try await wire.read(5 + 32) }) == nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(refused == 24)
        wires.forEach { $0.close() }
        try await Task.sleep(for: .milliseconds(300))
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        _ = try await b.end().get()
        #expect(b.inboxNames == ["x.txt"])
    }

    @Test func marksWhatArrivesForGatekeeper() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let tool = try a.file("App.app/Contents/MacOS/App", Data("#!/bin/sh\n".utf8))
        chmod(tool.path, 0o555)
        await a.node.send([a.root.appending(path: "outbox/App.app")], to: b.peer(port: port))
        _ = try await b.end().get()
        for path in ["App.app", "App.app/Contents/MacOS/App"] {
            #expect(getxattr(b.inboxFolder.appending(path: path).path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        }
    }

    @Test func leavesOutLinksToTheOutside() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        _ = try a.file("Trip/in/a.txt", Data("a".utf8))
        let trip = a.root.appending(path: "outbox/Trip").path
        for (name, target) in [("in/good", "../in/a.txt"), ("in/absolute", "/etc/hosts"), ("in/up", "../../x"), ("in/hidden", "good/../../..")] {
            try FileManager.default.createSymbolicLink(atPath: trip + "/" + name, withDestinationPath: target)
        }
        await a.node.send([URL(filePath: trip)], to: b.peer(port: port))
        var leftOut = 0
        while let event = await a.next("the end of sending") {
            if case .leftOut(let links) = event.step { leftOut = links }
            if case .finished = event.step { break }
            if case .failed(let error) = event.step { throw error }
        }
        _ = try await b.end().get()
        #expect(leftOut == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.inboxFolder.path + "/Trip/in").sorted() == ["a.txt", "good"])
    }

    /// The receiving Mac does not rely on the sender for that.
    @Test(arguments: ["/etc/hosts", "../../x", "a/../../../x", ""]) func refusesLinksToTheOutside(target: String) async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let (wire, channel) = try await greet(a, port: port)
        try await channel.send(.begin, json: Begin(title: "x", files: 0, bytes: 0))
        _ = try await channel.reply()
        try await channel.send(.entry, json: Entry(path: "Trip", kind: .folder))
        try await channel.send(.entry, json: Entry(path: "Trip/link", kind: .link, target: target))
        #expect(try await channel.reply().problem != nil)
        wire.close()
        #expect(await b.end() == .failure(.badData))
        #expect(b.inboxNames.isEmpty)
    }

    /// An impostor cannot get files by saying that no PIN is needed.
    @Test func anImpostorGetsNothing() async throws {
        let a = try Mac("A"), b = try Mac("B"), impostor = try Mac("B")
        try introduce(a, b)
        try impostor.store.pair(Device(name: "A", key: a.store.key.publicKey.rawRepresentation))
        let port = try await impostor.node.startLocal()
        let url = try a.file("secret.txt", Data("secret".utf8))
        // It announces itself as B…
        await a.node.send([url], to: b.peer(port: port))
        #expect(await a.end() == .failure(.insecure))
        _ = await impostor.end()
        // …or as itself, claiming to be paired: then the PIN is asked.
        await a.node.send([url], to: impostor.peer(port: port))
        a.type(nil)
        _ = await impostor.pin()
        #expect(await a.end() == .failure(.cancelled))
        #expect(impostor.inboxNames.isEmpty)
    }

    @Test func saysWhyTheOtherMacRefused() async throws {
        let a = try Mac("A"), b = try Mac("B", freeSpace: 10)
        try introduce(a, b)
        let port = try await b.node.startLocal()
        await a.node.send([try a.file("x.bin", random(5000))], to: b.peer(port: port))
        #expect(await a.end() == .failure(.refused(FreeportError.noSpace.localizedDescription)))
        #expect(await b.end() == .failure(.noSpace))
        #expect(b.inboxNames.isEmpty)
    }

    /// A size that cannot be true is refused before the window hears of it.
    @Test func doesNotAnnounceWhatDoesNotFit() async throws {
        let a = try Mac("A"), b = try Mac("B", freeSpace: 10)
        try introduce(a, b)
        let (wire, channel) = try await greet(a, port: try await b.node.startLocal())
        try await channel.send(.begin, json: Begin(title: "x", files: 1, bytes: .max))
        #expect(try await channel.reply().problem == FreeportError.noSpace.localizedDescription)
        wire.close()
        var isAnnounced = false
        while let event = await b.next("the refusal") {
            if case .started = event.step { isAnnounced = true }
            if case .failed(let error) = event.step { #expect(error == .noSpace); break }
        }
        #expect(!isAnnounced)
    }

    @Test func showsOnlyPlainShortReasons() throws {
        try Reply(problem: nil).check()
        #expect(throws: FreeportError.refused("No[2Jroom")) { try Reply(problem: "No\u{1B}[2J\n\u{202E}\u{2028}room").check() }
        #expect(throws: FreeportError.refused(String(repeating: "x", count: 200))) { try Reply(problem: String(repeating: "x", count: 5000)).check() }
        #expect(throws: FreeportError.declined) { try Reply(problem: "\n").check() }
    }

    @Test func addsUpSizesOfAnyKind() {
        #expect(portion(of: [(1, 4), (2, 4)]) == 0.375)
        #expect(portion(of: [(.max, .max), (0, .max)]) == 0.5)
        #expect(portion(of: [(0, 0)]) == 1 && portion(of: []) == 1)
        #expect(portion(of: [(5, 4)]) == 1)
    }

    @Test func sameNamesBothArrive() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let urls = [try a.file("1/a.txt", Data("1".utf8)), try a.file("2/a.txt", Data("2".utf8))]
        await a.node.send(urls, to: b.peer(port: port))
        _ = try await b.end().get()
        #expect(b.inboxNames == ["a 2.txt", "a.txt"])
    }

    @Test(arguments: ["../evil", "/evil", "a/../../evil", "", ".", "a//b"]) func refusesUnsafePaths(path: String) async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let (wire, channel) = try await greet(a, port: port)
        try await channel.send(.begin, json: Begin(title: "x", files: 0, bytes: 0))
        _ = try await channel.reply()
        try await channel.send(.entry, json: Entry(path: path, kind: .folder))
        #expect(try await channel.reply().problem != nil)
        wire.close()
        #expect(await b.end() == .failure(.unsafePath(path)))
        #expect(b.inboxNames.isEmpty && !FileManager.default.fileExists(atPath: b.root.appending(path: "evil").path))
    }

    /// A link to a folder outside, then a file "through" it.
    @Test func doesNotWriteThroughLinks() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let (wire, channel) = try await greet(a, port: port)
        try await channel.send(.begin, json: Begin(title: "x", files: 1, bytes: 1))
        _ = try await channel.reply()
        try await channel.send(.entry, json: Entry(path: "out", kind: .link, target: b.root.path))
        try await channel.send(.entry, json: Entry(path: "out/evil", kind: .file, size: 1))
        _ = try? await channel.reply()
        wire.close()
        _ = await b.end()
        #expect(b.inboxNames.isEmpty && !FileManager.default.fileExists(atPath: b.root.appending(path: "evil").path))
    }

    /// Every item must lie in a folder that came in the same delivery, not in a link or in nothing.
    @Test(arguments: [Entry.Kind.link, .folder, .file]) func acceptsOnlyItemsInReceivedFolders(kind: Entry.Kind) async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        let before = try FileManager.default.contentsOfDirectory(atPath: b.root.path).sorted()
        let (wire, channel) = try await greet(a, port: port)
        try await channel.send(.begin, json: Begin(title: "T", files: 0, bytes: 0))
        _ = try await channel.reply()
        for folder in ["T", "T/d", "T/d/e"] { try await channel.send(.entry, json: Entry(path: folder, kind: .folder)) }
        try await channel.send(.entry, json: Entry(path: "T/d/e/up", kind: .link, target: "../.."))
        if kind == .link {
            try? await channel.send(.entry, json: Entry(path: "T/d/e/up/x", kind: .link, target: "../../.."))
            try? await channel.send(.entry, json: Entry(path: "T/x/outside", kind: .link, target: "a"))
        } else {
            try? await channel.send(.entry, json: Entry(path: "T/d/e/up/x", kind: kind))
        }
        try? await channel.send(.end)
        _ = try? await channel.reply()
        wire.close()
        #expect(await b.end() == .failure(.badData))
        #expect(b.inboxNames.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.root.path).sorted() == before)
    }

    @Test func removesWhatACrashLeft() throws {
        let b = try Mac("B")
        for name in [Arrivals.prefix + UUID().uuidString, "Trip", ".hidden"] {
            try FileManager.default.createDirectory(at: b.inboxFolder.appending(path: name + "/in"), withIntermediateDirectories: true)
        }
        Arrivals.clean(b.inboxFolder)
        #expect(b.inboxNames == [".hidden", "Trip"])
    }

    @Test func saysWhenFilesCannotBeWritten() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal()
        chmod(b.inboxFolder.path, 0o500)
        defer { chmod(b.inboxFolder.path, 0o700) }
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        guard case .failure(.refused) = await a.end(), case .failure(.file) = await b.end() else {
            Issue.record("Both must learn about it.")
            return
        }
        #expect(b.inboxNames.isEmpty)
    }

    /// A Mac with another version of the protocol gets nothing, not even a name.
    @Test func noticesAnotherProtocolVersion() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let (answers, output) = AsyncStream<Data?>.makeStream()
        let listener = try await listen { wire in
            defer { output.finish() }
            _ = try await wire.read(5 + 32)
            try await wire.write(Data("CTPT".utf8) + [2] + Data(repeating: 9, count: 32))
            output.yield(try? await wire.read(1))
        }
        defer { listener.cancel() }
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: try #require(listener.port).rawValue))
        #expect(await a.end() == .failure(.incompatible))
        let more = try await waiting(for: "the end of the connection") { await answers.reduce(into: [Data?]()) { $0.append($1) } }
        #expect(more == [nil], "Something was sent to it.")
    }

    /// Before the other Mac has said anything.
    @Test func saysAtOnceThatItConnects() async throws {
        let a = try Mac("A"), b = try Mac("B")
        let id = await a.node.send([try a.file("x", Data("x".utf8))], to: b.peer(port: 1))
        let first = await a.next("the first news")
        guard case .connecting = first?.step else { Issue.record("\(String(describing: first))"); return }
        // And it can be cancelled.
        await a.node.cancel(id)
        #expect(await a.end() == .failure(.cancelled))
    }

    /// The person has not typed anything yet and never will.
    @Test(arguments: [true, false]) func aPINQuestionEnds(otherLeaves: Bool) async throws {
        let patience = Node.Limits(question: .seconds(otherLeaves ? 180 : 2))
        let a = try Mac("A", limits: patience, askPIN: {
            let (never, hold) = AsyncStream<Never>.makeStream()
            // Takes no notice of being cancelled, like a window.
            await Task.detached { for await _ in never {} }.value
            _ = hold
            return nil
        }), b = try Mac("B")
        let port = try await b.node.startLocal()
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        let request = try #require(await b.request())
        await b.node.answer(request, allow: true)
        _ = try #require(await b.pin())
        // The question is open a moment later.
        try await Task.sleep(for: .milliseconds(300))
        if otherLeaves { await b.node.cancel(request) }
        #expect(await a.end() == .failure(otherLeaves ? .interrupted : .timedOut))
        #expect(await b.end() == .failure(otherLeaves ? .cancelled : .interrupted))
        #expect(a.store.paired.isEmpty && b.store.paired.isEmpty && b.inboxNames.isEmpty)
    }

    /// The other program hangs and keeps its connection.
    @Test(arguments: [true, false]) func givesUpWhenNothingMoves(bySender: Bool) async throws {
        let short = Node.Limits(silence: .seconds(1))
        let a = try Mac("A", limits: bySender ? short : .init()), b = try Mac("B", limits: bySender ? .init() : short)
        try introduce(a, b)
        let relay = try await Relay(to: try await b.node.startLocal(), damage: .stalled)
        defer { relay.stop() }
        let data = random(30 << 20)
        await a.node.send([try a.file("x.bin", data)], to: b.peer(port: relay.port))
        #expect(await (bySender ? a : b).end() == .failure(.timedOut))
        if !bySender { #expect(b.inboxNames.isEmpty) }
    }

    /// As with a disk that is connected later: nothing has to be started again.
    @Test func worksOnceTheFolderIsThere() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal(), files = FileManager.default
        try files.removeItem(at: b.inboxFolder)
        chmod(b.root.path, 0o500)
        defer { chmod(b.root.path, 0o700) }
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        #expect(await a.end() == .failure(.refused(FreeportError.noFolder.localizedDescription)))
        #expect(await b.end() == .failure(.noFolder))
        chmod(b.root.path, 0o700)
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        _ = try await b.end().get()
        #expect(b.inboxNames == ["x.txt"])
        #expect(try files.attributesOfItem(atPath: b.inboxFolder.path)[.posixPermissions] as? Int == 0o700)
    }

    /// Whoever else uses this Mac cannot look into what is arriving, wherever the folder is.
    @Test func hidesWhatIsArriving() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let (wire, channel) = try await greet(a, port: try await b.node.startLocal())
        try await channel.send(.begin, json: Begin(title: "x", files: 0, bytes: 0))
        _ = try await channel.reply()
        let name = try #require(b.inboxNames.first)
        #expect(name.hasPrefix(Arrivals.prefix))
        #expect(try FileManager.default.attributesOfItem(atPath: b.inboxFolder.path + "/" + name)[.posixPermissions] as? Int == 0o700)
        wire.close()
        #expect(await b.end() == .failure(.interrupted))
    }

    /// They would wait in memory until everything has arrived.
    @Test(arguments: [(1024, 1024, true), (1025, 1, false), (9, 1025, false)]) func limitsPathsAndLinks(path: Int, target: Int, isFine: Bool) async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let (wire, channel) = try await greet(a, port: try await b.node.startLocal())
        try await channel.send(.begin, json: Begin(title: "x", files: 0, bytes: 0))
        _ = try await channel.reply()
        try await channel.send(.entry, json: Entry(path: "T", kind: .folder))
        try await channel.send(.entry, json: Entry(path: "T/" + String(repeating: "n", count: path - 2), kind: .link, target: String(repeating: "t", count: target)))
        if isFine {
            // Not refused at once. Such a name is still too long for the disk.
            await #expect(throws: FreeportError.timedOut) { try await withTimeout(.milliseconds(500)) { try await channel.receive() } }
        } else { #expect(try await channel.reply().problem != nil) }
        wire.close()
        let end = await b.end()
        #expect(end == .failure(isFine ? .interrupted : path > 1024 ? .unsafePath("T/" + String(repeating: "n", count: 78)) : .badData))
        #expect(b.inboxNames.isEmpty)
    }

    @Test func showsOnlyPlainPaths() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let (wire, channel) = try await greet(a, port: try await b.node.startLocal())
        try await channel.send(.begin, json: Begin(title: "x", files: 0, bytes: 0))
        _ = try await channel.reply()
        try await channel.send(.entry, json: Entry(path: "../e\u{202E}v\nil", kind: .folder))
        #expect(try await channel.reply().problem == FreeportError.unsafePath("../evil").localizedDescription)
        wire.close()
        #expect(await b.end() == .failure(.unsafePath("../evil")))
    }

    @Test func anUnpairedMacStaysOutWhenTheDiskRefuses() async throws {
        let a = try Mac("A"), b = try Mac("B")
        try introduce(a, b)
        let port = try await b.node.startLocal(), folder = b.root.appending(path: "store").path
        let (url, _) = try bigFile(a, megabytes: 1024)
        await a.node.send([url], to: b.peer(port: port))
        _ = try #require(await b.moving())
        chmod(folder, 0o500)
        defer { chmod(folder, 0o700) }
        await #expect(throws: (any Error).self) { try await b.node.unpair(a.store.id) }
        #expect(await b.end() == .failure(.cancelled))
        _ = await a.end()
        // It asks, like a stranger.
        await a.node.send([try a.file("x.txt", Data("x".utf8))], to: b.peer(port: port))
        await b.node.answer(try #require(await b.request()), allow: false)
        _ = await a.end()
        // And unpairing can be tried again.
        #expect(b.store.isPaired(a.store.id))
        chmod(folder, 0o700)
        try await b.node.unpair(a.store.id)
        #expect(b.store.paired.isEmpty)
    }

    @Test func givesUpWhenNobodyAnswers() async throws {
        let a = try Mac("A"), b = try Mac("B")
        await a.node.send([try a.file("x", Data("x".utf8))], to: b.peer(port: 1))
        #expect(await a.end() == .failure(.timedOut))
    }
}

@Suite struct PINExchangeTests {
    /// Computed with an independent implementation (Python integers).
    @Test(arguments: [
        ("ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff", "1e5942dd97c756040d27755f1e5b11349cd47d796c45d07052f7e5b11541c349"),
        ("6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d", "2f69a232b3f34a8b26594e95a9a4a5934d05af6f79d8624b77cca8d266b3fd3b"),
        ("4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a", "23b305f79d025b3cb633fbe7ee41fbaf832a96b935186eaf31db1e06aa89b84c"),
        ("dbc1b4c900ffe48d575b5da5c638040125f65db0fe3e24494b76ea986457d986", "074ef62b9225b194fd56c260857cc36e88a771ec7a2df68f22e97eb90b073974"),
        ("084fed08b978af4d7d196a7446a86b58009e636b611db16211b65a9aadff29c5", "f0f03e43ca8c9c98f913ffa45a6c6fcac82e57bd370f2f6c552212f556b52722"),
    ]) func mapsToTheCurve(input: String, point: String) {
        let bytes = Data(stride(from: 0, to: 64, by: 2).map { UInt8(input.dropFirst($0).prefix(2), radix: 16)! })
        let result = Field.elligator2(bytes)
        #expect(result.map { String(format: "%02x", $0) }.joined() == point)
        #expect(Field.isOnCurve(Field(result)))
    }

    @Test func agreesOnlyOnTheSamePINAndSession() throws {
        let session = Data("one".utf8)
        func keys(_ a: String, _ b: String, _ other: Data) throws -> Bool {
            let x = try PINExchange(pin: a, session: session), y = try PINExchange(pin: b, session: other)
            return try x.key(with: y.share, senderShare: x.share, receiverShare: y.share, session: session)
                == y.key(with: x.share, senderShare: x.share, receiverShare: y.share, session: other)
        }
        #expect(try keys("1234", "1234", session))
        #expect(try !keys("1234", "1235", session))
        #expect(try !keys("1234", "1234", Data("two".utf8)))
    }

    @Test func refusesATrivialShare() throws {
        let exchange = try PINExchange(pin: "1234", session: Data())
        #expect(throws: FreeportError.insecure) {
            try exchange.key(with: Data(count: 32), senderShare: exchange.share, receiverShare: Data(count: 32), session: Data())
        }
    }
}

@Suite struct StoreTests {
    @Test func remembersPairedMacs() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "catapult-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = Curve25519.Signing.PrivateKey()
        let first = try DeviceStore(folder: folder, key: key), friend = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        try first.pair(Device(name: "Old", key: friend))
        try first.pair(Device(name: "New", key: friend))
        let second = try DeviceStore(folder: folder, key: key)
        #expect(second.id == first.id && second.paired.map(\.name) == ["New"])
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "paired.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try second.forget(Device.id(of: friend))
        #expect(try DeviceStore(folder: folder, key: key).paired.isEmpty)
    }

    @Test func aForgottenMacIsNotRememberedByItsName() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "catapult-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try DeviceStore(folder: folder, key: .init()), friend = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        try store.pair(Device(name: "Old", key: friend))
        try store.rename(Device(name: "New", key: friend))
        #expect(store.paired.map(\.name) == ["New"])
        try store.forget(Device.id(of: friend))
        #expect(throws: FreeportError.insecure) { try store.rename(Device(name: "New", key: friend)) }
        #expect(store.paired.isEmpty)
    }

    /// As version 0.1.0 wrote it. Macs stay paired after an update.
    @Test func readsTheListOfEarlierVersions() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "catapult-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = Data(0..<32)
        try Data(#"[{"name":"Mac mini","key":"\#(key.base64EncodedString())"}]"#.utf8).write(to: folder.appending(path: "paired.json"))
        #expect(try DeviceStore(folder: folder, key: .init()).paired == [Device(name: "Mac mini", key: key)])
    }

    /// As with a full disk: the list that was there stays whole.
    @Test func keepsTheListWhenItCannotBeSaved() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "catapult-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try DeviceStore(folder: folder, key: .init()), first = Device(name: "A", key: Data(count: 32))
        try store.pair(first)
        chmod(folder.path, 0o500)
        defer { chmod(folder.path, 0o700) }
        let second = Device(name: "B", key: Data(repeating: 1, count: 32))
        #expect(throws: (any Error).self) { try store.pair(second) }
        #expect(store.paired == [first] && !store.isPaired(key: second.key), "Not trusted until a restart either.")
        // Forgotten for now, and still there to try again.
        #expect(throws: (any Error).self) { try store.forget(first.id) }
        #expect(store.paired == [first] && !store.isPaired(key: first.key))
        #expect(throws: FreeportError.insecure) { try store.rename(first) }
        #expect(try DeviceStore(folder: folder, key: store.key).paired == [first])
    }

    @Test func startsWithADamagedList() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "catapult-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[{".utf8).write(to: folder.appending(path: "paired.json"))
        let store = try DeviceStore(folder: folder, key: .init())
        #expect(store.paired.isEmpty && store.wasDamaged)
        #expect(try Data(contentsOf: folder.appending(path: "paired.json.damaged")) == Data("[{".utf8))
        try store.pair(Device(name: "A", key: Data(count: 32)))
        let next = try DeviceStore(folder: folder, key: store.key)
        #expect(next.paired.count == 1 && !next.wasDamaged)
    }
}
