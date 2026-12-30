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

    func testALineUnderOrThroughAWordLeavesTheBlanksBeforeItAlone() {
        for (code, isStruck) in [("4", false), ("9", true)] {
            let row = Self.row(0, of: Self.screen("error:   \u{1B}[\(code)mfile\u{1B}[0m  end"))
            XCTAssertEqual(row.segments.count, 1)
            let pieces = row.segments[0].pieces
            XCTAssertEqual(pieces.map(\.text), ["error:   ", "file", "  end"])
            XCTAssertEqual(pieces.map(\.style.drawsBlanks), [false, true, false])
            XCTAssertEqual(pieces[1].style.isStruck, isStruck)
        }
    }

    func testASelectionReadsWrappedLinesAsOne() {
        let screen = Self.screen("0123456789abcdefghijXYZ\r\nnext", columns: 20)
        let terminal = screen.terminal
        var selection = TerminalSelection(at: .init(row: 0, column: 5))
        selection.extend(to: .init(row: 2, column: 4))
        XCTAssertEqual(selection.text(in: terminal), "56789abcdefghijXYZ\r\nnext")
        XCTAssertEqual(selection.columns(in: 0, width: 20), 5..<20)
        XCTAssertEqual(selection.columns(in: 2, width: 20), 0..<4)
        XCTAssertNil(selection.columns(in: 3, width: 20))
        selection.extend(to: .init(row: 0, column: 2))
        XCTAssertEqual(selection.text(in: terminal), "234")
    }

    func testAWordStopsAtSpacesAndQuotesAndHoldsKorean() {
        let screen = Self.screen("cat \"한글 path/to.txt\"")
        let terminal = screen.terminal
        func word(_ column: Int) -> String {
            TerminalSelection.word(at: .init(row: 0, column: column), in: terminal.getScrollInvariantLine(row: 0),
                                   character: terminal.getCharacter(for:)).text(in: terminal)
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
        func text(_ selection: TerminalSelection) -> String { selection.text(in: terminal) }
        var words = word(0, 5)
        XCTAssertEqual(words.unit, .word)
        words.extend(over: word(0, 9).range)
        XCTAssertEqual(text(words), "two three")
        words.extend(over: word(0, 1).range)
        XCTAssertEqual(text(words), "one two")
        words.extend(over: word(1, 6).range)
        XCTAssertEqual(text(words), "two three\r\nfour five")
        XCTAssertEqual(word(0, 3).unit, .word)

        func line(_ row: Int) -> TerminalSelection {
            .line(row, width: 40) { terminal.getScrollInvariantLine(row: $0) }
        }
        var lines = line(1)
        XCTAssertEqual(text(lines), "four five six")
        lines.extend(over: line(0).range)
        XCTAssertEqual(text(lines), "one two three\r\nfour five six")
        XCTAssertEqual(lines.unit, .line)
    }

    func testThreeClicksTakeALineWithTheRowsItWentOnIn() {
        let terminal = Self.screen("first\r\n0123456789abcdefghijXYZ\r\nnext", columns: 20).terminal
        for row in 1...2 {
            let line = TerminalSelection.line(row, width: 20) { terminal.getScrollInvariantLine(row: $0) }
            XCTAssertEqual(line.text(in: terminal), "0123456789abcdefghijXYZ")
        }
        let alone = TerminalSelection.line(0, width: 20) { terminal.getScrollInvariantLine(row: $0) }
        XCTAssertEqual(alone.text(in: terminal), "first")
    }

    func testADragTakesWideLettersWhole() {
        let terminal = Self.screen("a한😀b", columns: 8).terminal
        let line = terminal.getScrollInvariantLine(row: 0)
        func edge(_ column: Double) -> Int { TerminalSelection.edge(at: column, in: line, width: 8) }
        XCTAssertEqual([-1, 0.4, 0.6, 1.9, 2.1, 2.9, 3.9, 4.1, 5.4, 5.6].map(edge), [0, 0, 1, 1, 3, 3, 3, 5, 5, 6])
        XCTAssertEqual([7.4, 7.6, 20].map(edge), [7, 8, 8])
        XCTAssertEqual(TerminalSelection.edge(at: 2.6, in: nil, width: 8), 3)
        var selection = TerminalSelection(at: .init(row: 0, column: edge(1.4)))
        selection.extend(to: .init(row: 0, column: edge(4.5)))
        XCTAssertEqual(selection.text(in: terminal), "한😀")
        XCTAssertEqual(terminal.commandText(), "a한😀b")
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

    func testAProgramHearsWhichMouseButtonWasLetGo() {
        let screen = Self.screen("\u{1B}[?1000h\u{1B}[?1006h")
        var sent: [String] = []
        for button in 0...2 {
            screen.onAnswer = { sent.append(String(decoding: TerminalMouse.released(button, in: $0), as: UTF8.self)) }
            let flags = screen.terminal.encodeButton(button: button, release: true, shift: false, meta: false, control: true)
            screen.terminal.sendEvent(buttonFlags: flags, x: 4, y: 2)
        }
        XCTAssertEqual(sent, ["\u{1B}[<16;5;3m", "\u{1B}[<17;5;3m", "\u{1B}[<18;5;3m"])
        for other in ["\u{1B}[<0;5;3M", "\u{1B}[M#!!", "\u{1B}[0n"] {
            XCTAssertEqual(Array(TerminalMouse.released(2, in: Array(other.utf8)[...])), Array(other.utf8))
        }
    }

    func testATouchpadScrollsLineByLineAndLeavesNothingForTheNextTurn() {
        var wheel = TerminalWheel()
        let start = ContinuousClock.now
        func turn(_ delta: Double, after seconds: Double, perNotch: Double = 3) -> Int {
            wheel.steps(turning: delta, perNotch: perNotch, at: start + .seconds(seconds))
        }
        XCTAssertEqual([turn(120, after: 0), turn(-240, after: 0.1)], [3, -6])
        XCTAssertEqual((1...6).map { turn(20, after: 0.1 + Double($0) / 100) }, [0, 1, 0, 1, 0, 1])
        XCTAssertEqual(turn(30, after: 0.2), 0)
        XCTAssertEqual(turn(-30, after: 0.3), 0, "The other direction starts anew")
        XCTAssertEqual(turn(-30, after: 2), 0, "So does the next turn")
        XCTAssertEqual(turn(-10, after: 2.1), -1)
        XCTAssertEqual((1...4).map { turn(30, after: 4 + Double($0) / 100, perNotch: 1) }, [0, 0, 0, 1])
    }

    func testClearingLeavesTheCursorWhereTheProgramPutIt() {
        func cleared(_ text: String) -> (rows: [String], x: Int, y: Int) {
            let screen = Self.screen(text)
            screen.clearAboveCursor()
            let cursor = screen.terminal.getCursorLocation()
            return ((0..<5).map { Self.row($0, of: screen).segments.flatMap(\.pieces).map(\.text).joined() }, cursor.x, cursor.y)
        }
        let prompt = cleared("one\r\ntwo is longer\r\nC:\\> dir")
        XCTAssertEqual(prompt.rows, ["", "", "C:\\> dir", "", ""])
        XCTAssertTrue(prompt.x == 8 && prompt.y == 2)
        let top = cleared("C:\\>")
        XCTAssertEqual(top.rows[0], "C:\\>")
        XCTAssertTrue(top.x == 4 && top.y == 0)
        let region = cleared("title\r\nlist\u{1B}[2;4r\u{1B}[2;3H")
        XCTAssertEqual(region.rows.prefix(2), ["title", "list"])
        XCTAssertTrue(region.x == 2 && region.y == 1)
    }

    func testABellRingsOnceForWhatCameTogether() {
        let screen = Self.screen("done\u{07}\u{07}")
        XCTAssertTrue(screen.takeBell())
        XCTAssertFalse(screen.takeBell())
        screen.terminal.feed(text: "\u{1B}]0;a title\u{07}")
        XCTAssertFalse(screen.takeBell())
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

    func testAKeyNobodyElseUsesReachesTheProgram() {
        func bytes(_ key: Int32, _ character: Character? = nil, control: Bool = false, shift: Bool = false, alt: Bool = false,
                   isAltGr: Bool = false) -> String? {
            guard case let .send(bytes)? = TerminalKeys.action(
                for: .init(key: key, control: control, shift: shift, alt: alt), hasSelection: false, applicationCursor: false,
                letter: .init(character: character, isAltGr: isAltGr)) else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        XCTAssertEqual(bytes(0xBE, ".", alt: true), "\u{1B}.")
        XCTAssertEqual(bytes(0xBC, "<", shift: true, alt: true), "\u{1B}<")
        XCTAssertEqual(bytes(0x33, "#", shift: true, alt: true), "\u{1B}#")
        XCTAssertEqual(bytes(0x30, "0", alt: true), "\u{1B}0")
        XCTAssertEqual(bytes(0xC0, "ö", alt: true), "\u{1B}ö")
        let controls: [(Int32, Character, String)] = [
            (0x20, " ", "\0"), (0x32, "2", "\0"), (0x36, "6", "\u{1E}"), (0x36, "^", "\u{1E}"), (0xBD, "-", "\u{1F}"),
            (0xBD, "_", "\u{1F}"), (0xBF, "/", "\u{1F}"), (0x37, "/", "\u{1F}"), (0xDB, "[", "\u{1B}"), (0xDC, "\\", "\u{1C}"),
            (0xDD, "]", "\u{1D}"), (0x38, "8", "\u{7F}"), (0xBF, "?", "\u{7F}"), (0xBE, ".", "."), (0xBA, "ü", "ü")
        ]
        for (key, character, sent) in controls { XCTAssertEqual(bytes(key, character, control: true), sent, "\(character)") }
        XCTAssertEqual(bytes(0x36, "6", control: true, alt: true), "\u{1B}\u{1E}")
        XCTAssertNil(bytes(0x51, "q", control: true, alt: true, isAltGr: true), "A German keyboard writes @ with it")
        XCTAssertEqual(bytes(0x51, "q", control: true, alt: true), "\u{1B}\u{11}")
        XCTAssertEqual(bytes(0x09, control: true), "\t")
        XCTAssertEqual(bytes(0x03, control: true), "\u{03}")
        XCTAssertEqual(bytes(0x7C), "\u{1B}[25~")
        XCTAssertEqual(bytes(0x83), "\u{1B}[34~")
        XCTAssertNil(bytes(0x73, alt: true), "Alt+F4 closes the window")
        XCTAssertNil(bytes(0x20, " ", alt: true), "Alt+Space opens its menu")
        XCTAssertNil(bytes(0x60, "0", alt: true), "Alt with the number pad writes a character by its number")
        XCTAssertNil(bytes(0x11, control: true))
        XCTAssertEqual(WindowsKeyboardLayout.character(of: 0x20, shift: false), " ")
        for key: Int32 in [-1, 0x09, 0x0D, 0x11, 0x12, 0x26, 0xE5, 256] {
            XCTAssertNil(WindowsKeyboardLayout.character(of: key, shift: false))
        }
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

    func testAScreenWaitsForTheEndOfAFrameButNotForLong() {
        var frames = TerminalWholeFrames()
        let start = ContinuousClock.now
        XCTAssertFalse(frames.waits(isOpen: false, now: start))
        XCTAssertTrue(frames.waits(isOpen: true, now: start))
        XCTAssertTrue(frames.waits(isOpen: true, now: start + TerminalWholeFrames.longest / 2))
        XCTAssertFalse(frames.waits(isOpen: true, now: start + TerminalWholeFrames.longest))
        XCTAssertTrue(frames.waits(isOpen: true, now: start + TerminalWholeFrames.longest))
        XCTAssertFalse(frames.waits(isOpen: false, now: start + TerminalWholeFrames.longest))
        let screen = WindowsTerminalScreen(size: TerminalGrid(columns: 20, rows: 4))
        screen.terminal.feed(text: "\u{1B}[?2026hhalf")
        XCTAssertTrue(screen.terminal.synchronizedOutputActive)
        screen.terminal.feed(text: "\u{1B}[?2026l")
        XCTAssertFalse(screen.terminal.synchronizedOutputActive)
    }

    func testEmptyCellsHoldNothingToCopy() {
        let screen = WindowsTerminalScreen(size: TerminalGrid(columns: 60, rows: 4))
        screen.terminal.feed(text: "abc")
        var selection = TerminalSelection(at: .init(row: 0, column: 40))
        selection.extend(to: .init(row: 0, column: 42))
        XCTAssertFalse(selection.isEmpty)
        XCTAssertEqual(selection.text(in: screen.terminal), "")
        let interrupt = TerminalKeys.Press(key: 0x43, control: true)
        XCTAssertTrue(interrupt.isCopy)
        XCTAssertEqual(TerminalKeys.action(for: interrupt, hasSelection: false, applicationCursor: false), .send([0x03]))
        XCTAssertFalse(TerminalKeys.Press(key: 0x43, control: true, alt: true).isCopy)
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

    func testAScrolledScreenFillsOnlyItsNewRows() {
        func filled(from before: Int, to top: Int, rows count: Int = 10) -> Int {
            var rows = (0..<count).map { before + $0 }
            let shift = TerminalRowContent.shift(from: before, to: top, rows: count)
            for _ in 0..<abs(shift) {
                if shift > 0 { rows.append(rows.removeFirst()) } else { rows.insert(rows.removeLast(), at: 0) }
            }
            return zip(rows, top...).filter { $0 != $1 }.count
        }
        XCTAssertEqual(filled(from: 100, to: 100), 0)
        XCTAssertEqual(filled(from: 100, to: 103), 3)
        XCTAssertEqual(filled(from: 100, to: 99), 1)
        XCTAssertEqual(filled(from: 100, to: 109), 9)
        XCTAssertEqual(filled(from: 100, to: 500), 10)
        XCTAssertEqual(TerminalRowContent.shift(from: 0, to: 5, rows: 0), 0)
    }

    private static func row(_ row: Int, of screen: WindowsTerminalScreen) -> TerminalRowContent {
        TerminalRowContent(line: screen.terminal.getScrollInvariantLine(row: row), columns: screen.terminal.cols,
                           character: screen.terminal.getCharacter(for:))
    }
}
