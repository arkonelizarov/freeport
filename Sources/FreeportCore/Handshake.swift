import CryptoKit
import Foundation

/// Sets up the encrypted channel and makes sure each side talks to a Mac it is paired with.
struct Handshake {
    static let maxTries = 3
    private static let hello = Data("CTPT".utf8) + [1]   // the last byte is the protocol version

    private struct Identity: Codable { let key, signature: Data; let name: String }
    private struct Trust: Codable { let isPaired: Bool }

    let store: DeviceStore
    let name: String

    struct Greeting: Sendable {
        let channel: SecureChannel
        let peer: Device
        /// Unique to this connection and the same on both sides, unless someone sits in between.
        let session: Data
        let needsPIN: Bool
    }

    /// Fresh keys for this connection, then each side signs them with its permanent key.
    func greet(_ wire: Wire, isSender: Bool) async throws -> Greeting {
        let mine = Curve25519.KeyAgreement.PrivateKey()
        let myShare = mine.publicKey.rawRepresentation
        try await wire.write(Self.hello + myShare)
        let answer = try await wire.read(Self.hello.count + 32)
        guard answer.prefix(Self.hello.count) == Self.hello else { throw FreeportError.incompatible }
        let peerShare = Data(answer.suffix(32))
        guard let peerKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerShare),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: peerKey) else { throw FreeportError.insecure }

        let shares = isSender ? myShare + peerShare : peerShare + myShare
        let session = Data(SHA256.hash(data: Self.hello + shares))
        func key(_ use: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: session, sharedInfo: Data(use.utf8), outputByteCount: 32)
        }
        let up = key("catapult sender"), down = key("catapult receiver")
        let channel = SecureChannel(wire, sendKey: isSender ? up : down, receiveKey: isSender ? down : up)

        func statement(bySender: Bool) -> Data { Data((bySender ? "catapult sender:" : "catapult receiver:").utf8) + session }
        let publicKey = store.key.publicKey.rawRepresentation
        try await channel.send(.identity, json: Identity(key: publicKey, signature: store.key.signature(for: statement(bySender: isSender)), name: name))
        let identity = try await channel.receive(.identity, as: Identity.self)
        guard identity.key != publicKey, let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: identity.key),
              signer.isValidSignature(identity.signature, for: statement(bySender: !isSender)) else { throw FreeportError.insecure }
        let peer = Device(name: Self.clean(identity.name), key: identity.key)

        // Both must know each other. If either does not, the PIN is needed: nobody can talk their way around it.
        let isPaired = store.isPaired(key: peer.key)
        try await channel.send(.trust, json: Trust(isPaired: isPaired))
        let peerTrust = try await channel.receive(.trust, as: Trust.self)
        return Greeting(channel: channel, peer: peer, session: session, needsPIN: !(isPaired && peerTrust.isPaired))
    }

    /// The sending Mac asks its user for the PIN that the receiving Mac shows.
    func enterPIN(_ greeting: Greeting, ask: @escaping @Sendable (_ peer: Device, _ attempt: Int) async -> String?) async throws {
        let channel = greeting.channel
        for attempt in 1...Self.maxTries {
            // Listens already while the person types, to notice if the other Mac leaves: its PIN is of no use then.
            let next = Task { try await channel.receive(.pin) }
            defer { next.cancel() }
            guard let pin = try await Self.answer(to: { await ask(greeting.peer, attempt) }, while: next) else { throw FreeportError.cancelled }
            let exchange = try PINExchange(pin: pin, session: greeting.session)
            try await channel.send(.pin, exchange.share)
            let answer = try await next.result()
            guard answer.count == 64 else { throw FreeportError.badData }
            let share = Data(answer.prefix(32))
            let key = try exchange.key(with: share, senderShare: exchange.share, receiverShare: share, session: greeting.session)
            if HMAC<SHA256>.isValidAuthenticationCode(answer.suffix(32), authenticating: Data("receiver".utf8), using: key) {
                try await channel.send(.proof, Data(HMAC<SHA256>.authenticationCode(for: Data("sender".utf8), using: key)))
                return try store.pair(greeting.peer)
            }
            try await channel.send(.proof)   // empty: wrong PIN, try again
        }
        throw FreeportError.wrongPIN
    }

    /// What the person answers, unless `message`, which is not due before, fails or comes first. Does not wait for the
    /// person after that, or when cancelled.
    private static func answer(to question: @escaping @Sendable () async -> String?, while message: Task<Data, any Error>) async throws -> String? {
        let (answers, answer) = AsyncThrowingStream<String?, any Error>.makeStream()
        let asking = Task {
            answer.yield(await question())
            answer.finish()
        }
        let watching = Task {
            do {
                _ = try await message.value
                answer.finish(throwing: FreeportError.badData)
            } catch { answer.finish(throwing: error) }
        }
        defer {
            asking.cancel()
            watching.cancel()
        }
        for try await pin in answers { return pin }
        throw FreeportError.cancelled
    }

    /// The receiving Mac shows a PIN made for this connection only. `first` is the other side's first message.
    func checkPIN(_ greeting: Greeting, pin: String, first: Task<Data, any Error>) async throws {
        let channel = greeting.channel
        for attempt in 1...Self.maxTries {
            let share = attempt == 1 ? try await first.result() : try await channel.receive(.pin)
            let exchange = try PINExchange(pin: pin, session: greeting.session)
            let key = try exchange.key(with: share, senderShare: share, receiverShare: exchange.share, session: greeting.session)
            try await channel.send(.pin, exchange.share + Data(HMAC<SHA256>.authenticationCode(for: Data("receiver".utf8), using: key)))
            let proof = try await channel.receive(.proof)
            if proof.isEmpty { continue }
            guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data("sender".utf8), using: key) else { break }
            return try store.pair(greeting.peer)
        }
        throw FreeportError.wrongPIN
    }

    static func newPIN() -> String { String(format: "%04d", Int.random(in: 0...9999)) }

    /// Names come from the other Mac: one short line, no control characters.
    static func clean(_ name: String) -> String {
        let line = shown(name, limit: 60)
        return line.isEmpty ? "Mac" : line
    }

    /// Text from another Mac, made safe to show: no control characters, no new lines, and not longer than `limit`.
    static func shown(_ text: String, limit: Int) -> String {
        let unwanted = CharacterSet.controlCharacters.union(.newlines)
        return String(String.UnicodeScalarView(text.unicodeScalars.lazy.filter { !unwanted.contains($0) }.prefix(limit)))
    }
}
