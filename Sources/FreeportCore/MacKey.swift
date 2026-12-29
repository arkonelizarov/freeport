import CryptoKit
import Foundation
import IOKit
import Security

/// This Mac's permanent key, in the login keychain.
public enum MacKey {
    /// What to do with a key that is there.
    enum Step { case keep, mark, replace }

    /// Moving to a new Mac takes the key along, and then both would be the same Mac to others. So the setting "mac" says
    /// which Mac the key was made for. Versions before 1.0.0 did not write that down: their key stays and is marked.
    static func step(madeFor: String?, thisMac: String?) -> Step {
        guard let thisMac else { return .keep }
        return madeFor == nil ? .mark : madeFor == thisMac ? .keep : .replace
    }

    /// A fingerprint of this Mac's hardware. nil if macOS does not tell.
    static func thisMac() -> String? {
        let mac = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard mac != 0 else { return nil }
        defer { IOObjectRelease(mac) }
        let id = IORegistryEntryCreateCFProperty(mac, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        return id.map { fingerprint("Catapult on " + $0, length: 16) }
    }

    /// Announced next to the id. Says nothing about the Mac, only that it is another one.
    static func mark(of mac: String, key: Curve25519.Signing.PrivateKey) -> String {
        fingerprint(mac + Device.id(of: key.publicKey.rawRepresentation), length: 8)
    }

    private static func fingerprint(_ text: String, length: Int) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(length).map { String(format: "%02x", $0) }.joined()
    }

    /// Of two Macs with the same key only one takes a new one, so that others still know the other.
    static func givesWay(_ own: String?, to other: String?) -> Bool {
        guard let own, let other, other.utf8.count == own.utf8.count else { return false }
        return other < own
    }

    /// The key was moved here before version 1.0.0. The next start of the network makes a new one. Anyone on the network
    /// could claim to have the same key, so this happens at most once, and never for a key made since: false then.
    public static func replaceAfterMove(_ settings: any Settings) -> Bool {
        guard settings.object(forKey: "mayHaveTwin") as? Bool == true else { return false }
        settings.set("moved", forKey: "mac")
        settings.set(nil, forKey: "mayHaveTwin")
        return true
    }

    /// Makes a new key if there is none, or if it belongs to another Mac. `replacesUnreadable` also replaces one that
    /// this app may not read: an app with a former name may have left one that is of no use. `keychain` is for trying this out
    /// elsewhere.
    static func load(service: String, settings: any Settings, thisMac: String?, replacesUnreadable: Bool = false,
                     in keychain: SecKeychain? = nil) throws -> (key: Curve25519.Signing.PrivateKey, isNew: Bool) {
        let step = step(madeFor: settings.object(forKey: "mac") as? String, thisMac: thisMac)
        let item = item(service, in: keychain)
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: step != .replace]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) {
            if step == .mark {
                settings.set(thisMac, forKey: "mac")
                settings.set(true, forKey: "mayHaveTwin")
            }
            return (key, false)
        }
        // Otherwise only a missing key or that of another Mac is replaced, because a new one means pairing every Mac
        // again. A locked keychain also refuses, but that passes.
        if status != errSecItemNotFound {
            guard step == .replace || replacesUnreadable, (Legacy() as any LockReader).isUnlocked(keychain), SecItemDelete(item as CFDictionary) == errSecSuccess else {
                throw FreeportError.file("\(Program.name) could not read its key from the Keychain.")
            }
        }
        let key = Curve25519.Signing.PrivateKey()
        var new = self.item(service, in: nil).merging([kSecValueData: key.rawRepresentation, kSecAttrLabel: service]) { $1 }
        if let keychain { new[kSecUseKeychain] = keychain }
        guard SecItemAdd(new as CFDictionary, nil) == errSecSuccess else { throw FreeportError.file("\(Program.name) could not save its key in the Keychain.") }
        settings.set(thisMac, forKey: "mac")
        settings.set(nil, forKey: "mayHaveTwin")
        return (key, true)
    }

    /// Does not read it, so macOS has nothing to ask. False if it could not be removed.
    @discardableResult
    public static func remove(service: String, in keychain: SecKeychain? = nil) -> Bool {
        SecItemDelete(item(service, in: keychain) as CFDictionary) == errSecSuccess
    }

    /// Whether reading would not ask for the password.
    static func isUnlocked(_ keychain: SecKeychain? = nil) -> Bool { (Legacy() as any LockReader).isUnlocked(keychain) }

    private static func item(_ service: String, in keychain: SecKeychain?) -> [CFString: Any] {
        var item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "This Mac"]
        if let keychain { item[kSecMatchSearchList] = [keychain] }
        return item
    }
}

private protocol LockReader { func isUnlocked(_ keychain: SecKeychain?) -> Bool }

/// Deprecated, but nothing else tells a locked login keychain from a refusal. Called through a protocol, so that the
/// compiler does not warn every time.
private struct Legacy: LockReader {
    @available(macOS, deprecated: 10.10)
    func isUnlocked(_ keychain: SecKeychain?) -> Bool {
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(keychain, &status) == errSecSuccess && status & kSecUnlockStateStatus != 0
    }
}
