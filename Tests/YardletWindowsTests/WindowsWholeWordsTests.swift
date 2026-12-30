import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsWholeWordsTests: XCTestCase {
    private func marked(_ text: String, after before: UInt16? = nil) -> String {
        seen(WholeWords.joined(text, after: before))
    }

    private func seen(_ shown: String) -> String {
        String(String.UnicodeScalarView(shown.unicodeScalars.map { $0 == "\u{2060}" || $0 == "\u{200D}" ? "+" : $0 }))
    }

    func testALineBreaksOnlyBetweenKoreanWords() {
        XCTAssertEqual(marked("메시지를 보내세요."), "메+시+지+를 보+내+세+요.")
        XCTAssertEqual(marked("Windows에서는 40%가 넘는 함수(name)를"), "Windows+에+서+는 40%+가 넘+는 함+수+(name)+를")
        XCTAssertEqual(marked("Nothing to join here, 漢字 and かな"), "Nothing to join here, 漢字 and かな")
        XCTAssertEqual(marked("폴더/파일-이름 漢字는 뭐?그래"), "폴+더/파+일-이+름 漢字는 뭐?그+래")
    }

    func testAWordGoesOnFromTheRunBeforeIt() {
        let bold = "굵은글씨"
        XCTAssertEqual(marked("로 적음", after: bold.utf16.last), "+로 적+음")
        XCTAssertEqual(marked("name", after: bold.utf16.last), "+name")
        XCTAssertEqual(marked(" 다음", after: bold.utf16.last), " 다+음")
    }

    func testAWordStaysWholeOverSeveralRuns() {
        let runs = ["남은 사용", "", "량이 ", "적음"]
        let shown = WholeWords.joined(runs: runs)
        XCTAssertEqual(shown.map(seen), ["남+은 사+용", "", "+량+이 ", "적+음"])
        XCTAssertEqual(shown.map(WholeWords.plain), runs)
        XCTAssertEqual(WholeWords.joined(runs: ["45%", " left"]), ["45%", " left"])
    }

    func testCopiedWordsHoldWhatWasWritten() {
        for text in ["메시지를 보내세요.", "Windows에서는 40%가", "plain", ""] {
            XCTAssertEqual(WholeWords.plain(WholeWords.joined(text)), text)
        }
        XCTAssertFalse(WholeWords.isJoined("plain"))
        XCTAssertTrue(WholeWords.isJoined(WholeWords.joined("한글")))
    }

    func testWordsWithLinesAreCopiedByTheApp() {
        for text in ["a\nb", "a\r\nb", "\n", WholeWords.joined("한글")] { XCTAssertTrue(WholeWords.needsOwnCopy(text), text) }
        for text in ["one line", "", "漢字"] { XCTAssertFalse(WholeWords.needsOwnCopy(text), text) }
    }

    func testTwoSyllablesAreJoinedInTheirOwnFont() {
        XCTAssertEqual(Array(WholeWords.joined("한글").utf16), [0xD55C, 0x200D, 0xAE00])
        XCTAssertEqual(Array(WholeWords.joined("글(a").utf16), [0xAE00, 0x2060, 0x28, 0x61])
        XCTAssertEqual(Array(WholeWords.joined("3개").utf16), [0x33, 0x2060, 0xAC1C])
    }

    func testJoinersThatWereWrittenStay() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        for text in [family, "가족 \(family) 사진", "\(family)가족", "\u{915}\u{94D}\u{200D}\u{937}"] {
            XCTAssertEqual(WholeWords.plain(text), text)
            XCTAssertFalse(WholeWords.isJoined(text))
            XCTAssertEqual(WholeWords.plain(WholeWords.joined(text)), text)
        }
        XCTAssertEqual(WholeWords.plain("\u{200D}글을 쓰\u{200D}"), "글을 쓰")
    }

    func testPlacesInTheTextAndOnThePageMeet() {
        let text = "가나 abc다라", shown = WholeWords.joined(text), joints = WholeWords.Joints(in: shown.utf16)
        for length in 1...text.utf16.count {
            for start in 0...(text.utf16.count - length) {
                let range = NSRange(location: start, length: length)
                let words = (shown as NSString).substring(with: joints.shown(range))
                XCTAssertEqual(WholeWords.plain(words), (text as NSString).substring(with: range))
                XCTAssertFalse(seen(words).hasPrefix("+") || seen(words).hasSuffix("+"), words)
            }
        }
        for index in 0...text.utf16.count {
            XCTAssertEqual(joints.index(ofShown: joints.shownEnd(index)), index)
            if index < text.utf16.count { XCTAssertEqual(joints.index(ofShown: joints.shown(index)), index) }
        }
    }

    func testAKoreanWordIsChosenWhole() {
        let text = "먼저 Windows에서는 다 됩니다."
        func word(_ index: Int) -> String? {
            WholeWords.word(at: index, in: text).map { (text as NSString).substring(with: $0) }
        }
        XCTAssertEqual(word(0), "먼저")
        XCTAssertEqual(word(11), "Windows에서는")
        XCTAssertEqual(word(17), "됩니다")
        XCTAssertNil(word(2))
        XCTAssertNil(word(4))
        XCTAssertNil(word(text.utf16.count))
    }
}
