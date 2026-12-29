import Foundation

/// Until version 1.0.0 Freeport was called Catapult. The same source also makes a last Catapult, which older copies update
/// to and which then puts Freeport in its place. See `Handover`.
public enum Program {
    public static let identifier = "co.superdone.freeport"
    /// Newest first.
    public static let formerIdentifiers = ["co.superdone.catapult", "com.arkonelizarov.catapult"]
    public static let formerApp = "Catapult.app"

    public static let isFormer = Bundle.main.bundleIdentifier == formerIdentifiers[0]
    /// What people see.
    public static let name = isFormer ? "Catapult" : "Freeport"
    /// How to connect Claude. The site keeps this address.
    public static let claudeHelp = URL(string: "https://superdone.co/freeport#claude")!
}
