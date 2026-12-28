import XCTest
@testable import NativeHarnessClient

final class WindowsMiddleLabelTests: XCTestCase {
    private func parts(_ words: String, _ ending: MiddleLabel.Ending = .automatic) -> [String] {
        let (start, end) = MiddleLabel.split(words, ending)
        return [start, end]
    }

    func testAPathKeepsItsOwnName() {
        XCTAssertEqual(parts(#"C:\src\work\yardlet"#), [#"C:\src\work"#, #"\yardlet"#])
        XCTAssertEqual(parts(#"C:\src\work\yardlet\"#), [#"C:\src\work"#, #"\yardlet\"#])
        XCTAssertEqual(parts("Sources/App/Views/Card.swift:12"), ["Sources/App/Views", "/Card.swift:12"])
        XCTAssertEqual(parts("src/" + String(repeating: "b", count: 40) + ".swift"),
                       ["src/" + String(repeating: "b", count: 32), "bbbbbbbb.swift"])
        XCTAssertEqual(parts("보고서/회의록/아주 긴 이름의 파일.md"), ["보고서/회의록", "/아주 긴 이름의 파일.md"])
    }

    func testAFileNameAnAddressAndOtherWordsKeepTheirEnd() {
        XCTAssertEqual(parts("quarterly-report-final.pdf"), ["quarterly-re", "port-final.pdf"])
        XCTAssertEqual(parts("https://example.com/a/b?page=1"), ["https://example.", "com/a/b?page=1"])
        XCTAssertEqual(parts("someone.long@example.com"), ["someone.lo", "ng@example.com"])
        XCTAssertEqual(parts("npm run build -- src/app", .words), ["npm run buil", "d -- src/app"])
        XCTAssertEqual(parts("git log --oneline a/b"), ["git log -", "-oneline a/b"])
        XCTAssertEqual(parts("feature/long-labels → release/2", .from(" → ")), ["feature/long-labels", " → release/2"])
    }

    func testShortWordsStayWhole() {
        for words in ["", "notes", "sixteen letters!", #"C:\"#, "여덟 글자까지"] { XCTAssertEqual(parts(words), [words, ""]) }
        let arabic = "تقرير الاجتماع الأسبوعي الطويل"
        XCTAssertEqual(parts(arabic), [arabic, ""])
    }

    func testNoCharacterIsCutAndNoSpaceIsLost() {
        let family = "👨‍👩‍👧‍👦", words = String(repeating: family, count: 20)
        XCTAssertEqual(parts(words), [String(repeating: family, count: 14), String(repeating: family, count: 6)])
        XCTAssertEqual(parts("one two three five six ten"), ["one two three", " five six ten"])
        XCTAssertEqual(parts("first line here\nsecond line"), ["first line here", " second line"])
    }

    private func fitting(_ words: String, columns room: Int, _ ending: MiddleLabel.Ending = .automatic) -> [String]? {
        let cut = MiddleLabel.pieces(words, ending, in: Double(room) * 8) { text in
            Double(text.reduce(0) { $0 + ($1.unicodeScalars.contains { $0.value >= 0x1100 } ? 16 : 8) })
        }
        return cut.map { [$0.start, $0.end] }
    }

    func testAnEndThatHasRoomKeepsItsWholeName() {
        XCTAssertEqual(fitting("codex/windows-mac-parity-progress", columns: 33), ["codex", "/windows-mac-parity-progress"])
        XCTAssertEqual(fitting("codex/windows-mac-parity-progress", columns: 45), ["codex", "/windows-mac-parity-progress"])
        XCTAssertEqual(fitting("quarterly-report-final.pdf", columns: 24), ["quarterly-re", "port-final.pdf"])
    }

    func testAnEndWiderThanItsShareLosesItsFirstLettersNotItsLast() {
        XCTAssertEqual(fitting("codex/windows-mac-parity-progress", columns: 20), ["codex/windows-mac-", "parity-progress"])
        XCTAssertEqual(fitting("quarterly-report-final.pdf", columns: 10), ["quarterly-report-fin", "al.pdf"])
        XCTAssertEqual(fitting("보고서/회의록/아주 긴 이름의 파일.md", columns: 14), ["보고서/회의록/아주 긴 이름의", " 파일.md"])
    }

    func testTooLittleRoomLeavesOnePiece() {
        XCTAssertNil(fitting("quarterly-report-final.pdf", columns: 4))
        XCTAssertNil(fitting("quarterly-report-final.pdf", columns: 0))
        XCTAssertNil(fitting("short name", columns: 5))
    }

    func testPiecesTogetherAreAlwaysTheWholeText() throws {
        for words in ["quarterly-report-final.pdf", "Sources/App/Views/Card.swift:12", "보고서/회의록/아주 긴 이름의 파일.md"] {
            for room in 5...60 {
                guard let cut = fitting(words, columns: room) else { continue }
                XCTAssertEqual(cut.joined(), words)
                XCTAssertFalse(cut[1].isEmpty)
            }
        }
    }
}
