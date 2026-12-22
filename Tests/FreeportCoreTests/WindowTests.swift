import CoreGraphics
import Testing
@testable import FreeportCore

@Suite struct WindowPlaceTests {
    private let size = CGSize(width: 290, height: 400)
    private let main = WindowPlace.Screen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 70, width: 1440, height: 800))
    private let left = WindowPlace.Screen(frame: CGRect(x: -1000, y: 100, width: 1000, height: 700), visible: CGRect(x: -1000, y: 100, width: 1000, height: 675))
    private let corner = CGRect(x: 1142, y: 464, width: 290, height: 400)

    @Test func hangsUnderTheIcon() {
        let icon = CGRect(x: 1000, y: 870, width: 30, height: 30)
        #expect(WindowPlace.frame(of: size, under: icon, in: [main, left]) == CGRect(x: 870, y: 464, width: 290, height: 400))
        // Near an edge it moves inside, on the screen where the icon is.
        #expect(WindowPlace.frame(of: size, under: CGRect(x: 1400, y: 870, width: 30, height: 30), in: [main, left])?.maxX == 1432)
        let other = WindowPlace.frame(of: size, under: CGRect(x: -990, y: 775, width: 30, height: 25), in: [main, left])
        #expect(other == CGRect(x: -992, y: 369, width: 290, height: 400))
    }

    @Test func aMenuBarThatHidesItselfStillHoldsTheIcon() {
        let whole = WindowPlace.Screen(frame: main.frame, visible: main.frame)
        #expect(WindowPlace.frame(of: size, under: CGRect(x: 1000, y: 876, width: 30, height: 24), in: [whole]) == CGRect(x: 870, y: 470, width: 290, height: 400))
        // Hidden above the screen at this moment.
        #expect(WindowPlace.frame(of: size, under: CGRect(x: 1000, y: 901, width: 30, height: 24), in: [whole])?.maxX == 1432)
    }

    @Test func goesToTheCornerOfTheMainScreenWithoutAnIcon() {
        let hidden = [nil, .zero, CGRect(x: 1000, y: 870, width: 0, height: 0), CGRect(x: 0, y: 0, width: 30, height: 30),
                      CGRect(x: -5000, y: 870, width: 30, height: 30), CGRect(x: 1000, y: 2000, width: 30, height: 30)] as [CGRect?]
        for icon in hidden {
            #expect(WindowPlace.screen(of: icon, in: [main, left]) == nil)
            #expect(WindowPlace.frame(of: size, under: icon, in: [main, left]) == corner, "\(String(describing: icon))")
        }
        #expect(WindowPlace.frame(of: size, under: nil, in: []) == nil)
    }

    @Test func staysInsideTheScreenAndKeepsItsTop() throws {
        for icon in [nil, CGRect(x: 1425, y: 870, width: 30, height: 30), CGRect(x: 5, y: 870, width: 30, height: 30)] as [CGRect?] {
            for height in stride(from: 50.0, through: 790, by: 20) {
                let frame = try #require(WindowPlace.frame(of: CGSize(width: 290, height: height), under: icon, in: [main]))
                #expect(main.visible.contains(frame), "\(frame)")
                #expect(frame.maxY == 864)
            }
        }
    }
}

@Suite struct AnnouncementsTests {
    @Test func saysEverythingOnce() {
        var announcements = Announcements()
        #expect(announcements.next([], isWindowOpen: true) == nil)
        #expect(announcements.next(["Mac mini is nearby"], isWindowOpen: true) == "Mac mini is nearby")
        #expect(announcements.next(["Mac mini is nearby"], isWindowOpen: true) == nil)
        #expect(announcements.next(["Wrong PIN.", "Mac mini is nearby"], isWindowOpen: true) == "Wrong PIN.", "Only what is new")
        // The next try was wrong again.
        #expect(announcements.next(["Mac mini is nearby"], isWindowOpen: true) == nil)
        #expect(announcements.next(["Wrong PIN.", "Mac mini is nearby"], isWindowOpen: true) == "Wrong PIN.")
        #expect(announcements.next(["A", "B"], isWindowOpen: true) == "A\nB")
    }

    @Test func waitsForTheWindow() {
        var announcements = Announcements()
        _ = announcements.next(["Mac mini is nearby"], isWindowOpen: true)
        #expect(announcements.next(["Mac mini is nearby", "Failed"], isWindowOpen: false) == nil)
        #expect(announcements.next(["Mac mini is nearby", "Failed"], isWindowOpen: true) == "Failed")
        // What was gone meanwhile is new.
        #expect(announcements.next([], isWindowOpen: false) == nil)
        #expect(announcements.next(["Failed"], isWindowOpen: true) == "Failed")
    }
}
