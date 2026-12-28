import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsWholeWordsTests: XCTestCase {
    private func marked(_ text: String, after before: UInt16? = nil) -> String {
        WholeWords.joined(text, after: before).replacingOccurrences(of: "\u{2060}", with: "+")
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
        XCTAssertEqual(shown.map { $0.replacingOccurrences(of: "\u{2060}", with: "+") }, ["남+은 사+용", "", "+량+이 ", "적+음"])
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

    func testPlacesInTheTextAndOnThePageMeet() {
        let text = "가나 abc다라", shown = WholeWords.joined(text), joints = WholeWords.Joints(in: shown.utf16)
        for length in 1...text.utf16.count {
            for start in 0...(text.utf16.count - length) {
                let range = NSRange(location: start, length: length)
                let words = (shown as NSString).substring(with: joints.shown(range))
                XCTAssertEqual(WholeWords.plain(words), (text as NSString).substring(with: range))
                XCTAssertFalse(words.hasPrefix("\u{2060}") || words.hasSuffix("\u{2060}"), words)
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
