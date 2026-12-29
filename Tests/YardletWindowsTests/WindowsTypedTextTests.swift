import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTypedTextTests: XCTestCase {
    func testLineEndsChangeInOnePassWithoutTouchingALetter() {
        func slowly(_ text: String) -> String {
            var made: [Unicode.Scalar] = []
            var follows = false
            for scalar in text.unicodeScalars {
                if scalar == "\r" { made.append("\n") } else if scalar != "\n" || !follows { made.append(scalar) }
                follows = scalar == "\r"
            }
            var text = ""
            text.unicodeScalars.append(contentsOf: made)
            return text
        }
        for text in ["", "\r", "\r\n", "\n\r", "\r\r\n\n", "가나\r다\u{1112}\u{1161}\u{11AB}\r\n\u{1F600}", "日本\r\n中文", "끝\r",
                     "e\u{301}\r\u{301}", String(repeating: "한 줄\r", count: 5_000)] {
            let kept = TypedText.withNewlines(text)
            XCTAssertTrue(kept.unicodeScalars.elementsEqual(slowly(text).unicodeScalars), text.debugDescription.prefix(40).description)
        }
    }

    func testOnlyWordsMakeAMessage() {
        for text in ["", " ", "\r\n\t ", "\u{3000}"] {
            XCTAssertFalse(text.hasWords)
            XCTAssertFalse(TypedText.isMessage(text))
        }
        for text in ["ㅎ", " 가 ", "\n/tmp/a", "/review now", "a /re"] { XCTAssertTrue(TypedText.isMessage(text), text) }
        for text in ["/", "/re", " /re \n", "/검"] {
            XCTAssertTrue(text.hasWords)
            XCTAssertFalse(TypedText.isMessage(text), "\(text) is still a command being typed")
        }
    }

    func testTheLogTellsALongDraftByItsLength() {
        let short = String(repeating: "가", count: TypedText.lettersLogged)
        XCTAssertEqual(TypedText.logged(short) { $0 }, short)
        XCTAssertEqual(TypedText.logged(short + "나") { $0 }, "(\(TypedText.lettersLogged + 1) characters)")
    }

    func testAKeyThatTakesNoSuggestionDoesNotReadTheDraft() {
        var reads = 0
        func text() -> String {
            reads += 1
            return ""
        }
        XCTAssertFalse(ComposerSuggestionKey.takes(.letter("A"), text: text(), isHeld: false, isComposing: false))
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(ComposerSuggestionKey.takes(WindowsKeyChord(WindowsKeyChord.tab), text: text(), isHeld: false,
                                                  isComposing: false))
        XCTAssertEqual(reads, 1)
    }

    func testARememberedPlaceIsStillForgottenWhenTheDraftChanges() {
        for draft in [TaskComposerDraft(), NewTaskDraft()] as [any ComposerDraftEditing] {
            draft.text = "가나다"
            draft.rememberSelection(NSRange(location: 1, length: 1), in: "가나다")
            draft.text = "가나다"
            XCTAssertNotNil(draft.selection)
            draft.text = "가나"
            XCTAssertNil(draft.selection)
        }
    }
}
