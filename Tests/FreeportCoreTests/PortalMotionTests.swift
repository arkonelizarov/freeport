import Testing
@testable import FreeportCore

@Suite struct PortalMotionTests {
    private func run(_ motion: inout PortalMotion, _ seconds: Double) {
        for _ in 0..<Int(seconds * 60) { motion.step(1 / 60) }
    }
    private func show(_ state: PortalState, in motion: inout PortalMotion, isAnimated: Bool = true) { _ = motion.show(state, isAnimated: isAnimated) }

    @Test func waitsAndThenRests() {
        var motion = PortalMotion()
        show(PortalState(), in: &motion)
        run(&motion, 2)
        #expect(!motion.isAtRest)
        run(&motion, 13)
        #expect(motion.isAtRest && motion.file == 0 && motion.copy == 0)
    }

    /// The copy never claims more than has moved, however long that takes, and digits keep flying.
    @Test func keepsMovingWhileALargeFileIsSent() {
        var motion = PortalMotion()
        show(PortalState(), in: &motion)
        show(PortalState(isActive: true, progress: 0.37), in: &motion)
        run(&motion, 60)
        #expect(abs(motion.filled - 0.37) < 0.001 && motion.filled <= 0.37)
        #expect(motion.digits.count > 20 && motion.digits.count < 30)
        #expect(motion.face == 0 && !motion.isAtRest)
    }

    /// Even a file that is sent at once flies through before the portal smiles.
    @Test func showsATinyFile() {
        var motion = PortalMotion()
        show(PortalState(), in: &motion)
        show(PortalState(isActive: true, progress: 0), in: &motion)
        show(PortalState(isDone: true), in: &motion)
        run(&motion, 1)
        #expect(motion.filled < 1 && !motion.digits.isEmpty && motion.face == 0)
        run(&motion, 8)
        #expect(motion.filled == 1 && motion.digits.isEmpty && motion.face == 1 && motion.isAtRest)
    }

    @Test func clearsAfterAFailure() {
        var motion = PortalMotion()
        show(PortalState(), in: &motion)
        show(PortalState(isActive: true, progress: 0.6), in: &motion)
        run(&motion, 3)
        show(PortalState(), in: &motion)
        run(&motion, 15)
        #expect(motion.digits.isEmpty && motion.file == 0 && motion.copy == 0 && motion.filled == 0 && motion.face == 0 && motion.isAtRest)
    }

    @Test func startsAgainAfterASmile() {
        var motion = PortalMotion()
        show(PortalState(isDone: true), in: &motion)
        #expect(motion.face == 1 && motion.filled == 1)
        show(PortalState(isActive: true, progress: 0.1), in: &motion)
        run(&motion, 1)
        #expect(motion.face == 0 && motion.filled <= 0.1)
    }

    /// With Reduce Motion, and in a closed window, everything is in its place at once.
    @Test(arguments: [true, false]) func settlesWithoutMotion(isRunning: Bool) {
        var motion = PortalMotion()
        show(PortalState(isActive: true, progress: 0.5, isRunning: isRunning), in: &motion, isAnimated: !isRunning)
        #expect(motion.filled == 0.5 && motion.file == 1 && !motion.digits.isEmpty)
        #expect(motion.digits.allSatisfy { $0.cell == 10 && $0.age < PortalMotion.flight })
        show(PortalState(isDone: true, isRunning: isRunning), in: &motion, isAnimated: !isRunning)
        #expect(motion.face == 1 && motion.filled == 1 && motion.digits.isEmpty && motion.isAtRest)
    }
}
