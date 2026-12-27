import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsClipboardClearingTests: XCTestCase {
    @MainActor private final class Board {
        var opens = false
        var cleared: [UInt32] = []
        var tries = 0
        var pauses: [Duration] = []
        var sleeping: CheckedContinuation<Void, Never>?

        func clear(_ number: UInt32) -> Bool {
            tries += 1
            if opens { cleared.append(number) }
            return opens
        }

        func sleep(_ pause: Duration) async throws {
            pauses.append(pause)
            await withCheckedContinuation { sleeping = $0 }
            try Task.checkCancellation()
        }

        func wake() {
            let waiting = sleeping
            sleeping = nil
            waiting?.resume()
        }
    }

    private func clearing(_ board: Board) -> WindowsClipboardClearing {
        WindowsClipboardClearing(after: .seconds(90), sleep: { try await board.sleep($0) }, clear: { board.clear($0) })
    }

    private func settle(_ isDone: () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(isDone())
    }

    func testAClosedClipboardIsTriedMoreAndMoreSeldomAndAtOnceWhenThePersonIsBack() async throws {
        let board = Board(), clearing = clearing(board)
        clearing.start(7)
        try await settle { board.sleeping != nil }
        clearing.tryAgainNow()
        XCTAssertEqual(board.tries, 0, "Unlocking before its time clears nothing")
        for count in 1...9 {
            board.wake()
            try await settle { board.tries == count && board.sleeping != nil }
        }
        XCTAssertEqual(board.pauses.first, .seconds(90))
        XCTAssertEqual(board.pauses[1], WindowsClipboardClearing.firstPause)
        XCTAssertEqual(board.pauses[2], WindowsClipboardClearing.firstPause * 2)
        XCTAssertEqual(board.pauses.last, WindowsClipboardClearing.longestPause)
        board.opens = true
        let left = board.sleeping
        board.sleeping = nil
        clearing.tryAgainNow()
        try await settle { !clearing.isPending }
        XCTAssertEqual(board.cleared, [7])
        left?.resume()
    }

    func testQuittingClearsBeforeTheTimeIsOver() async throws {
        let board = Board(), clearing = clearing(board)
        clearing.start(3)
        try await settle { board.sleeping != nil }
        clearing.finish { _ in false }
        XCTAssertTrue(clearing.isPending)
        board.opens = true
        clearing.finish { board.clear($0) }
        XCTAssertFalse(clearing.isPending)
        XCTAssertEqual(board.cleared, [3])
        board.wake()
    }

    func testANewerCopyReplacesTheOneThatWaited() async throws {
        let board = Board(), clearing = clearing(board)
        board.opens = true
        clearing.start(1)
        try await settle { board.sleeping != nil }
        let first = board.sleeping
        board.sleeping = nil
        clearing.start(2)
        first?.resume()
        try await settle { board.sleeping != nil }
        board.wake()
        try await settle { !clearing.isPending }
        XCTAssertEqual(board.cleared, [2])
    }
}
