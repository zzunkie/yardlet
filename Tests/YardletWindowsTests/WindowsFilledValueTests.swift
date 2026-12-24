import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFilledValueTests: XCTestCase {
    private func guarded(_ values: String...) -> WebPageFilledValues {
        var filled = WebPageFilledValues()
        filled.add(values.flatMap(VaultScrubList.spellings(of:)))
        return filled
    }

    func testAnAddressCarriesTheValueInEverySpelling() {
        let filled = guarded("made up+pass/1")
        let base64 = Data("made up+pass/1".utf8).base64EncodedString()
        for query in ["made%20up%2Bpass%2F1", "made+up%2Bpass%2f1", "made%2520up%252Bpass%252F1", base64,
                      Data("made up+pass/1".utf8).map { String(format: "%02X", $0) }.joined()] {
            XCTAssertTrue(filled.areCarried(by: "https://example.com/?q=\(query)&x=1"), query)
        }
    }

    func testOtherAddressesPass() {
        let filled = guarded("made up+pass/1")
        for address in ["https://example.com/", "https://example.com/?q=made%20up", "about:blank", "", "%", "%2", "%zz"] {
            XCTAssertFalse(filled.areCarried(by: address), address)
        }
        XCTAssertFalse(WebPageFilledValues().areCarried(by: "https://example.com/?q=made%20up%2Bpass%2F1"))
    }

    func testAValueAtTheEndOfTheAddressIsSeen() {
        XCTAssertTrue(guarded("abc!").areCarried(by: "https://example.com/abc%21"))
        XCTAssertTrue(guarded("비밀번호!").areCarried(by: "https://example.com/#" + ("비밀번호!".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")))
    }

    func testTooManyValuesStartANewList() {
        var filled = WebPageFilledValues()
        filled.add(["first-value"])
        filled.add([""])
        XCTAssertTrue(filled.areCarried(by: "https://example.com/first-value"))
        filled.add([String(repeating: "x", count: WebPageFilledValues.mostBytes - 8)])
        filled.add(["second-value"])
        XCTAssertFalse(filled.areCarried(by: "https://example.com/first-value"))
        XCTAssertTrue(filled.areCarried(by: "https://example.com/second-value"))
    }

    func testTheGuardReachesTheTabsPage() {
        XCTAssertEqual(BrowserHostCommand.guardFilledValues(tab: 7, values: ["made-up"]).page, 7)
    }
}
