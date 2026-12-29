import Foundation
import YardletRemote

extension RemoteHostModel {
    @discardableResult
    func respond(taskID: String, requestID: String, route: ConversationRequestRoute) -> Task<Bool, Never>? {
        guard let item = conversations[taskID]?.pendingRequest(requestID) else {
            commandError = L10n.string("This request was already answered.")
            return nil
        }
        var sent: Task<Bool, Never>?
        func send(_ request: RemoteRequest) { sent = Task { await perform(request) } }
        switch route {
        case let .providerAction(action) where action.id.hasPrefix(RemoteTurnProjection.Route.showTab):
            showBrowser(taskID: taskID, tabID: String(action.id.dropFirst(RemoteTurnProjection.Route.showTab.count)))
        case let .providerAction(action):
            send(answer(action, taskID: taskID, requestID: requestID))
            onWithdrawTaskNotification?(taskID)
        case let .decision(decision):
            if item.requestKind == "planReview" {
                send(.reviewPlan(taskID: taskID, requestID: requestID, decision: decision == .deny ? .keepPlanning : .approve,
                                 reason: nil))
            } else {
                send(.answerApproval(taskID: taskID, requestID: requestID, answer: decision == .deny ? .deny : .allowOnce))
            }
            onWithdrawTaskNotification?(taskID)
        case let .answer(.denial(reason)):
            send(.reviewPlan(taskID: taskID, requestID: requestID, decision: .keepPlanning, reason: reason))
            onWithdrawTaskNotification?(taskID)
        case let .answer(.questions(answers)):
            send(.answerQuestion(taskID: taskID, requestID: requestID, answers: Self.answers(answers, steps: item.questionSteps ?? [])))
            onWithdrawTaskNotification?(taskID)
        case let .codex(.toolUserInput(answers)):
            let steps = item.questionSteps ?? []
            send(.answerQuestion(taskID: taskID, requestID: requestID, answers: steps.map { step in
                guard let value = answers[step.id]?.first else { return RemoteQuestionAnswer(questionId: step.id, skipped: true) }
                return step.options.contains { $0.label == value }
                    ? RemoteQuestionAnswer(questionId: step.id, options: [value])
                    : RemoteQuestionAnswer(questionId: step.id, text: value)
            }))
            onWithdrawTaskNotification?(taskID)
        case let .codex(.mcpElicitation(.accept, content?, _)) where RemoteTurnProjection.submitChoice(item) != nil,
             let .answer(.form(.accept, content?)) where RemoteTurnProjection.submitChoice(item) != nil:
            let submit = RemoteTurnProjection.submitChoice(item)?.id ?? ""
            send(.chooseAnswer(taskID: taskID, requestID: requestID, choice: submit,
                               values: RemoteTurnProjection.formValues(content)))
            onWithdrawTaskNotification?(taskID)
        case .codex, .structured, .answer(.form):
            commandError = L10n.format("Answer this on %@.", name)
        }
        return sent
    }

    func offersAllowOnce(_ event: RemoteEvent) -> Bool {
        guard event.state == .waiting, event.pendingRequest == .approval, let taskID = event.taskId,
              let requestID = event.requestId else { return false }
        if let kind = event.pendingKind ?? task(taskID)?.pendingKind, kind != "approval" { return false }
        if let item = conversations[taskID]?.pendingRequest(requestID) {
            return (item.options ?? []).contains(RemoteApprovalAnswer.allowOnce.rawValue)
        }
        return true
    }

    func allowOnce(taskID: String, requestID: String) async -> Bool {
        guard isConnected else { return false }
        if let item = conversations[taskID]?.pendingRequest(requestID),
           !(item.options ?? []).contains(RemoteApprovalAnswer.allowOnce.rawValue) { return false }
        let response = await response(to: .answerApproval(taskID: taskID, requestID: requestID, answer: .allowOnce))
        if response.ok { onWithdrawTaskNotification?(taskID) }
        return response.ok
    }

    private func answer(_ action: PermissionRequestAction, taskID: String, requestID: String) -> RemoteRequest {
        let id = action.id
        if id.hasPrefix(RemoteTurnProjection.Route.choice) {
            return .chooseAnswer(taskID: taskID, requestID: requestID, choice: String(id.dropFirst(RemoteTurnProjection.Route.choice.count)))
        }
        if id.hasPrefix(RemoteTurnProjection.Route.handoff),
           let answer = RemoteHandoffAnswer(rawValue: String(id.dropFirst(RemoteTurnProjection.Route.handoff.count))) {
            return .answerHandoff(taskID: taskID, requestID: requestID, answer: answer)
        }
        let answer = RemoteApprovalAnswer(rawValue: String(id.dropFirst(RemoteTurnProjection.Route.answer.count))) ?? .deny
        return .answerApproval(taskID: taskID, requestID: requestID, answer: answer)
    }

    static func answers(_ answers: [PermissionQuestionAnswer], steps: [RemoteQuestionStep]) -> [RemoteQuestionAnswer] {
        steps.map { step in
            let text = step.text ?? step.header ?? step.id
            guard let answer = answers.first(where: { $0.question == text }) else {
                return RemoteQuestionAnswer(questionId: step.id, skipped: true)
            }
            return RemoteQuestionAnswer(questionId: step.id, options: answer.selectedLabels.isEmpty ? nil : answer.selectedLabels,
                                        text: answer.customAnswer)
        }
    }
}
