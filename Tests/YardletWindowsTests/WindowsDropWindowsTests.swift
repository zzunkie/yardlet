import Foundation
import Testing
@testable import NativeHarnessClient

@MainActor
struct WindowsDropWindowsTests {
    private typealias Space = WindowsDropWindows.Space
    private typealias Shown = WindowsDropWindows.Shown
    private let own: UInt64 = 1
    private let second: UInt64 = 2
    private let third: UInt64 = 3
    private let foreign: UInt64 = 9

    private func shown(_ handle: UInt64, _ left: Int32, _ top: Int32, _ right: Int32, _ bottom: Int32, hides: Bool = true) -> Shown {
        Shown(handle: handle, frame: .init(left: left, top: top, right: right, bottom: bottom), hidesWhatIsBehind: hides)
    }

    private func place(_ x: Double, _ y: Double, _ stack: [Shown], hit: UInt64?) throws -> WindowsDropWindows.Place {
        let others = [
            WindowsDropWindows.Window(handle: second, space: try #require(Space(origin: CGPoint(x: 1920, y: 100), scale: 1.5))),
            WindowsDropWindows.Window(handle: third, space: try #require(Space(origin: CGPoint(x: 400, y: 0), scale: 1))),
        ]
        return WindowsDropWindows.place(at: CGPoint(x: x, y: y), own: own, others: others, shown: stack, hit: hit)
    }

    @Test
    func aPointGoesThroughPixelsToAScreenOfAnotherScale() throws {
        let from = try #require(Space(origin: CGPoint(x: 200, y: 50), scale: 1.25))
        let to = try #require(Space(origin: CGPoint(x: 1920, y: 100), scale: 1.5))
        let pixels = from.onScreen(CGPoint(x: 1616, y: 280))
        #expect(pixels == CGPoint(x: 2220, y: 400))
        #expect(to.inside(pixels) == CGPoint(x: 200, y: 200))
        let left = try #require(Space(origin: CGPoint(x: -2560, y: -300), scale: 2))
        #expect(left.inside(CGPoint(x: -2360, y: -200)) == CGPoint(x: 100, y: 50))
        #expect(Space(origin: .zero, scale: 0) == nil)
    }

    @Test
    func theWindowUnderThePointerTakesTheDrop() throws {
        let stack = [shown(own, 0, 0, 1900, 1000), shown(second, 1920, 100, 3840, 1100)]
        #expect(try place(2220, 400, stack, hit: second) == .other(second, CGPoint(x: 200, y: 200)))
        #expect(try place(500, 400, stack, hit: own) == .own)
        #expect(try place(1910, 400, stack, hit: nil) == .nothing)
    }

    @Test
    func theUpperOfTwoWindowsWins() throws {
        #expect(try place(500, 400, [shown(third, 400, 0, 900, 900), shown(own, 0, 0, 1900, 1000)], hit: third)
            == .other(third, CGPoint(x: 100, y: 400)))
        #expect(try place(500, 400, [shown(own, 0, 0, 1900, 1000), shown(third, 400, 0, 900, 900)], hit: own) == .own)
    }

    @Test
    func whatStandsInBetweenKeepsTheDropAway() throws {
        let stack = [shown(foreign, 2000, 200, 2500, 800), shown(second, 1920, 100, 3840, 1100)]
        #expect(try place(2220, 400, stack, hit: foreign) == .nothing)
        #expect(try place(2700, 400, stack, hit: second) == .other(second, CGPoint(x: 520, y: 200)))
        #expect(try place(2220, 400, stack, hit: second) == .nothing)
    }

    @Test
    func aSeeThroughWindowCountsOnlyWhenThePointerMeetsIt() throws {
        let stack = [shown(foreign, 0, 0, 3840, 1100, hides: false), shown(second, 1920, 100, 3840, 1100)]
        #expect(try place(2220, 400, stack, hit: second) == .other(second, CGPoint(x: 200, y: 200)))
        #expect(try place(2220, 400, stack, hit: foreign) == .nothing)
    }
}
