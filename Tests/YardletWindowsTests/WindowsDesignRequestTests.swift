import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignRequestTests: XCTestCase {
    private let once = PermissionRequestAction(id: "allow-once", label: "Yes", decision: .allow, kind: "allow_once")
    private let always = PermissionRequestAction(id: "allow-always", label: "Always allow", decision: .allow,
                                                 kind: "allow_always")
    private let reject = PermissionRequestAction(id: "reject-once", label: "Reject", decision: .deny, kind: "reject_once")
    private let never = PermissionRequestAction(id: "reject-always", label: "Never", decision: .deny, kind: "reject_always")

    private func controls(_ actions: [PermissionRequestAction]) -> ConversationRequestControls {
        ConversationRequestControls(ConversationRequestResponses.plain(providerActions: actions))
    }

    private func request(_ state: ConversationRequestState = .pending,
                         actions: [PermissionRequestAction] = []) -> ConversationRequest {
        let permission = PermissionRequest(id: "ask", title: "Run", detail: nil, command: "swift test", actions: actions)
        return ConversationRequest(id: "ask", title: "Run", state: state,
                                   source: .transcript(TranscriptEntry(content: .permission(permission, state: .pending))))
    }

    func testTheMainAnswerAllowsOnceAndTheLastingOnesStandApart() {
        for actions in [[never, always, reject, once], [once, reject, always, never]] {
            let shown = controls(actions)
            XCTAssertEqual(shown.primary?.route, .providerAction(once))
            XCTAssertEqual(shown.primaryTitle, L10n.string("Allow once"))
            XCTAssertEqual(shown.widerAllows.map(\.title), ["Always allow"])
            XCTAssertEqual(shown.denials.map(\.title), ["Reject", "Never"])
            XCTAssertTrue(shown.others.isEmpty)
        }
    }

    func testAnAnswerThatLastsIsNotCalledOnce() {
        let shown = controls([always, reject])
        XCTAssertEqual(shown.primaryTitle, "Always allow")
        XCTAssertNotEqual(shown.primaryTitle, L10n.string("Allow once"))
    }

    func testNoAnswerIsLostWhenTheyAreGrouped() {
        let responses = ConversationRequestResponses.mcpForm(isEmpty: true)
            + ConversationRequestResponses.plain(providerActions: [])
        let shown = ConversationRequestControls(responses)
        let grouped = shown.denials + shown.widerAllows + [shown.primary].compactMap(\.self) + shown.others
        XCTAssertEqual(grouped.count, responses.count)
        for response in responses {
            XCTAssertEqual(grouped.filter { $0 == response }.count, responses.filter { $0 == response }.count, response.title)
        }
    }

    func testALastingAnswerSaysWhatItReachesWithoutNamingAMac() {
        let texts = [
            LocalizedText("Allow for session"),
            LocalizedText("Always allow in this project (saved to %@)", LocalizedText(".claude/settings.local.json")),
            LocalizedText("Always allow commands starting with “%@”", .verbatim("git status")),
        ]
        for text in texts {
            let response = ConversationRequestResponse(text, role: .secondary, route: .providerAction(always))
            let line = ConversationRequestControls.scopeLine(response)
            XCTAssertEqual(line.scope?.isEmpty, false, text.key)
            XCTAssertEqual(line.scope?.contains("Mac"), false, text.key)
        }
        let plain = ConversationRequestResponse(title: "Always allow", role: .secondary, route: .providerAction(always))
        XCTAssertEqual(ConversationRequestControls.scopeLine(plain).name, "Always allow")
        XCTAssertNil(ConversationRequestControls.scopeLine(plain).scope)
    }

    func testAClosedCardSaysWhyItClosed() {
        XCTAssertNil(request().closure)
        XCTAssertNil(request(.allowed).closure)
        XCTAssertEqual(request(.expired(message: nil)).closure, .handledElsewhere)
        XCTAssertEqual(request(.expired(message: "Request Timed Out")).closure, .timedOut)
        XCTAssertEqual(request(.expired(message: "Runtime restarted")).closure, .runtimeStopped("Runtime restarted"))
        XCTAssertNil(request(.rejected(message: "Not allowed here")).closure)
        let titles = [ConversationRequestClosure.handledElsewhere, .timedOut, .runtimeStopped("")].map(\.title)
        XCTAssertEqual(Set(titles).count, 3)
    }

    func testAPlanGoesOnInEveryModeButPlanning() throws {
        let proceed = try XCTUnwrap(ConversationPlanProceed.offered(by: .claudeCode))
        XCTAssertFalse(proceed.modes.isEmpty)
        XCTAssertFalse(proceed.modes.contains { $0.value == ClaudePermissionMode.plan || $0.name.isEmpty })
        XCTAssertNil(ConversationPlanProceed.offered(by: .codex))
    }

    func testAMessageDeclinesTheWaitingRequestOnlyWhenThatIsNotForGood() {
        let plain = DockedRequestWait(request(actions: [once, reject]))
        let lasting = DockedRequestWait(request(actions: [once, never]))
        XCTAssertTrue(plain.declinedByMessage)
        XCTAssertFalse(lasting.declinedByMessage)
        XCTAssertFalse(DockedRequestWait(request(.allowed)).declinedByMessage)
        for policy in [FollowUpPolicy.codex, .claudeCode, .antigravity, .afterTurn] {
            XCTAssertNil(ApprovalWaitSend(policy: policy, declinedByMessage: []))
            XCTAssertEqual(ApprovalWaitSend(policy: policy, declinedByMessage: [lasting.declinedByMessage]), .mustAnswerFirst)
            XCTAssertEqual(ApprovalWaitSend(policy: policy, declinedByMessage: [plain.declinedByMessage])?.stopsTurn,
                           policy == .afterTurn)
        }
    }

    func testCodexQuestionsInARowAreOneCardAndOneReply() throws {
        let text = """
        :::question_for_user{recommend=2}
        ### Who tries it first?
        1. **Everybody**
        2. **The support team**
           _They see the most tickets._
        :::

        :::question_for_user{}
        ### What counts as done?
        :::
        """
        guard case let .questions(questions)? = CodexMessageDirectives.blocks(text).first else {
            return XCTFail("no questions")
        }
        XCTAssertEqual(CodexMessageDirectives.blocks(text).count, 1)
        XCTAssertEqual(questions.map(\.heading), ["Who tries it first?", "What counts as done?"])
        let steps = questions.enumerated().map { $1.step(at: $0) }
        XCTAssertEqual(steps.map(\.recommendedOption), ["The support team", nil])
        XCTAssertEqual(steps.map(\.isFreeTextOnly), [false, true])
        XCTAssertEqual(CodexUserQuestion.reply([(questions[0], "Everybody"), (questions[1], " ")]), "Who tries it first?\nEverybody")
        XCTAssertNil(CodexUserQuestion.reply([(questions[0], ""), (questions[1], " ")]))
    }
}
