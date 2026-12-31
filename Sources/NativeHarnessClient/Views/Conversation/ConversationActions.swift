import SwiftUI

struct ConversationSignIn {
    var signIn: () -> Void
    var moveTo: (name: String, action: () -> Void)? = nil
}

@MainActor
struct ConversationActions {

    var decide: (String, PermissionDecision) -> Void = { _, _ in }
    var chooseOption: ((String, PermissionRequestAction) -> Void)? = nil
    var answer: ((String, PermissionStructuredAnswer) -> Void)? = nil
    var respondToCodexRequest: (String, CodexServerRequestResponse) -> Void = { _, _ in }
    var answersFromComposer = false
    var heldRequests: [ConversationRequest] = []

    var openCodexSubagent: (String) -> Void = { _ in }
    var loadMoreCodexTurns: () -> Void = {}
    var readEarlierHistory: (() -> Void)? = nil
    var loadMoreCodexItems: (String) -> Void = { _ in }
    var retryTurn: ((String) -> Void)? = nil
    var forkCodexTurn: ((String) -> Void)? = nil
    var branch: ((BranchPoint) -> Void)? = nil
    var implementCodexPlan: ((String) -> Void)? = nil
    var answerQuestion: ((String) -> Void)? = nil
    var answerQuestionWhileWorking: ((String) -> Void)? = nil

    var restoreDraft: ((CodexComposerDraft) -> Void)? = nil
    var rewind: ConversationRewindActions? = nil
    var editTurnMessage: ((String, String) -> Void)? = nil

    var showHarnessSettings: (() -> Void)? = nil
    var signIn: ConversationSignIn? = nil
    var runInTerminal: ((String) -> Void)? = nil
    var providerNotices: TaskProviderNotices? = nil
    var readSubtask: (@MainActor @Sendable (HarnessActivity) async throws -> HarnessSubtaskTranscript)? = nil
    var stopSubtask: (@MainActor @Sendable (HarnessActivity) async throws -> Void)? = nil
    var backgroundSubtask: (@MainActor @Sendable (HarnessActivity) async throws -> Void)? = nil
    var subtaskControls: HarnessActivityActions? = nil
    var loadLineDetail: ((String) -> Void)? = nil
    var connectorViews: ConnectorViewHost? = nil
    var planProceed: ConversationPlanProceed? = nil
    var proceedPlan: ((String, String) -> Void)? = nil
    var takesDenialReasons = false
    var fileRewind: TaskFileRewindActions? = nil

    var readOnlyChild: ConversationActions {
        ConversationActions(providerNotices: providerNotices)
    }

    var answeringRequestsOnly: ConversationActions {
        ConversationActions(decide: decide, chooseOption: chooseOption, answer: answer,
                            respondToCodexRequest: respondToCodexRequest, providerNotices: providerNotices)
    }

    func answeringRequests(ofAgentRun runID: UUID) -> ConversationActions {
        var actions = answeringRequestsOnly
        actions.decide = { [decide] in decide(AgentRun.requestID($0, of: runID), $1) }
        actions.chooseOption = chooseOption.map { choose in { choose(AgentRun.requestID($0, of: runID), $1) } }
        actions.answer = answer.map { answer in { answer(AgentRun.requestID($0, of: runID), $1) } }
        actions.respondToCodexRequest = { [respondToCodexRequest] in
            respondToCodexRequest(AgentRun.requestID($0, of: runID), $1)
        }
        return actions
    }
}

extension ConversationActions {
    func respond(_ requestID: String, _ route: ConversationRequestRoute) {
        switch route {
        case let .decision(decision):
            decide(requestID, decision)
        case let .providerAction(action):
            chooseOption?(requestID, action)
        case let .answer(answer):
            self.answer?(requestID, answer)
        case let .codex(response):
            respondToCodexRequest(requestID, response)
        case .structured:
            break
        }
    }
}
