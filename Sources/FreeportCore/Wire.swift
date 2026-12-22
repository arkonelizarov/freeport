import CryptoKit
import Foundation
import Network

/// One network connection as async calls. Cancelling the task that uses it closes it. Unchecked is right here:
/// `NWConnection` may be used from any thread, and the lock guards what changes.
final class Wire: @unchecked Sendable {
    static let queue = DispatchQueue(label: "freeport.network", qos: .userInitiated)

    private let connection: NWConnection
    private let lock = NSLock()
    private var isClosed = false
    private var lastMoved = ContinuousClock.now

    init(_ connection: NWConnection) { self.connection = connection }

    static func parameters(peerToPeer: Bool) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notice within about 20 seconds that the other Mac went to sleep or left.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 5
        tcp.connectionDropTime = 20
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = peerToPeer
        return parameters
    }

    func open() async throws {
        let once = Once()
        try await run { continuation in
            self.connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { continuation.resume() }
                case .failed, .cancelled: if once.claim() { continuation.resume(throwing: FreeportError.interrupted) }
                default: break
                }
            }
            self.connection.start(queue: Self.queue)
            // Closed before it was started: no state change would ever come.
            if self.lock.withLock({ self.isClosed }), once.claim() { continuation.resume(throwing: FreeportError.interrupted) }
        }
    }

    func close() {
        lock.withLock { isClosed = true }
        connection.cancel()
    }

    func write(_ data: Data) async throws {
        try await run { continuation in
            self.connection.send(content: data, completion: .contentProcessed { error in
                self.moved()
                if error == nil { continuation.resume() } else { continuation.resume(throwing: FreeportError.interrupted) }
            })
        }
    }

    func read(_ count: Int) async throws -> Data {
        try await run { continuation in
            self.connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                self.moved()
                if let data, data.count == count { continuation.resume(returning: data) }
                else { continuation.resume(throwing: FreeportError.interrupted) }
            }
        }
    }

    private func moved() { lock.withLock { lastMoved = .now } }

    /// Runs `body` and gives up, closing the connection, when no message has come or gone for `limit`. A program that
    /// hangs on the other Mac keeps its connection, so nothing else would end this.
    func whileMoving<T: Sendable>(limit: Duration, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        moved()
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: body)
            group.addTask {
                while true {
                    let left = limit - (.now - self.lock.withLock { self.lastMoved })
                    guard left > .zero else { throw FreeportError.timedOut }
                    try await Task.sleep(for: left)
                }
            }
            defer { group.cancelAll() }
            do { return try await group.next()! } catch is CancellationError { throw FreeportError.cancelled }
        }
    }

    private func run<T: Sendable>(_ body: (CheckedContinuation<T, any Error>) -> Void) async throws -> T {
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation(body)
            } onCancel: { close() }
        } catch {
            throw Task.isCancelled ? FreeportError.cancelled : error
        }
    }
}

/// Lets only the first one through. Unchecked is right here: the lock guards all it has.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isClaimed = false
    func claim() -> Bool { lock.withLock { defer { isClaimed = true }; return !isClaimed } }
}

/// Encrypted, numbered messages. Each direction has its own key, so nothing can be replayed, reordered or reflected.
/// One task may send while another receives. Unchecked is right here: each direction has its own counter, and only one
/// task at a time uses a direction.
final class SecureChannel: @unchecked Sendable {
    enum Kind: UInt8 { case identity = 1, trust, pin, proof, begin, entry, data, end, reply }

    static let chunk = 1 << 20
    private static let limit = chunk + 4096

    let wire: Wire
    private let sendKey, receiveKey: SymmetricKey
    private var sent: UInt64 = 0, received: UInt64 = 0

    init(_ wire: Wire, sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.wire = wire
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    func send(_ kind: Kind, _ data: Data = Data()) async throws {
        let box = try AES.GCM.seal(data, using: sendKey, nonce: Self.nonce(&sent), authenticating: [kind.rawValue])
        var frame = Data(capacity: 5 + data.count + 16)
        withUnsafeBytes(of: UInt32(data.count + 16).bigEndian) { frame.append(contentsOf: $0) }
        frame.append(kind.rawValue)
        frame.append(box.ciphertext)
        frame.append(box.tag)
        try await wire.write(frame)
    }

    func receive() async throws -> (kind: Kind, data: Data) {
        let header = [UInt8](try await wire.read(5))
        let count = header.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard (16...Self.limit).contains(count), let kind = Kind(rawValue: header[4]) else { throw FreeportError.badData }
        let frame = try await wire.read(count)
        guard let box = try? AES.GCM.SealedBox(nonce: Self.nonce(&received), ciphertext: frame.dropLast(16), tag: frame.suffix(16)),
              let data = try? AES.GCM.open(box, using: receiveKey, authenticating: [kind.rawValue]) else { throw FreeportError.badData }
        return (kind, data)
    }

    func receive(_ kind: Kind) async throws -> Data {
        let message = try await receive()
        guard message.kind == kind else { throw FreeportError.badData }
        return message.data
    }

    func send(_ kind: Kind, json value: some Encodable) async throws { try await send(kind, JSONEncoder().encode(value)) }

    func receive<T: Decodable>(_ kind: Kind, as type: T.Type) async throws -> T { try decode(type, await receive(kind)) }

    private static func nonce(_ counter: inout UInt64) throws -> AES.GCM.Nonce {
        defer { counter += 1 }
        return try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }
}

extension Task where Failure == any Error {
    /// Like `value`, but whoever waits can be cancelled, and then the task is too.
    func result() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}

func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    do { return try JSONDecoder().decode(type, from: data) } catch { throw FreeportError.badData }
}

/// Runs `body` and gives up, closing its connection, after `limit`.
func withTimeout<T: Sendable>(_ limit: Duration, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: body)
        group.addTask {
            try await Task.sleep(for: limit)
            throw FreeportError.timedOut
        }
        defer { group.cancelAll() }
        do { return try await group.next()! } catch is CancellationError { throw FreeportError.cancelled }
    }
}
