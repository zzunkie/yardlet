import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignNoteSpansTests: XCTestCase {
    private func all(_ spans: inout NoteSpans) -> [NoteSpans.Piece] {
        spans.forget()
        return spans.next(.max)
    }

    private func look(_ text: String, at words: String) throws -> NoteSpans.Look {
        var spans = NoteSpans()
        spans.put(text)
        let place = (text as NSString).range(of: words).location
        return try XCTUnwrap(all(&spans).first { NSLocationInRange(place, $0.range) }).look
    }

    func testTheFirstLineWithWordsIsTheTitle() throws {
        XCTAssertEqual(try look("\n  \nPlain\nbody", at: "Plain").size, .title)
        XCTAssertEqual(try look("\n  \nPlain\nbody", at: "body"), .body)
        XCTAssertEqual(try look("### Small\n### Next", at: "Small").size, .title)
        XCTAssertEqual(try look("T\n## Part", at: "Part").size, .section)
        XCTAssertEqual(try look("T\n### Part", at: "Part").size, .minor)
        XCTAssertEqual(try look("- item\nnext", at: "next"), .body)
    }

    func testMarksArePaler() throws {
        for (text, mark) in [("T\n# Part", "#"), ("T\n- item", "- "), ("T\n12. item", "12."), ("T\n- [ ] item", "[ ]"),
                             ("T\na **b** c", "**"), ("T\na `b` c", "`"), ("T\n> said", ">")] {
            XCTAssertTrue(try look(text, at: mark).isPale, text)
        }
        XCTAssertFalse(try look("T\n- [ ] item", at: "item").isPale)
        let done = try look("T\n- [x] item", at: "item")
        XCTAssertTrue(done.isStruck && done.isPale)
        XCTAssertFalse(try look("T\n- [x] item", at: "- [x]").isStruck)
    }

    func testStrongWordsAndCodeStandOut() throws {
        XCTAssertEqual(try look("T\na **bold** c", at: "bold"), NoteSpans.Look(isStrong: true))
        XCTAssertEqual(try look("T\na `code` c", at: "code"), NoteSpans.Look(size: .code))
        for open in ["T\na **open", "T\na ** b", "T\n****", "T\na `open", "T\n``"] {
            XCTAssertEqual(try look(open, at: String(open.dropFirst(2))), .body, open)
        }
        XCTAssertEqual(try look("T\n```\n# not a heading\n```\n# Part", at: "# not"), NoteSpans.Look(size: .code))
        XCTAssertEqual(try look("T\n```\n# not a heading\n```\n# Part", at: "Part").size, .section)
    }

    func testEveryLetterHasOneLook() {
        let text = "제목 😀\n\n## 부분 **굵게**\r본문\n- [x] `a` 끝\n\n"
        var spans = NoteSpans()
        spans.put(text)
        let pieces = all(&spans)
        XCTAssertEqual(pieces.first?.range.location, 0)
        for (piece, next) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(NSMaxRange(piece.range), next.range.location) }
        XCTAssertEqual(pieces.last.map { NSMaxRange($0.range) }, text.utf16.count)
    }

    func testTypingLooksOnlyAtTheLinesItChanges() {
        var spans = NoteSpans()
        spans.put("Title\n" + String(repeating: "line\n", count: 500))
        _ = spans.next(.max)
        XCTAssertFalse(spans.isWaiting)
        spans.take("Title\n" + String(repeating: "line\n", count: 250) + "lines\n" + String(repeating: "line\n", count: 249))
        XCTAssertEqual(spans.next(.max).map(\.range), [NSRange(location: 6 + 250 * 5, length: 6)])
        XCTAssertEqual(spans.lineCount, 502)
    }

    func testAnEditEndsAsTheWholeTextWould() {
        let parts = ["T", "\n", "# ", "```", "- [x] ", "**", "`", " ", "가", "abc", "> ", "1. ", "\n\n", "😀"]
        var seed: UInt64 = 7
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        var words: [String] = [], spans = NoteSpans()
        spans.put("")
        for step in 0..<1_500 {
            if !words.isEmpty, random(3) == 0 {
                let start = random(words.count)
                words.removeSubrange(start..<min(words.count, start + 1 + random(4)))
            } else {
                words.insert(parts[random(parts.count)], at: random(words.count + 1))
            }
            let text = words.joined()
            spans.take(text)
            var edited = spans, whole = NoteSpans()
            whole.put(text)
            XCTAssertEqual(all(&edited), all(&whole), "step \(step)")
            XCTAssertEqual(edited.lineCount, whole.lineCount, "step \(step)")
            if words.count > 60 { words.removeFirst(30) }
        }
    }

    func testAnEmptyLineKnowsHowItsFirstLetterLooks() {
        var spans = NoteSpans()
        spans.put("Title\n\nbody\n")
        XCTAssertNil(spans.lookOfEmptyLine(at: 2))
        XCTAssertEqual(spans.lookOfEmptyLine(at: 6), .body)
        XCTAssertNil(spans.lookOfEmptyLine(at: 8))
        XCTAssertEqual(spans.lookOfEmptyLine(at: 12), .body)
        spans.put("```\n")
        XCTAssertEqual(spans.lookOfEmptyLine(at: 4)?.size, .code)
    }

    func testOnlyLettersThatDifferArePaintedInANewText() {
        var spans = NoteSpans()
        spans.put("Title\nbody\n**b**")
        XCTAssertTrue(spans.isFresh && spans.isWaiting)
        XCTAssertFalse(spans.next(.max).contains { $0.look == .body })
        XCTAssertFalse(spans.isWaiting)
        spans.take("Title\nbody!\n**b**")
        XCTAssertEqual(spans.next(.max), [NoteSpans.Piece(range: NSRange(location: 6, length: 6), look: .body)])
    }
}
