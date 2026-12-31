import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFileReplaceTests: XCTestCase {
    private func replaced(_ query: String, with words: String, in text: String, matchCase: Bool = false,
                          at indices: Range<Int>? = nil) -> FileReplacement? {
        let matches = FileMatches(of: query, in: text, matchCase: matchCase)
        return FileReplacement(of: matches, at: indices ?? matches.starts.indices, with: words, in: text)
    }

    private func assertSame(_ text: String?, _ expected: String, line: UInt = #line) {
        XCTAssertEqual(text.map { Array($0.utf16) }, Array(expected.utf16), line: line)
    }

    func testEveryMatchIsReplacedOnce() {
        let all = replaced("one", with: "one one", in: "One two\rone")
        assertSame(all?.text, "one one two\rone one")
        XCTAssertEqual(all?.count, 2)
        assertSame(replaced("one", with: "1", in: "One two\rone", matchCase: true)?.text, "One two\r1")
        assertSame(replaced("one", with: "", in: "One two\rone")?.text, " two\r")
        assertSame(replaced("a", with: "b", in: "a a a", at: 1..<2)?.text, "a b a")
    }

    func testLineEndsAndOtherLettersStayAsTheyAre() throws {
        let apart = "한글".decomposedStringWithCanonicalMapping
        for source in ["\(apart) 한글 one\r\n\(apart)\r\n", "\(apart) 한글 one\n\(apart)\n"] {
            let text = try XCTUnwrap(EditableFileText(source))
            let next = try XCTUnwrap(replaced("one", with: "둘", in: text.shown))
            let expected = source.unicodeScalars.split(separator: "o", maxSplits: 1, omittingEmptySubsequences: false)
            XCTAssertEqual(expected.count, 2)
            let wanted = String(String.UnicodeScalarView(expected[0])) + "둘"
                + String(String.UnicodeScalarView(expected[1].dropFirst(2)))
            assertSame(text.source(from: next.text), wanted)
        }
        assertSame(replaced("한글", with: "말", in: "한글 \(apart)")?.text, "말 말")
        assertSame(replaced(apart, with: "한글", in: apart)?.text, "한글")
    }

    func testAPartOfALetterIsNoMatch() {
        let syllables = "각 가".decomposedStringWithCanonicalMapping
        XCTAssertEqual(FileMatches(of: "가", in: syllables).starts, [4])
        XCTAssertEqual(FileMatches(of: "가", in: "각 가").starts, [2])
        XCTAssertEqual(FileMatches(of: "e", in: "e\u{301} e").starts, [3])
        XCTAssertEqual(FileMatches(of: "か", in: "か\u{3099}か").starts, [2])
        XCTAssertEqual(FileMatches(of: "e\u{301}", in: "e\u{301} \u{E9}").starts, [0, 3])
    }

    func testTheCaretStaysAtItsWords() {
        let next = replaced("aa", with: "b", in: "aa x aa y aa")
        XCTAssertEqual([0, 3, 5, 6, 8, 12].map { next?.place(of: $0) }, [0, 2, 4, 4, 6, 9])
    }

    func testAFileIsNotMadeTooLarge() {
        let text = String(repeating: "a", count: 100), matches = FileMatches(of: "a", in: text)
        func made(_ words: String, limit: Int) -> Bool {
            FileReplacement(of: matches, at: matches.starts.indices, with: words, in: text, limit: limit) != nil
        }
        XCTAssertTrue(made("bbb", limit: 300))
        XCTAssertFalse(made("bbbb", limit: 300))
        XCTAssertTrue(made("b", limit: 10))
    }

    func testAFileStaysOneThatCanBeOpenedToBeEdited() {
        let line = String(repeating: "a ", count: 5_000) + "\r", file = String(repeating: line, count: 60)
        XCTAssertNotNil(replaced("a", with: "b", in: file))
        XCTAssertNotNil(replaced("a", with: "", in: file))
        XCTAssertNotNil(replaced("a", with: "가", in: line))
        XCTAssertNil(replaced("a", with: "가", in: file), "600,060 letters fit, their 1,200,060 bytes don't")
        XCTAssertNil(replaced("a", with: "bbbb", in: line), "The line gets longer than one that can be edited")
    }

    func testOnlyAWholeMatchIsReplacedAlone() {
        let matches = FileMatches(of: "one", in: "one one")
        XCTAssertEqual(matches.index(of: 4..<7), 1)
        for other in [4..<4, 4..<6, 1..<3, 7..<7] { XCTAssertNil(matches.index(of: other)) }
    }

    func testEnterLeavesASyllableToTheInputMethod() {
        var enter = EnterPress()
        XCTAssertTrue(enter.acts(isHeld: false, isComposing: false))
        XCTAssertFalse(enter.acts(isHeld: true, isComposing: false))
        XCTAssertFalse(enter.acts(isHeld: false, isComposing: true))
        XCTAssertTrue(enter.acts(isHeld: true, isComposing: false), "An input method sends Enter again")
        XCTAssertFalse(enter.acts(isHeld: true, isComposing: false))
    }

    func testTheSameLettersStoredOtherwiseAreAnotherText() {
        XCTAssertEqual("각", "각".decomposedStringWithCanonicalMapping)
        XCTAssertFalse("각".isSameText(as: "각".decomposedStringWithCanonicalMapping))
        XCTAssertTrue("각".isSameText(as: "각"))
    }
}
