import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignPlanCardTests: XCTestCase {
    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func request(plan: String) -> ConversationRequest {
        let permission = PermissionRequest(id: "plan", title: "Plan", detail: nil, command: nil, actions: [])
        return ConversationRequest(id: "plan", title: "Plan", form: .planReview(plan), state: .pending,
                                   source: .transcript(TranscriptEntry(content: .permission(permission, state: .pending))))
    }

    func testThePlanCardIsAPartOfItsOwn() {
        XCTAssertEqual(RequestLook.plan, .plain)
        NewDesign.isOn = true
        NewDesign.parts = [.planCard]
        XCTAssertEqual(RequestLook.plan, .design)
        XCTAssertEqual(RequestLook.current, .plain)
        NewDesign.parts = [.requestCards]
        XCTAssertEqual(RequestLook.plan, .plain)
    }

    func testThePlanFadesOverItsLastQuarter() {
        XCTAssertEqual(PlanPreview.fade(of: 168), 42, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(PlanPreview.height, 168)
    }

    func testProceedingApprovesAndChangesSendTheReason() throws {
        let answers = PlanAnswers(ConversationRequestResponses.planReview)
        XCTAssertEqual(answers.approve?.route, .decision(.allow))
        XCTAssertTrue(answers.others.isEmpty)
        let changes = try XCTUnwrap(answers.changes), request = request(plan: "1. Look")
        var input = ConversationRequestFormInput()
        input.reason = " shorter "
        XCTAssertEqual(request.route(for: changes, input: input), .answer(.denial(reason: "shorter")))
    }

    func testAnAnswerThePlanCardDoesNotKnowIsStillOffered() {
        let later = ConversationRequestResponse(title: "Later", role: .secondary, route: .decision(.deny))
        let answers = PlanAnswers([later] + ConversationRequestResponses.planReview)
        XCTAssertEqual(answers.others, [later])
        XCTAssertNil(PlanAnswers([later]).approve)
        XCTAssertNil(PlanAnswers([later]).changes)
    }

    func testTheMenuStartsWithTheModeUsedBeforeAndNamesEveryOther() throws {
        let proceed = try XCTUnwrap(ConversationPlanProceed.offered(by: .claudeCode))
        let rows = PlanMenu(proceed).rows
        XCTAssertNil(rows.first?.mode)
        XCTAssertEqual(rows.first?.title, L10n.string("Proceed") + "\n" + PlanMenu.before)
        XCTAssertEqual(rows.dropFirst().compactMap(\.mode), proceed.modes)
        XCTAssertEqual(rows.dropFirst().map(\.title), proceed.modes.map(\.proceedTitle))
    }

    func testOnlyTheModeThatAsksNothingIsConfirmedFirst() throws {
        let rows = PlanMenu(try XCTUnwrap(ConversationPlanProceed.offered(by: .claudeCode))).rows
        XCTAssertEqual(rows.filter { $0.confirmation != nil }.compactMap(\.mode?.value), [ClaudePermissionMode.bypassPermissions])
    }
}
