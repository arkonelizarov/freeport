import CryptoKit
import Foundation

/// A Mac, known by its permanent public key.
public struct Device: Codable, Hashable, Sendable {
    public var name: String
    let key: Data

    /// A short fingerprint of the key. It is also announced over Bonjour.
    public var id: String { Self.id(of: key) }

    static func id(of key: Data) -> String {
        SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// This Mac's permanent key, kept in the Keychain, and the Macs it is paired with, in a file. Unchecked is right here:
/// the lock guards the list, and the rest does not change.
public final class DeviceStore: @unchecked Sendable {
    private let lock = NSLock()
    private let file: URL
    private var devices: [Device] = []
    /// Unpaired, but the file could not be written. They stay in the list, so that it can be tried again, and are
    /// not trusted until this copy of Freeport ends.
    private var blocked = Set<Data>()
    let key: Curve25519.Signing.PrivateKey

    /// The key was made just now, so other Macs do not know this one.
    public let hasNewKey: Bool
    /// The list could not be read and was set aside, so this Mac knows no others.
    public let wasDamaged: Bool
    /// Tells this Mac from another one with the same key.
    let mark: String?

    public convenience init(folder: URL, keychainService: String, settings: any Settings, replacesUnreadableKey: Bool = false) throws {
        let mac = MacKey.thisMac()
        let (key, isNew) = try MacKey.load(service: keychainService, settings: settings, thisMac: mac, replacesUnreadable: replacesUnreadableKey)
        try self.init(folder: folder, key: key, hasNewKey: isNew, mark: mac.map { MacKey.mark(of: $0, key: key) })
    }

    init(folder: URL, key: Curve25519.Signing.PrivateKey, hasNewKey: Bool = false, mark: String? = nil) throws {
        (self.key, self.hasNewKey, self.mark) = (key, hasNewKey, mark)
        file = folder.appending(path: "paired.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.fileExists(atPath: file.path) else {
            wasDamaged = false
            return
        }
        let data = try Data(contentsOf: file)
        let known = try? JSONDecoder().decode([Device].self, from: data)
        wasDamaged = known == nil
        if let known { devices = known } else {
            // Damaged: set aside, so that Freeport still starts. The Macs need a new PIN.
            let aside = file.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: aside)   // an older one; usually there is none
            try FileManager.default.moveItem(at: file, to: aside)
        }
    }

    public var id: String { Device.id(of: key.publicKey.rawRepresentation) }
    public var paired: [Device] { lock.withLock { devices } }

    public func isPaired(_ id: String) -> Bool { paired.contains { $0.id == id } }

    /// Whether a Mac with this key is trusted.
    func isPaired(key: Data) -> Bool { lock.withLock { trusts(key) } }
    private func trusts(_ key: Data) -> Bool { !blocked.contains(key) && devices.contains { $0.key == key } }

    /// Remembers a Mac, or its new name.
    func pair(_ device: Device) throws { try remember(device) }

    /// Takes the new name of a Mac that is still paired. One that was just forgotten stays forgotten.
    func rename(_ device: Device) throws { try remember(device, onlyKnown: true) }

    private func remember(_ device: Device, onlyKnown: Bool = false) throws {
        try lock.withLock {
            if onlyKnown, !trusts(device.key) { throw FreeportError.insecure }
            if !devices.contains(device) { try save(devices.filter { $0.key != device.key } + [device]) }
            blocked.remove(device.key)
        }
    }

    public func forget(_ id: String) throws {
        try lock.withLock {
            for device in devices where device.id == id { blocked.insert(device.key) }
            try save(devices.filter { $0.id != id })
        }
    }

    /// The disk first: what it refuses does not count here either.
    private func save(_ new: [Device]) throws {
        try JSONEncoder().encode(new).write(to: file, options: .atomic)
        devices = new
        // The folder is already closed to other users, so a failure here opens nothing.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
