import Foundation

public enum FreeportError: LocalizedError, Equatable, Sendable {
    case interrupted, timedOut, cancelled, insecure, incompatible, wrongPIN, pairingPaused, declined, badData, nothingToSend, tooMany
    case unsafePath(String), unreadable(String), changed(String), noSpace, noFolder
    /// The other Mac does not know this one any more, and pairing was not wanted.
    case forgotten
    /// The other Mac could not take the files and says why.
    case refused(String)
    case file(String)

    public var errorDescription: String? {
        switch self {
        case .interrupted: "The connection was lost."
        case .timedOut: "The other Mac does not answer."
        case .cancelled: "Cancelled."
        case .insecure: "This is not the Mac you paired with."
        case .incompatible: "Update \(Program.name) on both Macs."
        case .wrongPIN: "Wrong PIN."
        case .pairingPaused: "Too many tries to pair. Try again later."
        case .declined: "The other Mac said no."
        case .badData: "The data arrived damaged."
        case .nothingToSend: "There is nothing to send."
        case .tooMany: "Too many files at once. Send them as a ZIP."
        case .unsafePath(let path): "Unsafe file name: \(path)"
        case .unreadable(let name): "Could not read “\(name)”."
        case .changed(let name): "“\(name)” changed while it was being sent."
        case .noSpace: "There is not enough free space."
        case .noFolder: "The folder for received files is not available."
        case .forgotten: "The other Mac no longer knows this Mac. Pair them again in \(Program.name)'s window."
        case .refused(let reason), .file(let reason): reason
        }
    }
}
