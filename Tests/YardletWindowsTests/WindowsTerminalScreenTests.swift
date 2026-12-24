import Foundation
@preconcurrency import SwiftTerm
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTerminalScreenTests: XCTestCase {
    func testACodeBlockRunsWhatItsShellOrPromptsSay() {
        func command(_ language: String?, _ code: String) -> String? {
            TerminalCodeBlockCommand.command(language: language, code: code)
        }
        XCTAssertEqual(command("powershell", "Get-ChildItem | Select-Object -First 3\n"), "Get-ChildItem | Select-Object -First 3")
        XCTAssertEqual(command("bash", "npm install\nnpm test\n"), "npm install\nnpm test")
        XCTAssertEqual(command("console", "$ git status\nOn branch main"), "git status")
        XCTAssertEqual(command("bash", "export NAME=1 && ./run"), "export NAME=1 && ./run")
        XCTAssertEqual(command("console", "$ cat a | grep b\nb"), "cat a | grep b")
        XCTAssertNil(command(nil, "npm install && npm test"))
        XCTAssertNil(command("text", "$ cat a | grep b"))
        XCTAssertNil(command("swift", "print(1)"))
    }

    func testARowKeepsWideCharactersOnTheirOwnColumns() {
        let screen = Self.screen("ab  한글 c")
        let row = Self.row(0, of: screen)
        XCTAssertEqual(row.segments.map(\.column), [0, 4, 9])
        XCTAssertEqual(row.segments.map(\.kind), [.narrow, .hangul, .narrow])
        XCTAssertEqual(row.segments.map { $0.pieces.map(\.text).joined() }, ["ab", "한글", "c"])
        XCTAssertEqual(row.fills, [])
    }

    func testColorsAndStylesSplitPiecesButNotColumns() {
        let screen = Self.screen("\u{1B}[1;31mred\u{1B}[0m plain \u{1B}[7mturned\u{1B}[0m \u{1B}[48;5;196mon\u{1B}[0m")
        let row = Self.row(0, of: screen)
        XCTAssertEqual(row.segments.count, 1)
        let pieces = row.segments[0].pieces
        XCTAssertEqual(pieces.map(\.text), ["red", " plain", " turned", " on"])
        XCTAssertEqual(pieces[0].style.ink, .palette(9))
        XCTAssertTrue(pieces[0].style.isBold)
        XCTAssertEqual(pieces[2].style.ink, .background)
        XCTAssertEqual(row.fills, [TerminalRowContent.Fill(column: 10, count: 6, ink: .text),
                                   TerminalRowContent.Fill(column: 17, count: 2, ink: .rgb(0xFF0000))])
    }

    func testUnderlinedBlanksAreDrawnAndOtherSymbolsStandAlone() {
        let screen = Self.screen("\u{1B}[4ma b \u{1B}[0m❯x")
        let row = Self.row(0, of: screen)
        XCTAssertEqual(row.segments.map(\.column), [0, 4, 5])
        XCTAssertEqual(row.segments[0].pieces.map(\.text), ["a b "])
        XCTAssertEqual(row.segments[1].kind, .single)
    }

    func testASelectionReadsWrappedLinesAsOne() {
        let screen = Self.screen("0123456789abcdefghijXYZ\r\nnext", columns: 20)
        let terminal = screen.terminal
        var selection = TerminalSelection(at: .init(row: 0, column: 5))
        selection.extend(to: .init(row: 2, column: 4))
        XCTAssertEqual(selection.text { terminal.getScrollInvariantLine(row: $0) }, "56789abcdefghijXYZ\r\nnext")
        XCTAssertEqual(selection.columns(in: 0, width: 20), 5..<20)
        XCTAssertEqual(selection.columns(in: 2, width: 20), 0..<4)
        XCTAssertNil(selection.columns(in: 3, width: 20))
        selection.extend(to: .init(row: 0, column: 2))
        XCTAssertEqual(selection.text { terminal.getScrollInvariantLine(row: $0) }, "234")
    }

    func testAWordStopsAtSpacesAndQuotesAndHoldsKorean() {
        let screen = Self.screen("cat \"한글 path/to.txt\"")
        let terminal = screen.terminal
        func word(_ column: Int) -> String {
            TerminalSelection.word(at: .init(row: 0, column: column), in: terminal.getScrollInvariantLine(row: 0),
                                   character: terminal.getCharacter(for:)).text { terminal.getScrollInvariantLine(row: $0) }
        }
        XCTAssertEqual(word(6), "한글")
        XCTAssertEqual(word(12), "path/to.txt")
        XCTAssertEqual(word(3), "")
    }

    func testADragAfterADoubleOrTripleClickGoesByWordsOrLines() {
        let screen = Self.screen("one two three\r\nfour five six")
        let terminal = screen.terminal
        func word(_ row: Int, _ column: Int) -> TerminalSelection {
            .word(at: .init(row: row, column: column), in: terminal.getScrollInvariantLine(row: row),
                  character: terminal.getCharacter(for:))
        }
        func text(_ selection: TerminalSelection) -> String { selection.text { terminal.getScrollInvariantLine(row: $0) } }
        var words = word(0, 5)
        XCTAssertEqual(words.unit, .word)
        words.extend(over: word(0, 9).range)
        XCTAssertEqual(text(words), "two three")
        words.extend(over: word(0, 1).range)
        XCTAssertEqual(text(words), "one two")
        words.extend(over: word(1, 6).range)
        XCTAssertEqual(text(words), "two three\r\nfour five")
        XCTAssertEqual(word(0, 3).unit, .word)

        var lines = TerminalSelection.line(1, width: 40)
        XCTAssertEqual(text(lines), "four five six")
        lines.extend(over: TerminalSelection.line(0, width: 40).range)
        XCTAssertEqual(text(lines), "one two three\r\nfour five six")
        XCTAssertEqual(lines.unit, .line)
    }

    func testAPointerPastTheEdgeScrollsFasterTheFartherItIs() {
        func step(_ y: Double) -> Int { TerminalSelection.scrollStep(y: y, height: 160, cell: 16, page: 24) }
        XCTAssertEqual([0, 80, 160].map(step), [0, 0, 0])
        XCTAssertEqual([-1, -40, -100, -400].map(step), [-1, -3, -10, -24])
        XCTAssertEqual([161, 200, 260, 900].map(step), [1, 3, 10, 24])
    }

    func testALinkIsUnderlinedOverAllItsCells() {
        func spans(_ text: String, _ row: Int, _ column: Int, columns: Int = 40) -> [TerminalLinkSpan] {
            let terminal = Self.screen(text, columns: columns).terminal
            let position = Position(col: column, row: row)
            guard let link = terminal.link(at: .buffer(position), mode: .explicitAndImplicit) else { return [] }
            return TerminalLinkSpan.spans(of: link, at: .init(row: row, column: column), columns: columns,
                                          line: terminal.getScrollInvariantLine(row:), character: terminal.getCharacter(for:))
        }
        let plain = "한글 https://a.test/b https://a.test/b"
        XCTAssertEqual(spans(plain, 0, 7), [.init(row: 0, columns: 5..<21)])
        XCTAssertEqual(spans(plain, 0, 30), [.init(row: 0, columns: 22..<38)])
        XCTAssertEqual(spans(plain, 0, 1), [])
        let wrapped = "see https://a.test/one/two/three."
        XCTAssertEqual(spans(wrapped, 1, 2, columns: 20), [.init(row: 0, columns: 4..<20), .init(row: 1, columns: 0..<12)])
        let named = "\u{1B}]8;;https://a.test/\u{1B}\\the page\u{1B}]8;;\u{1B}\\ after"
        XCTAssertEqual(spans(named, 0, 3), [.init(row: 0, columns: 0..<8)])
        XCTAssertEqual(spans(named, 0, 10), [])
    }

    func testTheCursorTakesTheShapeAProgramAsksFor() {
        let screen = Self.screen("vim")
        func look(after text: String) -> TerminalCursorLook {
            screen.terminal.feed(text: text)
            return TerminalCursorLook(screen.terminal.options.cursorStyle)
        }
        XCTAssertEqual(look(after: ""), TerminalCursorLook(.steadyBlock))
        let bar = look(after: "\u{1B}[5 q")
        XCTAssertEqual(bar.shape, .bar)
        XCTAssertTrue(bar.blinks)
        XCTAssertTrue(bar.frame(width: 16, height: 16) == (0, 2, 16))
        let underline = look(after: "\u{1B}[4 q")
        XCTAssertEqual(underline.shape, .underline)
        XCTAssertFalse(underline.blinks)
        XCTAssertTrue(underline.frame(width: 8, height: 16) == (14, 8, 2))
        XCTAssertTrue(look(after: "\u{1B}[2 q").frame(width: 8, height: 16) == (0, 8, 16))
    }

    func testKeysBecomeWhatAShellReads() {
        func bytes(_ press: TerminalKeys.Press, applicationCursor: Bool = false) -> String? {
            guard case let .send(bytes)? = TerminalKeys.action(for: press, hasSelection: false, applicationCursor: applicationCursor)
            else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        XCTAssertEqual(bytes(.init(key: 0x0D)), "\r")
        XCTAssertEqual(bytes(.init(key: 0x08)), "\u{7F}")
        XCTAssertEqual(bytes(.init(key: 0x43, control: true)), "\u{03}")
        XCTAssertEqual(bytes(.init(key: 0x26)), "\u{1B}[A")
        XCTAssertEqual(bytes(.init(key: 0x26), applicationCursor: true), "\u{1B}OA")
        XCTAssertEqual(bytes(.init(key: 0x25, control: true)), "\u{1B}[1;5D")
        XCTAssertEqual(bytes(.init(key: 0x09, shift: true)), "\u{1B}[Z")
        XCTAssertEqual(bytes(.init(key: 0x70)), "\u{1B}OP")
        XCTAssertEqual(bytes(.init(key: 0x7B)), "\u{1B}[24~")
        XCTAssertEqual(bytes(.init(key: 0x42, alt: true)), "\u{1B}b")
        XCTAssertNil(bytes(.init(key: 0x41)))
        XCTAssertNil(bytes(.init(key: 0xE5)))
    }

    func testAKeyIsToldExactlyToAProgramThatAsks() {
        func bytes(_ press: TerminalKeys.Press, _ requests: TerminalKeys.Requests) -> String? {
            guard case let .send(bytes)? = TerminalKeys.action(for: press, hasSelection: false, applicationCursor: false,
                                                               requests: requests) else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        let newline = TerminalKeys.Press(key: 0x0D, shift: true)
        let reports = TerminalKeys.Requests(keyReports: true, keyRecords: true), records = TerminalKeys.Requests(keyRecords: true)
        XCTAssertEqual(bytes(newline, .init()), "\r")
        XCTAssertEqual(bytes(newline, reports), "\u{1B}[13;2u")
        XCTAssertEqual(bytes(newline, records), "\u{1B}[13;28;13;1;16;1_\u{1B}[13;28;13;0;16;1_")
        XCTAssertEqual(bytes(.init(key: 0x0D), reports), "\r")
        XCTAssertEqual(bytes(.init(key: 0x0D, control: true), records), "\n")
        XCTAssertEqual(bytes(.init(key: 0x0D, control: true), reports), "\u{1B}[13;5u")
        XCTAssertEqual(bytes(.init(key: 0x08, alt: true), reports), "\u{1B}[127;3u")
        XCTAssertEqual(bytes(.init(key: 0x49, control: true), reports), "\u{1B}[105;5u")
        XCTAssertNil(bytes(.init(key: 0x49, shift: true), reports))
        XCTAssertEqual(bytes(.init(key: 0x43, control: true), reports), "\u{03}")
        XCTAssertEqual(bytes(.init(key: 0x1B), reports), "\u{1B}")
        XCTAssertEqual(bytes(.init(key: 0x26, shift: true), reports), "\u{1B}[1;2A")
    }

    func testCopyPasteAndTheWindowsOwnKeys() {
        XCTAssertEqual(TerminalKeys.action(for: .init(key: 0x43, control: true), hasSelection: true, applicationCursor: false), .copy)
        XCTAssertEqual(TerminalKeys.action(for: .init(key: 0x4C, control: true, shift: true), hasSelection: true, applicationCursor: false), .attachSelection)
        XCTAssertEqual(TerminalKeys.action(for: .init(key: 0x4C, control: true), hasSelection: true, applicationCursor: false), .send([0x0C]))
        XCTAssertEqual(TerminalKeys.action(for: .init(key: 0x56, control: true), hasSelection: false, applicationCursor: false), .paste)
        XCTAssertEqual(TerminalKeys.action(for: .init(key: 0x21, shift: true), hasSelection: false, applicationCursor: false),
                       .scrollPages(-1))
        XCTAssertTrue(TerminalKeys.keepsFromWindow(.init(key: 0x57, control: true)))
        XCTAssertFalse(TerminalKeys.keepsFromWindow(.init(key: 0x4A, control: true)))
        XCTAssertFalse(TerminalKeys.keepsFromWindow(.init(key: 0x57, control: true, shift: true)))
        for letter in "ACLV".utf8 {
            XCTAssertTrue(TerminalKeys.keepsFromWindow(.init(key: Int32(letter), control: true, shift: true)))
        }
        XCTAssertFalse(TerminalKeys.keepsFromWindow(.init(key: 0x31, control: true)))
    }

    func testKoreanIsSentOnceItsSyllableIsDone() {
        var typing = TerminalTyping()
        typing.compose(at: 0, count: 1)
        XCTAssertEqual(typing.take(from: "하"), "")
        XCTAssertEqual(typing.composing(in: "하"), "하")
        typing.endComposition()
        XCTAssertEqual(typing.take(from: "한"), "한")
        typing.compose(at: 1, count: 1)
        XCTAssertEqual(typing.take(from: "한그"), "")
        XCTAssertEqual(typing.composing(in: "한그"), "그")
        typing.endComposition()
        XCTAssertEqual(typing.take(from: "한글"), "글")
        XCTAssertEqual(typing.take(from: "한글"), "")
        typing.reset()
        XCTAssertEqual(typing.take(from: ""), "")
        XCTAssertEqual(typing.take(from: "a"), "a")
    }

    private static func screen(_ text: String, columns: Int = 40) -> WindowsTerminalScreen {
        let screen = WindowsTerminalScreen(size: .init(columns: columns, rows: 5))
        screen.terminal.feed(text: text)
        return screen
    }

    private static func row(_ row: Int, of screen: WindowsTerminalScreen) -> TerminalRowContent {
        TerminalRowContent(line: screen.terminal.getScrollInvariantLine(row: row), columns: screen.terminal.cols,
                           character: screen.terminal.getCharacter(for:))
    }
}
