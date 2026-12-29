import Foundation
import Network

/// Another Mac on the network with Freeport open.
public struct Peer: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    let endpoint: NWEndpoint

    public init(id: String, name: String, host: String = "127.0.0.1", port: UInt16 = 0) {
        self.init(id: id, name: name, endpoint: .hostPort(host: .init(host), port: .init(rawValue: port)!))
    }

    init(id: String, name: String, endpoint: NWEndpoint) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
    }
}

/// Something happened to a transfer.
public struct TransferEvent: Sendable {
    public enum Step: Sendable {
        /// The first thing that is sent about an outgoing transfer.
        case connecting
        /// The other Mac wants to pair: ask the person here, then call `answer`.
        case wantsToPair
        /// The person at the other Mac is asked.
        case waiting
        /// So many links lead outside the folder and are not sent.
        case leftOut(links: Int)
        /// Show this PIN until the next event of this transfer.
        case showPIN(String)
        case paired
        case started(title: String, files: Int, bytes: Int64)
        case progress(Int64)
        case finished([URL])
        case failed(FreeportError)
    }

    public let transfer: UUID
    public let peerID: String
    public let peerName: String
    public let isIncoming: Bool
    public let step: Step
}

/// This Mac on the network: finds the others, sends to them and receives from them.
public actor Node {
    /// From the time when Freeport was called Catapult, like the texts in `Handshake`, `PINExchange` and `MacKey`. Nobody sees
    /// them, and with other ones old and new versions would not find and know each other.
    public static let service = "_catapult._tcp"

    public enum Discovery: Sendable {
        case peers([Peer]), notAllowed
        /// Another Mac has the same key, and this one is to take a new one.
        case twin
    }

    /// How long to wait for what may never come.
    struct Limits: Sendable {
        /// For the person at either Mac, while pairing.
        var question = Duration.seconds(180)
        /// For anything to move. Long, because the other Mac may first have to get a file from iCloud.
        var silence = Duration.seconds(600)
    }

    /// Each stream is for one reader.
    public nonisolated let events: AsyncStream<TransferEvent>
    public nonisolated let discovery: AsyncStream<Discovery>
    private let emit: AsyncStream<TransferEvent>.Continuation
    private let emitDiscovery: AsyncStream<Discovery>.Continuation

    private let store: DeviceStore
    private let name: String
    private let inbox: @Sendable () -> Arrivals
    private let limits: Limits
    private let askPIN: @Sendable (_ peer: Device, _ attempt: Int) async -> String?

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var tasks: [UUID: (peerID: String, task: Task<Void, Never>)] = [:]
    private var questions: [UUID: AsyncThrowingStream<Bool, any Error>.Continuation] = [:]
    private static let maxStrangers = 16
    /// Connections that have not yet shown who they are.
    private var strangers = 0
    private var isPairing = false
    private var isStopped = false
    private var failedPairings = 0
    private var pairingPausedUntil = ContinuousClock.now

    public init(store: DeviceStore, name: String, folder: @escaping @Sendable () -> URL,
                askPIN: @escaping @Sendable (_ peer: Device, _ attempt: Int) async -> String?) {
        self.init(store: store, name: name, inbox: { Arrivals(folder: folder()) }, askPIN: askPIN)
    }

    init(store: DeviceStore, name: String, inbox: @escaping @Sendable () -> Arrivals, limits: Limits = .init(),
         askPIN: @escaping @Sendable (_ peer: Device, _ attempt: Int) async -> String?) {
        self.store = store
        self.name = name
        self.inbox = inbox
        self.limits = limits
        self.askPIN = askPIN
        (events, emit) = AsyncStream.makeStream()
        (discovery, emitDiscovery) = AsyncStream.makeStream()
    }

    // MARK: - Network

    /// Starts receiving and looking for other Macs. Starts again by itself if the network drops it.
    public func start() {
        Arrivals.clean(inbox().folder)
        startListener()
        startBrowser()
    }

    private func startListener() {
        guard !isStopped else { return }
        listener?.cancel()
        guard let listener = try? NWListener(using: Wire.parameters(peerToPeer: true)) else { return retry { await $0.startListener() } }
        var record = ["id": store.id]
        if let mark = store.mark { record["mac"] = mark }
        listener.service = .init(name: name, type: Self.service, txtRecord: NWTXTRecord(record))
        listener.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection) } }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { await self?.retry { await $0.startListener() } } }
        }
        listener.start(queue: Wire.queue)
        self.listener = listener
    }

    private func startBrowser() {
        guard !isStopped else { return }
        browser?.cancel()
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: nil), using: parameters)
        let ownID = store.id, ownMark = store.mark, output = emitDiscovery
        browser.browseResultsChangedHandler = { results, _ in
            var peers: [String: Peer] = [:]
            for result in results {
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      let id = record["id"] else { continue }
                guard id != ownID else {
                    if MacKey.givesWay(ownMark, to: record["mac"]) { output.yield(.twin) }
                    continue
                }
                peers[id] = Peer(id: id, name: Handshake.clean(name), endpoint: result.endpoint)
            }
            output.yield(.peers(peers.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }))
        }
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .waiting(.dns(let code)) where code == -65570: output.yield(.notAllowed)   // kDNSServiceErr_PolicyDenied
            case .failed: Task { await self?.retry { await $0.startBrowser() } }
            default: break
            }
        }
        browser.start(queue: Wire.queue)
        self.browser = browser
    }

    private func retry(_ action: @escaping @Sendable (Node) async -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))   // never cancelled
            if let self { await action(self) }
        }
    }

    /// Receives on this Mac only, without Bonjour. For tests.
    func startLocal() async throws -> UInt16 {
        let parameters = Wire.parameters(peerToPeer: false)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection) } }
        self.listener = listener
        let (states, output) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { output.yield($0) }
        listener.start(queue: Wire.queue)
        return try await withTimeout(.seconds(10)) {
            for await state in states {
                if case .ready = state { return listener.port!.rawValue }
                if case .failed(let error) = state { throw error }
            }
            throw FreeportError.interrupted
        }
    }

    /// For good. Nothing more comes from `events` and `discovery`.
    public func stop() {
        isStopped = true
        emit.finish()
        emitDiscovery.finish()
        listener?.cancel()
        browser?.cancel()
        tasks.values.forEach { $0.task.cancel() }
    }

    // MARK: - Transfers

    /// Follow it in `events`.
    @discardableResult
    public func send(_ urls: [URL], to peer: Peer) -> UUID { send({ try Outbox(urls) }, to: peer) }

    /// `mayPair` false: a Mac that no longer knows this one is not asked to pair, it only fails with `.forgotten`.
    /// `mayStart` is asked once more right before the first file goes, and stops it by throwing.
    @discardableResult
    public func send(_ list: @escaping @Sendable () throws -> Outbox, to peer: Peer, mayPair: Bool = true,
                     mayStart: (@Sendable () async throws -> Void)? = nil) -> UUID {
        let id = UUID()
        run(id, peer.id, peer.name, isIncoming: false) { [store, name, limits, askPIN] report in
            // At once: listing a large folder or waking the other Mac takes a while.
            report(.connecting)
            let wire = Wire(NWConnection(to: peer.endpoint, using: Wire.parameters(peerToPeer: true)))
            defer { wire.close() }
            // Listed before connecting, so that an unreadable file shows up at once.
            let outbox = try list()
            let handshake = Handshake(store: store, name: name)
            let greeting = try await withTimeout(.seconds(12)) {
                try await wire.open()
                return try await handshake.greet(wire, isSender: true)
            }
            guard greeting.peer.id == peer.id else { throw FreeportError.insecure }
            guard mayPair || !greeting.needsPIN else { throw FreeportError.forgotten }
            if greeting.needsPIN {
                // The person at the other Mac answers first.
                report(.waiting)
                try await withTimeout(limits.question) { try await greeting.channel.receive(.reply, as: Reply.self) }.check()
                try await withTimeout(limits.question) { try await handshake.enterPIN(greeting, ask: askPIN) }
                report(.paired)
            } else { try store.rename(greeting.peer) }
            try await mayStart?()
            if outbox.leftOut > 0 { report(.leftOut(links: outbox.leftOut)) }
            report(.started(title: outbox.begin.title, files: outbox.begin.files, bytes: outbox.begin.bytes))
            let meter = Meter(total: outbox.begin.bytes) { report(.progress($0)) }
            try await wire.whileMoving(limit: limits.silence) { try await outbox.send(over: greeting.channel) { meter.update($0) } }
            return []
        }
        return id
    }

    private func accept(_ connection: NWConnection) async {
        let wire = Wire(connection)
        // Strangers get only so many connections at once.
        guard strangers < Self.maxStrangers else { return wire.close() }
        strangers += 1
        let handshake = Handshake(store: store, name: name)
        // Silent until the other side has shown who it is.
        guard let greeting = try? await withTimeout(.seconds(12), {
            try await wire.open()
            return try await handshake.greet(wire, isSender: false)
        }) else {
            strangers -= 1
            return wire.close()
        }
        // Nothing appears on this Mac while pairing is paused.
        guard !greeting.needsPIN || beginPairing() else {
            // If it has already left, it needs no answer.
            try? await withTimeout(.seconds(5)) {
                try await greeting.channel.send(.reply, json: Reply(problem: FreeportError.pairingPaused.localizedDescription))
                _ = try await greeting.channel.receive()
            }
            strangers -= 1
            return wire.close()
        }
        strangers -= 1

        let id = UUID()
        run(id, greeting.peer.id, greeting.peer.name, isIncoming: true) { [store, inbox, limits] report in
            defer { wire.close() }
            let channel = greeting.channel
            if greeting.needsPIN {
                do { try await self.pair(id, greeting, handshake, report) } catch {
                    // However it ended: broken off, refused or wrong, it was a try.
                    await self.endPairing(succeeded: false)
                    throw error
                }
                await self.endPairing(succeeded: true)
                report(.paired)
            } else { try store.rename(greeting.peer) }
            let meter = Meter { report(.progress($0)) }
            return try await wire.whileMoving(limit: limits.silence) {
                try await inbox().receive(from: channel, began: {
                    meter.total = $0.bytes
                    report(.started(title: Handshake.clean($0.title), files: $0.files, bytes: $0.bytes))
                }, progress: { meter.update($0) })
            }
        }
    }

    /// Asks the person at this Mac first. Only then is there a PIN to try.
    private func pair(_ id: UUID, _ greeting: Handshake.Greeting, _ handshake: Handshake,
                      _ report: @escaping @Sendable (TransferEvent.Step) -> Void) async throws {
        let channel = greeting.channel
        let (answers, answer) = AsyncThrowingStream<Bool, any Error>.makeStream()
        questions[id] = answer
        defer { questions[id] = nil }
        // Listens from the start, to notice if the other side leaves while the question is open.
        let first = Task {
            do {
                let share = try await channel.receive(.pin)
                answer.finish()   // nothing is due before the answer; after it, this does nothing
                return share
            } catch {
                answer.finish(throwing: error)
                throw error
            }
        }
        defer { first.cancel() }
        report(.wantsToPair)
        try await withTimeout(limits.question) {
            guard let isAllowed = try await answers.first(where: { _ in true }) else { throw FreeportError.cancelled }
            guard isAllowed else {
                try await channel.send(.reply, json: Reply(problem: FreeportError.declined.localizedDescription))
                // Until the other Mac has seen it and hangs up.
                _ = try? await withTimeout(.seconds(5)) { try await first.result() }
                throw FreeportError.cancelled
            }
            let pin = Handshake.newPIN()
            report(.showPIN(pin))
            try await channel.send(.reply, json: Reply(problem: nil))
            try await handshake.checkPIN(greeting, pin: pin, first: first)
        }
    }

    /// The answer to `.wantsToPair`.
    public func answer(_ transfer: UUID, allow: Bool) { questions[transfer]?.yield(allow) }

    public func cancel(_ transfer: UUID) { tasks[transfer]?.task.cancel() }

    /// Forgets a Mac at once: what is on its way to or from it stops too.
    public func unpair(_ peerID: String) throws {
        defer { for running in tasks.values where running.peerID == peerID { running.task.cancel() } }
        try store.forget(peerID)
    }

    private func run(_ id: UUID, _ peerID: String, _ peerName: String, isIncoming: Bool,
                     _ body: @escaping @Sendable (_ report: @escaping @Sendable (TransferEvent.Step) -> Void) async throws -> [URL]) {
        let emit = emit
        let report: @Sendable (TransferEvent.Step) -> Void = {
            emit.yield(TransferEvent(transfer: id, peerID: peerID, peerName: peerName, isIncoming: isIncoming, step: $0))
        }
        tasks[id] = (peerID, Task {
            // The Mac does not fall asleep in the middle of a transfer.
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sending files between Macs")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do { report(.finished(try await body(report))) } catch {
                report(.failed(Task.isCancelled ? .cancelled : error as? FreeportError ?? .file(error.localizedDescription)))
            }
            tasks[id] = nil
        })
    }

    // MARK: - Pairing

    /// One at a time. After three tries in a row that did not end in pairing there is a pause: a minute at first,
    /// then twice as long each time, up to an hour. So PINs cannot be guessed, however the tries are broken off.
    private func beginPairing() -> Bool {
        guard !isPairing, ContinuousClock.now >= pairingPausedUntil else { return false }
        isPairing = true
        return true
    }

    private func endPairing(succeeded: Bool) {
        isPairing = false
        guard !succeeded else { return (failedPairings = 0) }
        failedPairings += 1
        if failedPairings.isMultiple(of: 3) {
            pairingPausedUntil = .now + .seconds(min(60 << min(failedPairings / 3 - 1, 6), 3600))
        }
    }
}

/// Passes on progress at most 20 times a second, and always the end. Unchecked is right here: only the one task that
/// moves the files uses it, one call after another.
private final class Meter: @unchecked Sendable {
    var total: Int64
    private var last = ContinuousClock.now - .seconds(1)
    private let report: @Sendable (Int64) -> Void

    init(total: Int64 = 0, report: @escaping @Sendable (Int64) -> Void) {
        self.total = total
        self.report = report
    }

    func update(_ bytes: Int64) {
        let now = ContinuousClock.now
        guard bytes >= total || now - last > .milliseconds(50) else { return }
        last = now
        report(bytes)
    }
}
