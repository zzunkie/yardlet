import Foundation
import XCTest
@testable import NativeHarnessClient

final class KoreanParticlesTests: XCTestCase {
    private func filled(_ template: String, _ arguments: CVarArg...) -> String {
        String(format: KoreanParticles.fitted(template, arguments), arguments: arguments)
    }

    func testAHangulNameTakesTheParticleOfItsLastSyllable() {
        XCTAssertEqual(filled("“%@”을(를) 지웁니다", "글"), "“글”을 지웁니다")
        XCTAssertEqual(filled("“%@”을(를) 지웁니다", "메모"), "“메모”를 지웁니다")
        XCTAssertEqual(filled("%@이(가) 있습니다", "사진"), "사진이 있습니다")
        XCTAssertEqual(filled("%@이(가) 있습니다", "지도"), "지도가 있습니다")
        XCTAssertEqual(filled("%@은(는) %@와(과) 다릅니다", "봄", "가을"), "봄은 가을과 다릅니다")
        XCTAssertEqual(filled("%@과(와) %@(이)라는 이름", "나무", "숲"), "나무와 숲이라는 이름")
        XCTAssertEqual(filled("%@(이)라는 이름", "나무"), "나무라는 이름")
        XCTAssertEqual(filled("%@을(를) 엽니다", "글".decomposedStringWithCanonicalMapping),
                       "글".decomposedStringWithCanonicalMapping + "을 엽니다")
    }

    func testADirectionCountsRieulAsNoConsonant() {
        XCTAssertEqual(["서울", "부산", "제주"].map { filled("%@(으)로 옮깁니다", $0) },
                       ["서울로 옮깁니다", "부산으로 옮깁니다", "제주로 옮깁니다"])
        XCTAssertEqual(filled("%@이(가)", "서울"), "서울이")
    }

    func testANumberIsReadInKorean() {
        XCTAssertEqual((0...9).map { filled("%lld이(가)", Int64($0)) },
                       ["0이", "1이", "2가", "3이", "4가", "5가", "6이", "7이", "8이", "9가"])
        XCTAssertEqual((0...9).map { filled("%d(으)로", Int32($0)) },
                       ["0으로", "1로", "2로", "3으로", "4로", "5로", "6으로", "7로", "8로", "9로"])
        XCTAssertEqual(filled("버전 %@이(가)", "0.11.38"), "버전 0.11.38이")
    }

    func testClosingMarksAndSpacesAreSkipped() {
        XCTAssertEqual(filled("“%@”은(는)", "사진 (복사본) "), "“사진 (복사본) ”은")
        XCTAssertEqual(filled("‘%@’ 을(를)", "보고서 [2]"), "‘보고서 [2]’ 를")
    }

    func testOtherLettersKeepTheBrackets() {
        for name in ["notes.txt", "東京", "", "…", "٣"] {
            XCTAssertEqual(filled("%@을(를) 엽니다", name), "\(name)을(를) 엽니다")
        }
    }

    func testEveryAIsNameIsReadInKorean() {
        for name in HarnessCatalog.builtIns.map(\.displayName) {
            XCTAssertEqual(filled("%@(으)로 이어 가기", name), "\(name)로 이어 가기")
            XCTAssertEqual(filled("%@이(가) 답했습니다", name), "\(name)가 답했습니다")
        }
        XCTAssertEqual(filled("%@은(는) 쉽니다", "Claude"), "Claude는 쉽니다")
        XCTAssertEqual(filled("%@을(를) 엽니다", "Grok"), "Grok을 엽니다")
        XCTAssertEqual(filled("%@을(를) 엽니다", "Codex.txt"), "Codex.txt을(를) 엽니다")
    }

    func testTheNameItselfIsNeverTouched() {
        XCTAssertEqual(filled("“%@”을(를) 엽니다", "나을(를) 너이(가)"), "“나을(를) 너이(가)”를 엽니다")
        XCTAssertEqual(filled("%@을(를) %@", "50%", "100%@"), "50%을(를) 100%@")
    }

    func testNamesKeepTheirPlacesInOneSentence() {
        XCTAssertEqual(filled("%2$@ 대신 %1$@(으)로 로그인했습니다. %3$@을(를) 고르세요.", "하나", "둘", "셋"),
                       "둘 대신 하나로 로그인했습니다. 셋을 고르세요.")
        XCTAssertEqual(filled("%lld%%, %@이(가) (선택)", Int64(40), "길"), "40%, 길이 (선택)")
    }

    func testASentenceWithoutAParticleStays() {
        for words in ["파일 열기", "이름(선택)", "%@ 열기", "%lld개(실험)"] {
            XCTAssertEqual(KoreanParticles.fitted(words, ["글"]), words)
        }
    }

    func testAButtonMadeOfAKeyAndItsNamesIsFittedToo() {
        let text = LocalizedText("always %@", .verbatim("python3"))
        XCTAssertEqual(text.resolved { _ in "“%@”(으)로 시작하는 명령 항상 허용" }, "“python3”으로 시작하는 명령 항상 허용")
        XCTAssertEqual(text.resolved { _ in "Always allow commands that start with “%@”" },
                       "Always allow commands that start with “python3”")
        XCTAssertNil(text.resolved { $0 == "always %@" ? "nothing to fill" : nil })
    }
}
