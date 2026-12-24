import XCTest
@testable import NativeHarnessClient

final class WindowsComposerMarkdownTests: XCTestCase {
    private typealias Chord = WindowsKeyChord

    private func apply(_ edit: ComposerMarkdown.Edit?, to text: String) -> String? {
        edit?.applied(to: text).replacingOccurrences(of: "\n", with: "\r")
    }

    func testTheFormatKeysAreTheMacsOnes() {
        XCTAssertEqual(ComposerMarkdown.mark(for: .letter("B")), .bold)
        XCTAssertEqual(ComposerMarkdown.mark(for: .letter("I")), .italic)
        XCTAssertEqual(ComposerMarkdown.mark(for: .letter("E")), .code)
        XCTAssertNil(ComposerMarkdown.mark(for: Chord(0x42)))
        XCTAssertNil(ComposerMarkdown.mark(for: .letter("B", shift: true)))
        XCTAssertNil(ComposerMarkdown.mark(for: .letter("B", alt: true)))
    }

    func testAChosenShortcutWinsOverAFormatKey() {
        let standard = WindowsShortcutTable.standard
        XCTAssertNil(ComposerMarkdown.mark(
            for: .letter("B"), table: standard.assigning(.letter("B"), to: .toggleSidebar, send: .return)))
        XCTAssertNil(ComposerMarkdown.mark(
            for: .letter("E"), table: standard.assigning(.letter("E"), to: .composerNewline, send: .return)))
        XCTAssertEqual(ComposerMarkdown.mark(
            for: .letter("B"), table: standard.assigning(.letter("B"), to: .browserReload, send: .return)), .bold)
    }

    func testTheSidebarShowsTheKeyThatAlsoWorksWhileTyping() {
        XCTAssertEqual(WindowsShortcutTable.standard.displayText(for: .toggleSidebar), "Ctrl+\\")
        XCTAssertEqual(WindowsShortcutTable.standard.commands(for: .letter("B"), in: .window), [.toggleSidebar])
    }

    func testAListGoesOnInATextBoxsOwnLines() {
        let text = "1. a\r2. b\r3. c"
        let edit = ComposerMarkdown.newline(in: text, selection: NSRange(location: 4, length: 0))
        XCTAssertEqual(apply(edit, to: text), "1. a\r2. \r3. b\r4. c")
        XCTAssertEqual(edit?.selection, NSRange(location: 8, length: 0))
        XCTAssertNil(ComposerMarkdown.newline(in: "a\rb", selection: NSRange(location: 1, length: 0)))
    }

    func testALineTypedWhileAWordWasComposedGoesOnWithTheList() {
        for (typed, caret, expected, after) in [
            ("- 가나\r", 5, "- 가나\r- ", 7),
            ("- 가\r나", 4, "- 가\r- 나", 6),
            ("1. 가\r\r2. 나", 5, "1. 가\r2. \r3. 나", 8),
            ("  - 가\r", 6, "  - 가\r  - ", 10),
            ("- \r", 3, "", 0)
        ] {
            let edit = ComposerMarkdown.newline(typedIn: typed, caret: caret)
            XCTAssertEqual(apply(edit, to: typed), expected)
            XCTAssertEqual(edit?.selection, NSRange(location: after, length: 0), typed)
        }
    }

    func testOnlyANewLineAtTheCaretGoesOnWithTheList() {
        XCTAssertNil(ComposerMarkdown.newline(typedIn: "- 가나", caret: 4))
        XCTAssertNil(ComposerMarkdown.newline(typedIn: "가나\r", caret: 3))
        XCTAssertNil(ComposerMarkdown.newline(typedIn: "- 가\r나", caret: 5))
        XCTAssertNil(ComposerMarkdown.newline(typedIn: "", caret: 0))
        XCTAssertNil(ComposerMarkdown.newline(typedIn: "- a\r", caret: 9))
    }

    func testMarksGoAroundWholeCharactersInATextBoxsOwnLines() {
        let text = "가\r\u{1F600} b\r나", marked = "가\r**\u{1F600} b**\r나"
        let bold = ComposerMarkdown.toggle(.bold, in: text, selection: NSRange(location: 2, length: 4))
        XCTAssertEqual(apply(bold, to: text), marked)
        XCTAssertEqual(bold.selection, NSRange(location: 4, length: 4))
        for selection in [bold.selection, NSRange(location: 2, length: 8)] {
            let plain = ComposerMarkdown.toggle(.bold, in: marked, selection: selection)
            XCTAssertEqual(apply(plain, to: marked), text)
            XCTAssertEqual(plain.selection, NSRange(location: 2, length: 4))
        }
    }

    func testTabMovesEverySelectedLineOfATextBox() {
        let text = "- a\r\r- \u{1F600}\rb", moved = "  - a\r\r  - \u{1F600}\r  b"
        let indent = ComposerMarkdown.indent(in: text, selection: NSRange(location: 0, length: 11), outdent: false)
        XCTAssertEqual(apply(indent, to: text), moved)
        XCTAssertEqual(indent?.selection, NSRange(location: 2, length: 15))
        let outdent = ComposerMarkdown.indent(in: moved, selection: NSRange(location: 2, length: 15), outdent: true)
        XCTAssertEqual(apply(outdent, to: moved), text)
        XCTAssertEqual(outdent?.selection, NSRange(location: 0, length: 11))
    }

    func testTabIsOnlyTakenInAList() {
        let caret = NSRange(location: 3, length: 0)
        XCTAssertNil(ComposerMarkdown.indent(in: "abc", selection: caret, outdent: false))
        XCTAssertNil(ComposerMarkdown.indent(in: "- a", selection: caret, outdent: true))
        XCTAssertEqual(apply(ComposerMarkdown.indent(in: "- a", selection: caret, outdent: false), to: "- a"), "  - a")
    }
}
