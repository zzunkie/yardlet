import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignConversationTests: XCTestCase {
    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func look() -> ConversationLook { ConversationLook(isDesign: NewDesign.shows(.conversation)) }

    func testTodaysConversationKeepsItsNumbers() {
        let look = look()
        XCTAssertFalse(look.isDesign)
        XCTAssertEqual([look.bubbleRadius, look.bubbleWidth, look.bubbleSide, look.bubbleAbove], [10, 472, 11, 7])
        XCTAssertEqual([look.summarySize, look.lineSize, look.cellSide], [12, 14, 8])
        XCTAssertTrue(look.showsFoldSymbol && look.showsLineRules)
        XCTAssertEqual([look.noticePadding(13), look.noticePadding(14), look.noticeRadius], [13, 14, 11])
        XCTAssertEqual([look.codeRadius, look.codeTitleLeading, look.codeRuleInset], [9, 12, 0])
    }

    func testTheDesignsConversationHasItsNumbers() {
        NewDesign.isOn = true
        NewDesign.parts = [.conversation]
        let look = look(), edge = ConversationLook.edge
        XCTAssertTrue(look.isDesign)
        XCTAssertEqual([look.bubbleRadius, look.bubbleWidth, look.bubbleSide + edge, look.bubbleAbove + edge], [18, 520, 15, 9])
        XCTAssertEqual([look.summarySize, look.lineSize, look.cellSide], [13, 13, 0])
        XCTAssertFalse(look.showsFoldSymbol || look.showsLineRules)
        XCTAssertEqual([look.ruleLeading, look.workLeading + 2], [3, 13])
        XCTAssertEqual([look.noticePadding(13) + edge, look.noticePadding(14) + edge, look.noticeRadius], [16, 16, 14])
        XCTAssertEqual([look.codeRadius, look.codeTitleLeading, look.codeRuleInset], [14, 15, 12])
    }

    func testAMessageFromATaskIsCutAfterItsFourthLineAndLosesOnlyTheSpaceAtItsEnd() {
        XCTAssertEqual(TaskMessageView.shown("  one\ntwo \n\n "), "  one\ntwo")
        XCTAssertEqual(TaskMessageView.shown(" \n"), "")
        XCTAssertTrue(TaskMessageView.clip.prefix(of: "1\n2\n3\n4").isWhole)
        let long = TaskMessageView.clip.prefix(of: "1\n2\n3\n4\n5")
        XCTAssertEqual(long.text, "1\n2\n3\n4")
        XCTAssertFalse(long.isWhole)
    }
}
