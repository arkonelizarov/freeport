import Darwin
import Foundation

/// One running copy of Freeport. macOS lets a second one run if it lies in another folder, say in Downloads. Both would then
/// save their list of paired Macs in the same place and undo each other's changes.
public struct Copy: Equatable, Sendable {
    public let pid: pid_t
    /// In microseconds.
    let started: UInt64

    /// Nil if the process has ended or belongs to someone else on this Mac.
    public init?(pid: pid_t) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return nil }
        self.init(pid: pid, started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }

    init(pid: pid_t, started: UInt64) {
        self.pid = pid
        self.started = started
    }

    /// Compares the start as well, because macOS gives the number of an ended process to another one some day.
    public var isRunning: Bool { Copy(pid: pid) == self }

    private func isOlder(than other: Copy) -> Bool { (started, pid) < (other.started, other.pid) }

    /// The copy that was started last stays: it is the one the person has just opened. Every copy comes to the same answer,
    /// so even of copies that start at the same moment exactly one is left.
    /// `former` are copies of the app under a former name. They always quit, whenever they were started: they would not know
    /// that this one is meant to stay.
    /// - Returns: the copies to quit, or nil if this one has to go itself.
    public func toQuit(among others: [Copy], former: [Copy] = []) -> [Copy]? {
        let others = others.filter { $0 != self }
        return others.allSatisfy { $0.isOlder(than: self) } ? others + former : nil
    }

    /// Asks all copies to quit, forces those that are still there after `patience`, and waits for them one more second.
    /// - Returns: false if one is still running even then.
    public static func quit(_ copies: [Copy], patience: Duration = .seconds(5), ask: (Copy) -> Void, force: (Copy) -> Void) -> Bool {
        func areGone(within time: Duration) -> Bool {
            let end = ContinuousClock.now + time
            while copies.contains(where: \.isRunning) {
                guard .now < end else { return false }
                usleep(20_000)
            }
            return true
        }
        copies.forEach(ask)
        if areGone(within: patience) { return true }
        copies.filter(\.isRunning).forEach(force)
        return areGone(within: .seconds(1))
    }
}
