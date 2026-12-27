import Foundation
import Testing
@testable import NativeHarnessClient

@MainActor
struct WindowsSightTests {
    private typealias Area = WindowsSight.Area
    private let screen = Area(left: 0, top: 0, right: 1920, bottom: 1080)
    private let window = Area(left: 100, top: 100, right: 900, bottom: 700)

    private func isSeen(_ window: Area, on screens: [Area], under covers: [Area]) -> Bool {
        !window.uncovered(on: screens, by: covers).isEmpty
    }

    @Test
    func aWindowBesideAnotherProgramIsSeen() {
        #expect(isSeen(window, on: [screen], under: []))
        #expect(isSeen(window, on: [screen], under: [Area(left: 900, top: 0, right: 1920, bottom: 1080)]))
        #expect(isSeen(window, on: [screen], under: [Area(left: 0, top: 0, right: 860, bottom: 1080)]))
    }

    @Test
    func aWhollyCoveredWindowIsNotSeen() {
        #expect(!isSeen(window, on: [screen], under: [screen]))
        #expect(!isSeen(window, on: [screen], under: [Area(left: 0, top: 0, right: 500, bottom: 1080),
                                                      Area(left: 500, top: 0, right: 1920, bottom: 1080)]))
        #expect(!isSeen(window, on: [screen], under: [Area(left: 0, top: 0, right: 892, bottom: 1080)]))
    }

    @Test
    func onlyThePartOnAScreenCounts() {
        let second = Area(left: 1920, top: 0, right: 3840, bottom: 1080)
        let across = Area(left: 1800, top: 100, right: 2200, bottom: 700)
        #expect(!isSeen(Area(left: -900, top: 0, right: -100, bottom: 600), on: [screen], under: []))
        #expect(isSeen(across, on: [screen, second], under: [screen]))
        #expect(!isSeen(across, on: [screen], under: [screen]))
    }

    @Test
    func whatWaitsHappensOnceWhenItsWindowIsSeen() {
        var seen: Set<UInt64> = [], told: [String] = []
        let sight = WindowsSight(sees: { seen.contains($0) }, mayBeUncovered: { _ in false })
        let id = UUID()
        sight.whenSeen(1, .task, id) { told.append("first") }
        sight.whenSeen(1, .task, id) { told.append("task") }
        sight.whenSeen(2, .task, id) { told.append("other") }
        sight.look()
        #expect(told.isEmpty)
        seen = [1]
        sight.look()
        sight.look()
        #expect(told == ["task"])
        sight.forget(2)
        seen = [2]
        sight.look()
        #expect(told == ["task"])
    }
}
