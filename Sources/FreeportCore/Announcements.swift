/// What VoiceOver says by itself, so that nobody has to look for what has changed in the window.
public struct Announcements {
    private var told: [String] = []

    public init() {}

    /// What is new in `current`, the list of all that is true now. The same thing is said again only after it was gone.
    /// With the window closed nothing is said; what is still true when it opens is said then.
    public mutating func next(_ current: [String], isWindowOpen: Bool) -> String? {
        let new = isWindowOpen ? current.filter { !told.contains($0) } : []
        told = isWindowOpen ? current : told.filter(current.contains)
        return new.isEmpty ? nil : new.joined(separator: "\n")
    }
}
