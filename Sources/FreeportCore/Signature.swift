import Foundation
import Security

/// What macOS must confirm about a downloaded app before it may replace this one.
enum Signature {
    /// Signed with the team's Developer ID, notarized by Apple, and with one of these bundle identifiers.
    static func requirement(identifier: String..., team: String) -> String {
        "anchor apple generic and (\(identifier.map { "identifier \"\($0)\"" }.joined(separator: " or "))) and certificate leaf[subject.OU] = \"\(team)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists and notarized"
    }

    /// Throws unless the app meets the requirement and every nested part is intact.
    static func check(_ app: URL, requirement text: String) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw FreeportError.file("Could not check the download.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw FreeportError.file("The download is not signed by Freeport's developer.")
        }
    }
}
