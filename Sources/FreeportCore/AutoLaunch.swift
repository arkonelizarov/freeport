import Foundation

/// Opening Freeport at login, as macOS sees it.
public protocol LoginItem {
    var state: LoginItemState { get }
    func turnOn() throws
    func turnOff() throws
}

public enum LoginItemState: Sendable {
    case on, off
    /// Turned off in System Settings. Only the user can turn it on again, and only there.
    case needsApproval
}

public enum AutoLaunch {
    public enum Start: Sendable {
        case turnOn, leave
        /// The former app did not write down whether it was on. Not turned on for someone who may have turned it off.
        case leaveAndTell
    }

    /// Whether the app lies where it cannot stay: on its disk image, or where macOS puts an app that is opened from
    /// Downloads. Being allowed to write there would not tell: without an administrator's rights that is not so in
    /// Applications either.
    public static func isOnReadOnlyVolume(_ app: URL) -> Bool {
        (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    /// Turned on at the very first start, and never again: after that the user decides, here or in System Settings.
    /// On a read-only volume nothing is turned on, and the first start is still to come.
    /// `act` does it. A cut before its end leaves the first start still to come too.
    public static func atStart(_ settings: any Settings, former: FormerName, isOnReadOnlyVolume: Bool, act: (Start) -> Void) {
        let start = start(settings, former: former, isOnReadOnlyVolume: isOnReadOnlyVolume)
        act(start.step)
        if start.isFirst { settings.set(true, forKey: "started") }
    }

    private static func start(_ settings: any Settings, former: FormerName, isOnReadOnlyVolume: Bool) -> (step: Start, isFirst: Bool) {
        let started = settings.object(forKey: "started"), isTurnedOnElsewhere = started as? Bool == false
        guard !isOnReadOnlyVolume, started == nil || isTurnedOnElsewhere else { return (.leave, false) }
        guard !isTurnedOnElsewhere, former.isDue else { return (.turnOn, true) }
        return switch former.autoLaunch {
        case true?: (.turnOn, true)
        case false?: (.leave, true)
        case nil: (.leaveAndTell, true)
        }
    }

    /// Call this when the user turns Auto-launch on or off. Turned on from a disk image, the login item may lead to the
    /// image, so the first start from an ordinary place has to make a new one. Turned off stays off.
    public static func remember(_ on: Bool, in settings: any Settings, isOnReadOnlyVolume: Bool) {
        if isOnReadOnlyVolume { settings.set(!on, forKey: "started") }
        // What `Handover` still had to restore is decided anew.
        settings.set(nil, forKey: "autoLaunch")
    }

    /// Returns what to tell the user when macOS refuses, or nil.
    public static func set(_ on: Bool, _ item: any LoginItem) -> String? {
        do {
            // Also before turning it on: a login item that is there already may lead to a disk image that was ejected.
            if item.state == .on { try item.turnOff() }
        } catch {
            NSLog("Freeport could not remove the login item: %@", error.localizedDescription)
            return "Could not change Auto-launch."
        }
        // What macOS does counts here, not what it reports.
        do { if on { try item.turnOn() } } catch {
            NSLog("Freeport could not turn on Auto-launch: %@", error.localizedDescription)
        }
        switch item.state {
        case .on where on, .off where !on, .needsApproval where !on: return nil
        case .needsApproval: return "Allow \(Program.name) in System Settings → General → Login Items."
        default: return "Could not change Auto-launch."
        }
    }
}
