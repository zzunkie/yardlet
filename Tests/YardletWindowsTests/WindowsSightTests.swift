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
    func hundredsOfWindowsLeaveWhatEachOfThemLeaves() {
        func pieces(of area: Area, without cover: Area) -> [Area] {
            let top = max(area.top, cover.top), bottom = min(area.bottom, cover.bottom)
            let left = max(area.left, cover.left), right = min(area.right, cover.right)
            guard left < right, top < bottom else { return [area] }
            return [Area(left: area.left, top: area.top, right: area.right, bottom: top),
                    Area(left: area.left, top: bottom, right: area.right, bottom: area.bottom),
                    Area(left: area.left, top: top, right: left, bottom: bottom),
                    Area(left: right, top: top, right: area.right, bottom: bottom)].filter { $0.left < $0.right && $0.top < $0.bottom }
        }
        func isReadable(_ area: Area) -> Bool {
            area.right - area.left >= Area.smallest && area.bottom - area.top >= Area.smallest
        }
        var state: UInt64 = 20_261_227
        func next(_ limit: Int32) -> Int32 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int32(truncatingIfNeeded: (state >> 33) % UInt64(limit))
        }
        var answers: Set<Bool> = []
        for size: Int32 in [20, 60, 200] {
            let covers = (0..<300).map { _ in
                let left = next(1920), top = next(1080)
                return Area(left: left, top: top, right: left + 1 + next(size), bottom: top + 1 + next(size))
            }
            for count in [0, 10, 100, 300] {
                let some = Array(covers.prefix(count))
                var expected = [window]
                for cover in some { expected = expected.flatMap { pieces(of: $0, without: cover) } }
                expected = expected.filter(isReadable)
                #expect(window.uncovered(on: [screen], by: some) == expected)
                #expect(window.uncovered(on: [screen], by: some + [screen]).isEmpty)
                answers.insert(expected.isEmpty)
            }
        }
        #expect(answers.contains(false))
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
