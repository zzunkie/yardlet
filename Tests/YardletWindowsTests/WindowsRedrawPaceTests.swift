import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsRedrawPaceTests: XCTestCase {
    func testThePauseGrowsWithTheTimeADrawingTakes() {
        XCTAssertEqual(RedrawPace.pause(after: .milliseconds(2)), .milliseconds(50))
        XCTAssertEqual(RedrawPace.pause(after: .milliseconds(40)), .milliseconds(120))
        XCTAssertEqual(RedrawPace.pause(after: .seconds(2)), .milliseconds(500), "A slow drawing still comes twice a second")
    }

    func testTheRailPausesLongerTheLongerItsReadingTakes() {
        func pause(_ reading: Duration) -> Duration {
            RedrawPace.pause(after: reading, from: RailFeed.shortestPause, to: RailFeed.longestPause)
        }
        XCTAssertEqual(pause(.milliseconds(20)), .milliseconds(500))
        XCTAssertEqual(pause(.milliseconds(400)), .milliseconds(1200))
        XCTAssertEqual(pause(.seconds(5)), .seconds(3))
    }

    func testManyChangesInARowAreDrawnOnceMore() async throws {
        let pace = RedrawPace()
        var drawings = 0
        pace.drawSoon { pace.draw { drawings += 1 } }
        XCTAssertEqual(drawings, 1, "The first change is drawn at once")
        for _ in 0..<10 { pace.drawSoon { pace.draw { drawings += 1 } } }
        XCTAssertEqual(drawings, 1)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(drawings, 2)
    }

    func testADrawingAskedForDirectlyReplacesTheWaitingOne() async throws {
        let pace = RedrawPace()
        var drawings = 0
        pace.draw { drawings += 1 }
        pace.drawSoon { pace.draw { drawings += 1 } }
        pace.draw { drawings += 1 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(drawings, 2)
    }

    func testABehindPaneWaitsInTheListOnce() {
        let pace = RedrawPace { true }
        pace.draw {}
        for _ in 0..<5 {
            pace.drawSoon {}
            pace.draw {}
        }
        pace.drawSoon {}
        XCTAssertEqual(RedrawPace.rests(of: pace), 1)
        pace.forget()
    }

    func testABehindWindowIsDrawnEveryFiveSecondsAndAtOnceWhenItComesBack() async throws {
        var isBehind = false
        let pace = RedrawPace { isBehind }
        var drawings = 0
        let draw: @MainActor () -> Void = { pace.draw { drawings += 1 } }
        pace.drawSoon(draw)
        XCTAssertEqual(drawings, 1)
        isBehind = true
        pace.drawSoon(draw)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(drawings, 1, "Nobody sees it")
        RedrawPace.catchUp()
        XCTAssertEqual(drawings, 1, "Another window came back")
        isBehind = false
        RedrawPace.catchUp()
        XCTAssertEqual(drawings, 2)
        RedrawPace.catchUp()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawings, 2, "Nothing is left to draw")
    }

    func testAForgottenChangeIsNotDrawn() async throws {
        let pace = RedrawPace()
        var drawings = 0
        pace.draw { drawings += 1 }
        pace.drawSoon { drawings += 1 }
        pace.forget()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawings, 1)
        pace.drawSoon { drawings += 1 }
        XCTAssertEqual(drawings, 2, "What comes next doesn't wait for what was forgotten")
    }

    func testATerminalWaitsAMomentForTheRestOfTheOutput() async throws {
        let pace = RedrawPace(from: .milliseconds(16), to: .milliseconds(200), after: .milliseconds(16))
        var drawings = 0
        pace.drawSoon { drawings += 1 }
        XCTAssertEqual(drawings, 0)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawings, 1)
    }

    func testAWindowIsLookedAtWhileSomethingIsDrawn() async throws {
        let cover = WindowCover(lookInterval: .milliseconds(20), returnInterval: .milliseconds(20), drawingLasts: .seconds(2))
        let window = WindowActivity()
        var isUncovered = false, told = 0
        window.isUncovered = { isUncovered }
        cover.changed = { told += 1 }
        cover.follow(window) { 7 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(cover.isCovered(7), "Nothing is drawn, nobody looks")
        cover.noteDrawing()
        try await settle { cover.isCovered(7) }
        XCTAssertFalse(cover.isCovered(8))
        XCTAssertFalse(cover.isCovered(nil))
        XCTAssertFalse(cover.isAnyWatched)
        cover.noteDrawing()
        isUncovered = true
        try await settle { !cover.isCovered(7) }
        cover.noteDrawing()
        isUncovered = false
        try await settle { cover.isCovered(7) }
        let before = told
        window.note(isActive: true)
        XCTAssertFalse(cover.isCovered(7), "A window in front is told at once")
        XCTAssertEqual(told, before + 1)
        window.note(isActive: false)
        cover.noteDrawing()
        try await settle { cover.isCovered(7) }
        try await settle { !cover.isCovered(7) }
    }

    private func settle(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<250 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isDone())
    }
}
