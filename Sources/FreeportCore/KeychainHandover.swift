import Foundation
import Security

/// To macOS Freeport is another app than Catapult, and may not read this Mac's key. So Catapult leaves it a second Keychain
/// item that both may read. Without it every Mac would have to be paired again.
struct KeychainHandover: Handover.Key {
    private let old = Program.formerIdentifiers[0], new = Program.identifier

    private func item(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "This Mac"]
    }

    private func key(_ service: String) -> Data? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item(service).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        return status == errSecSuccess ? found as? Data : nil
    }

    /// Does not read it, so macOS has nothing to ask. If the Keychain does not tell, it counts as there.
    var exists: Bool { SecItemCopyMatching(item(new) as CFDictionary, nil) != errSecItemNotFound }

    func remove() throws { guard SecItemDelete(item(new) as CFDictionary) == errSecSuccess else { throw problem } }

    /// `app` must have been verified: it gets to read the key.
    func leave(readableBy app: URL) throws {
        guard let key = key(old), let access = (Legacy() as any AccessMaker).access(for: app, label: new) else { throw problem }
        let copy = item(new).merging([kSecAttrLabel: new, kSecValueData: key, kSecAttrAccess: access]) { $1 }
        guard SecItemAdd(copy as CFDictionary, nil) == errSecSuccess, self.key(new) == key else { throw problem }
    }

    private var problem: FreeportError { .file("The key could not be left for Freeport.") }
}

private protocol AccessMaker { func access(for app: URL, label: String) -> SecAccess? }

/// These calls are deprecated, but nothing else can say which apps may read an item of the login keychain.
/// Called through a protocol, so that the compiler does not warn every time.
private struct Legacy: AccessMaker {
    @available(macOS, deprecated: 10.15)
    func access(for app: URL, label: String) -> SecAccess? {
        var me: SecTrustedApplication?, other: SecTrustedApplication?, access: SecAccess?
        guard SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me,
              SecTrustedApplicationCreateFromPath(app.path, &other) == errSecSuccess, let other,
              SecAccessCreate(label as CFString, [me, other] as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }
}
