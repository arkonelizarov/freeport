import AppKit

/// Lets digits fly through the portal in the menu bar while files move. It only runs while something moves.
@MainActor final class LogoMotion {
    var onChange: (Logo.Pose) -> Void = { _ in }
    private var isMoving = false
    private var pose = Logo.Pose()
    private var timer: Timer?
    private var last = 0.0

    func move(_ moving: Bool) {
        isMoving = moving
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stop()
        } else if timer == nil, isMoving {
            last = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
                guard self != nil else { return timer.invalidate() }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = CACurrentMediaTime()
                    self.step(min(now - self.last, 0.05))
                    self.last = now
                }
            }
            // Keeps moving while a menu is open.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    /// Moves on by `elapsed` seconds. A digit takes 0.4 seconds to the place of the next one, and all appear and go in 0.3.
    func step(_ elapsed: Double) {
        pose.way = (pose.way + elapsed / 0.4).truncatingRemainder(dividingBy: 8)
        pose.digits = min(max(pose.digits + (isMoving ? 1 : -1) * elapsed / 0.3, 0), 1)
        if !isMoving, pose.digits == 0 { return stop() }
        onChange(pose)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        // Without motion the digits stand still, which also tells that something is being sent.
        pose = isMoving ? .moving : .init()
        onChange(pose)
    }
}
