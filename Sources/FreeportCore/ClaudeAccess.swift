import CryptoKit
import Foundation
import Security

/// Whether Claude may send files from this Mac. Off until the person turns it on in the window.
///
/// Any program of this user can change the settings, and with a forged "on" it could send files from this Mac. So turning
/// it on keeps a new random secret in the Keychain, readable only by Freeport, and the settings hold a code made from it
/// with this Mac's key. Without the key no program can make the code for a secret of its own, and an old "on" put back
/// after turning off does not fit the next secret.
public struct ClaudeAccess {
    /// Where the secret is kept: the Keychain, something made up in the tests.
    struct Secrets {
        var read: () -> Data?
        var write: (Data) -> Bool
        /// True if it is gone, also if there was none.
        var remove: () -> Bool
    }

    static let key = "claudeAccess"
    private let settings: any Settings
    private let secrets: Secrets
    private let code: SymmetricKey

    public init(store: DeviceStore, settings: any Settings, service: String) {
        self.init(macKey: store.key, settings: settings, secrets: .keychain(service: service))
    }

    init(macKey: Curve25519.Signing.PrivateKey, settings: any Settings, secrets: Secrets) {
        self.settings = settings
        self.secrets = secrets
        code = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: macKey.rawRepresentation),
                                      info: Data("Freeport Claude access".utf8), outputByteCount: 32)
    }

    /// Anything but a code that fits the secret is off: no record, an unreadable one, a locked Keychain.
    public var isOn: Bool {
        guard let recorded = settings.object(forKey: Self.key) as? Data, recorded.count == 32, let secret = secrets.read(), secret.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(recorded, authenticating: secret, using: code)
    }

    /// Only whether something is written. A process started by Claude cannot check more without the Keychain, and forging
    /// it gets nothing but a real update of Freeport.
    public static func isRecorded(_ settings: any Settings) -> Bool { (settings.object(forKey: key) as? Data)?.count == 32 }

    /// Read from the disk before every call: the person may have turned it off a moment ago in the window.
    public static func isRecorded(bundleID: String) -> Bool {
        let domain = bundleID as CFString
        guard CFPreferencesAppSynchronize(domain) else { return false }
        return (CFPreferencesCopyAppValue(key as CFString, domain) as? Data)?.count == 32
    }

    /// Throws if it is not what was asked for afterwards.
    public func set(_ isOn: Bool) throws {
        if isOn {
            _ = secrets.remove()
            let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            guard secrets.write(secret) else { throw FreeportError.file("Could not save Claude access in the Keychain.") }
            settings.set(Data(HMAC<SHA256>.authenticationCode(for: secret, using: code)), forKey: Self.key)
        } else {
            // The record first: without it access is off, even if the secret stays.
            settings.set(nil, forKey: Self.key)
            _ = secrets.remove()
        }
        guard self.isOn == isOn else {
            if isOn { _ = secrets.remove() }
            throw FreeportError.file("Could not change Claude access.")
        }
    }
}

extension ClaudeAccess.Secrets {
    /// In the login keychain, like this Mac's key, so only Freeport may read it.
    static func keychain(service: String) -> Self {
        let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "Claude access"]
        return .init(read: {
            // A locked Keychain would ask for the password. Claude's request is no reason for that.
            guard MacKey.isUnlocked() else { return nil }
            var found: CFTypeRef?
            let query = item.merging([kSecReturnData: true, (Legacy() as any NoQuestions).key: (Legacy() as any NoQuestions).value]) { $1 }
            return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
        }, write: { secret in
            SecItemAdd(item.merging([kSecValueData: secret, kSecAttrLabel: "\(Program.name) Claude access"]) { $1 } as CFDictionary, nil) == errSecSuccess
        }, remove: {
            let status = SecItemDelete(item as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        })
    }
}

private protocol NoQuestions {
    var key: CFString { get }
    var value: CFString { get }
}

/// Deprecated, but still what keeps the login keychain from asking. Called through a protocol, so that the compiler does
/// not warn every time.
private struct Legacy: NoQuestions {
    @available(macOS, deprecated: 11.0)
    var key: CFString { kSecUseAuthenticationUI }
    @available(macOS, deprecated: 11.0)
    var value: CFString { kSecUseAuthenticationUIFail }
}
