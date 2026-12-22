import Foundation

/// What a Mac's tile shows over its name.
public struct PortalState: Equatable, Sendable {
    public var isOpen = false            // a file is held over it
    public var isActive = false          // files are on their way, or about to be
    public var progress: Double?
    public var isDone = false
    public var isHovered = false         // the pointer wakes the portal
    public var isRunning = true          // nothing moves in a closed window

    public init(isOpen: Bool = false, isActive: Bool = false, progress: Double? = nil, isDone: Bool = false, isHovered: Bool = false, isRunning: Bool = true) {
        (self.isOpen, self.isActive, self.progress, self.isDone) = (isOpen, isActive, progress, isDone)
        (self.isHovered, self.isRunning) = (isHovered, isRunning)
    }
}

/// Where everything in the portal is, and where it goes next.
public struct PortalMotion: Sendable {
    public struct Digit: Sendable {
        public let id: Int
        public var age = 0.0
        public var cell: Int?     // where it lands, known once it comes out
    }
    public static let flight = 2.7, perSecond = 9.0, cells = 20

    public private(set) var time = 0.0       // of the portal, which slows down when nothing happens
    public private(set) var file = 0.0       // 1 when the file on the left is there
    public private(set) var copy = 0.0       // 1 when the place of the file on the right is there
    public private(set) var filled = 0.0     // how much of the file on the right is there
    public private(set) var give = 0.0       // how far the portal opens
    public private(set) var face = 0.0
    public private(set) var smiling = 0.0    // seconds
    public private(set) var ending = 0.0     // seconds since the file is complete
    public private(set) var digits: [Digit] = []

    private var state: PortalState?
    private var speed = 1.0, quiet = 0.0, next = 0.0, count = 0

    public init() {}

    private var isSending: Bool { state?.progress != nil }
    private var isDone: Bool { state?.isDone == true }
    private var showsFile: Bool { state.map { $0.isOpen || $0.isActive || $0.isDone } ?? false }

    /// False if nothing is new.
    public mutating func show(_ new: PortalState, isAnimated: Bool) -> Bool {
        guard new != state else { return false }
        let old = state
        state = new
        quiet = 0
        if new.progress != nil, old?.progress == nil { (filled, ending, smiling, digits) = (0, 0, 0, []) }
        // What happened before the window opened is not played again.
        if !isAnimated || !new.isRunning || old?.isRunning != true { settle() }
        return true
    }

    /// Goes straight to how things are.
    private mutating func settle() {
        file = showsFile ? 1 : 0
        copy = isSending || isDone ? 1 : 0
        filled = isDone ? 1 : state?.progress ?? 0
        ending = isDone ? 1 : 0
        // Without motion, digits in the air still tell that something is being sent.
        let inFlight = Int(Self.flight * Self.perSecond), cell = min(Self.cells - 1, Int(filled * Double(Self.cells)))
        digits = !isSending ? [] : (0..<inFlight).map { Digit(id: $0, age: Double($0) / Self.perSecond, cell: cell) }
        face = isDone ? 1 : 0
        smiling = isDone ? 10 : 0
        give = 0
    }

    /// Moves on by `elapsed` seconds.
    public mutating func step(_ elapsed: Double) {
        func move(_ value: inout Double, to goal: Double, in seconds: Double) {
            value += max(-elapsed / seconds, min(elapsed / seconds, goal - value))
        }
        let isFinishing = isDone && ending < 0.3
        if isSending || isFinishing || state?.isActive == true || state?.isOpen == true { quiet = 0 } else { quiet += elapsed }
        let pace = quiet < 8 ? 1.0 : 0
        speed += (pace - speed) * (1 - exp(-2 * elapsed))
        time += elapsed * speed

        move(&file, to: showsFile ? 1 : 0, in: 0.45)
        move(&copy, to: isSending || isDone ? 1 : 0, in: 0.4)
        give += ((isSending ? 0.5 + 0.1 * sin(5 * time) : state?.isOpen == true ? 0.6 : 0) - give) * (1 - exp(-8 * elapsed))

        // Even a tiny file takes a moment to fly.
        let goal = isDone ? 1 : state?.progress ?? 0
        if isSending || isDone {
            if goal < filled { filled = goal } else { filled += min(goal - filled, elapsed / 1.8, max((goal - filled) * 6, 0.2) * elapsed) }
        } else if copy == 0 { filled = 0 }
        let isFlying = isSending || isDone && filled < 1
        if isFlying {
            next += elapsed * Self.perSecond
            while next >= 1 { (next, count) = (next - 1, count + 1); digits.append(Digit(id: count)) }
        }
        let cell = min(Self.cells - 1, Int(filled * Double(Self.cells)))
        for i in digits.indices {
            digits[i].age += elapsed
            if digits[i].cell == nil, digits[i].age > Self.flight * 0.5 { digits[i].cell = cell }
        }
        digits.removeAll { $0.age >= Self.flight }
        ending = isFlying ? 0 : ending + elapsed
        if ending > 0.3 { digits = [] }

        let isSmiling = isDone && ending >= 0.3
        move(&face, to: isSmiling ? 1 : 0, in: isSmiling ? 1.5 : 0.4)
        smiling = isSmiling ? smiling + elapsed : 0
    }

    /// Nothing will move until something new is shown.
    public var isAtRest: Bool {
        guard digits.isEmpty, state?.isActive != true, state?.isOpen != true, file == (showsFile ? 1 : 0), give < 0.01 else { return false }
        return isDone ? filled == 1 && face == 1 && smiling > 4 : face == 0 && copy == 0 && speed < 0.02
    }

    /// How wide the eyes are open: they blink once after the face is there.
    public var eyes: Double { max(0.05, min(1, abs(smiling - 2.6) / 0.11)) }
}
