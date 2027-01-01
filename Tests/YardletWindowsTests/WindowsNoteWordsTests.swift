import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsNoteWordsTests: XCTestCase {
    func testEnterGoesOnWithAList() throws {
        func next(_ text: String) -> String? {
            let caret = NSRange(location: (text as NSString).length, length: 0)
            guard let line = NoteMarkdown.lines(in: text).last,
                  let change = NoteMarkdown.continuation(of: line, in: text, caret: caret) else { return nil }
            return (text as NSString).replacingCharacters(in: change.range, with: change.replacement)
        }
        XCTAssertEqual(next("- a"), "- a\n- ")
        XCTAssertEqual(next("- [x] a"), "- [x] a\n- [ ] ")
        XCTAssertEqual(next("  9) a"), "  9) a\n  10) ")
        XCTAssertEqual(next("> a"), "> a\n> ")
        XCTAssertEqual(next("a\n- "), "a\n")
        XCTAssertNil(next("plain"))
        XCTAssertNil(next("# Title"))
    }

    func testTheWordsOfTheScreen() {
        XCTAssertNil(NoteWords.status(.idle, isOpen: false))
        XCTAssertEqual(NoteWords.status(.saved, isOpen: true), L10n.string("Saved"))
        XCTAssertEqual(NoteWords.status(.edited, isOpen: true), L10n.string("Edited"))
        XCTAssertEqual(NoteWords.status(.failed("why"), isOpen: true), "why")
        XCTAssertNotEqual(NoteWords.conflict(.changed), NoteWords.conflict(.missing))
        XCTAssertEqual(NoteWords.request(isAsking: true, hasSelection: true), L10n.string("Revising the selection…"))
        XCTAssertEqual(NoteWords.request(isAsking: false, hasSelection: true), L10n.string("Ask to revise the selection"))
        XCTAssertEqual(NoteWords.request(isAsking: false, hasSelection: false), L10n.string("Ask about this note"))
    }
}
