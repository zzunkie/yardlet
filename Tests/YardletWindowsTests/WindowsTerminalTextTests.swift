import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTerminalTextTests: XCTestCase {
    private static let start = "\u{1B}[200~", end = "\u{1B}[201~"

    @MainActor
    func testAPasteCannotEndItselfAndRunTheRest() {
        XCTAssertEqual(NativeTerminalSession.pasted("ls\u{1B}[201~\ncalc\n", bracketed: true),
                       Self.start + "ls[201~\rcalc" + Self.end)
        for mark in ["\u{1B}[201~", "\u{9B}201~", "\u{1B}\u{1B}[201~[201~", "\u{1B}[201~\u{301}", "\u{1B}[20\u{1B}[201~1~"] {
            let pasted = NativeTerminalSession.pasted("ls\(mark)\r\ncalc", bracketed: true)
            XCTAssertEqual(pasted.unicodeScalars.filter { $0 == "\u{1B}" || $0 == "\u{9B}" }.count, 2)
            XCTAssertTrue(pasted.hasPrefix(Self.start) && pasted.hasSuffix("\rcalc" + Self.end))
        }
    }

    @MainActor
    func testAPasteKeepsItsLinesAndLetters() {
        XCTAssertEqual(NativeTerminalSession.pasted("가\n\n😀\r\nb\r", bracketed: true), Self.start + "가\r\r😀\rb" + Self.end)
        XCTAssertEqual(NativeTerminalSession.pasted("한 줄 😀\r\n", bracketed: true), "한 줄 😀")
        for nothing in ["", "\n", "\r\n\r\n"] {
            XCTAssertEqual(NativeTerminalSession.pasted(nothing, bracketed: true), "")
            XCTAssertEqual(NativeTerminalSession.pasted(nothing, bracketed: false), "")
        }
    }

    func testTypedLettersAreSentOnce() {
        var typing = TerminalTyping()
        XCTAssertEqual(typing.take(from: "abc"), "abc")
        XCTAssertEqual(typing.take(from: "abc"), "")
        XCTAssertEqual(typing.take(from: "a"), "")
        XCTAssertEqual(typing.take(from: "ab"), "b")
        XCTAssertEqual(typing.take(from: ""), "")
        XCTAssertEqual(typing.take(from: "😀"), "😀")
        XCTAssertEqual(typing.take(from: "😀😀가"), "😀가")
    }

    func testASyllableWaitsUntilItIsWhole() {
        var typing = TerminalTyping()
        typing.compose(at: 2, count: 1)
        XCTAssertEqual(typing.take(from: "ab하"), "ab")
        XCTAssertEqual(typing.composing(in: "ab하"), "하")
        XCTAssertEqual(typing.take(from: "ab한"), "")
        XCTAssertEqual(typing.composing(in: "ab한"), "한")
        typing.endComposition()
        XCTAssertEqual(typing.composing(in: "ab한"), "")
        XCTAssertEqual(typing.take(from: "ab한"), "한")
    }

    func testOnlyBackspaceStaysWithASyllableBeingComposed() {
        var typing = TerminalTyping()
        let back = TerminalKeys.Press(key: 0x08)
        XCTAssertFalse(typing.keeps(back))
        typing.compose(at: 0, count: 1)
        XCTAssertTrue(typing.keeps(back))
        XCTAssertTrue(typing.keeps(.init(key: 0x08, shift: true)))
        XCTAssertFalse(typing.keeps(.init(key: 0x08, control: true)))
        XCTAssertFalse(typing.keeps(.init(key: 0x08, alt: true)))
        for key: Int32 in [0x09, 0x0D, 0x1B, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2E] {
            XCTAssertFalse(typing.keeps(.init(key: key)))
        }
        XCTAssertEqual(typing.take(from: "하"), "")
        typing.endComposition()
        XCTAssertFalse(typing.keeps(back))
        XCTAssertEqual(typing.take(from: "하"), "하")
        XCTAssertEqual(typing.take(from: "하"), "")
        XCTAssertEqual(typing.take(from: ""), "")
    }

    func testACompositionOutsideTheTextIsEmpty() {
        var typing = TerminalTyping()
        typing.compose(at: 9, count: 4)
        XCTAssertEqual(typing.composing(in: "ab"), "")
        XCTAssertEqual(typing.take(from: "ab"), "ab")
        typing.compose(at: 1, count: 9)
        XCTAssertEqual(typing.composing(in: "ab"), "b")
        typing.compose(at: 1, count: -3)
        XCTAssertEqual(typing.composing(in: "ab"), "")
        typing.reset()
        XCTAssertNil(typing.composition)
        XCTAssertEqual(typing.take(from: "ab"), "ab")
    }

    func testTheReaderIsWokenOnceForWaitingOutput() {
        let output = TerminalOutputBuffer(limit: 100)
        XCTAssertTrue(output.append([1]))
        XCTAssertFalse(output.append([2]))
        XCTAssertEqual(output.take(atMost: 1).bytes, [1])
        XCTAssertFalse(output.append([3]), "the reader goes on by itself while something is left")
        let rest = output.take(atMost: 10)
        XCTAssertEqual(rest.bytes, [2, 3])
        XCTAssertFalse(rest.hasMore)
        XCTAssertTrue(output.append([4]))
    }

    func testOutputBeyondTheLimitIsKeptWhole() {
        let output = TerminalOutputBuffer(limit: 4), bytes = Array("가나다라".utf8)
        XCTAssertTrue(output.append(bytes))
        let first = output.take(atMost: 5)
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.bytes + output.take(atMost: 100).bytes, bytes)
        output.close()
        output.close()
        XCTAssertFalse(output.append([1]))
        XCTAssertFalse(output.take(atMost: 1).hasMore)
    }

    func testASelectionDraggedUpwardsCoversTheSameCells() {
        typealias Place = TerminalSelection.Place
        var selection = TerminalSelection(at: Place(row: 5, column: 3))
        XCTAssertNil(selection.columns(in: 5, width: 10))
        selection.extend(to: Place(row: 2, column: 7))
        XCTAssertEqual((1...6).map { selection.columns(in: $0, width: 10) }, [nil, 7..<10, 0..<10, 0..<10, 0..<3, nil])
        XCTAssertNil(selection.columns(in: 2, width: 7), "a narrower screen has none of these cells")
        selection.extend(to: Place(row: 5, column: 9))
        XCTAssertEqual(selection.columns(in: 5, width: 10), 3..<9)
    }
}
