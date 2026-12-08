import Foundation

struct ConversationRequestFormInput: Equatable, Sendable {
    var selections: [String: Set<String>] = [:]
    var text: [String: String] = [:]
    var reason = ""
    var fields: [String: CodexMCPElicitationFieldValue] = [:]
    var skipped: Set<String> = []
}

extension ConversationRequest {
    func route(for response: ConversationRequestResponse, input: ConversationRequestFormInput) -> ConversationRequestRoute? {
        guard response.route == .structured else { return response.route }
        switch form {
        case let .choices(questions):
            var answers: [PermissionQuestionAnswer] = []
            for (question, step) in zip(questions, questions.map(ConversationQuestionStep.init)) {
                guard input.isSettled(step) else { return nil }
                guard let answer = input.answer(for: step) else { continue }
                answers.append(PermissionQuestionAnswer(question: question.question, selectedLabels: answer.options,
                                                        customAnswer: answer.custom))
            }
            return .answer(.questions(answers))
        case .planReview:
            let reason = input.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return reason.isEmpty ? .decision(.deny) : .answer(.denial(reason: reason))
        case let .freeText(questions):
            var answers: [String: [String]] = [:]
            for step in questions.map(ConversationQuestionStep.init) {
                guard input.isSettled(step) else { return nil }
                if let answer = input.answer(for: step), let value = answer.values.first { answers[step.id] = [value] }
            }
            return .codex(.toolUserInput(answers: answers))
        case let .mcpForm(form):
            guard let content = form.content(input.fields) else { return nil }
            if case .transcript = source { return .answer(.form(action: .accept, content: content)) }
            return .codex(.mcpElicitation(action: .accept, content: content))
        case nil:
            return nil
        }
    }

    func offeredResponses(canChooseOption: Bool, canAnswer: Bool) -> [ConversationRequestResponse] {
        let needsAnswer = responses.contains { response in
            if case .answer = response.route { return true }
            guard response.route == .structured else { return false }
            switch form {
            case .choices, .planReview: return true
            case .freeText, .mcpForm, nil: return false
            }
        }
        let needsOption = responses.contains { if case .providerAction = $0.route { true } else { false } }
        guard (needsAnswer && !canAnswer) || (needsOption && !canChooseOption) else { return responses }
        if case .mcpForm = form { return [.init(LocalizedText("Decline"), role: .destructive, route: .decision(.deny))] }
        return ConversationRequestResponses.plain(providerActions: canChooseOption ? providerActions : [])
    }
}

enum ConversationRequestResponses {
    enum AnswerControl {
        case answer(ConversationRequestResponse)
        case widerAllows([ConversationRequestResponse])
    }

    static func controls(_ responses: [ConversationRequestResponse]) -> [AnswerControl] {
        let wider = responses.filter { $0.role == .secondary }
        guard let first = wider.first, wider.count > 1 || ConversationAllowScope(first) != nil
        else { return responses.map(AnswerControl.answer) }
        var controls: [AnswerControl] = []
        for response in responses {
            if response.role != .secondary {
                controls.append(.answer(response))
            } else if response == first {
                controls.append(.widerAllows(wider))
            }
        }
        return controls
    }

    static var questions: [ConversationRequestResponse] {
        [.init(LocalizedText("Submit answers"), role: .primary, route: .structured)]
    }

    static func mcpForm(isEmpty: Bool) -> [ConversationRequestResponse] {
        [
            .init(LocalizedText("Decline"), role: .destructive, route: .answer(.form(action: .decline))),
            .init(LocalizedText("Cancel"), role: .secondary, route: .answer(.form(action: .cancel))),
            .init(LocalizedText("Submit"), role: .primary,
                  route: isEmpty ? .answer(.form(action: .accept, content: .object([:]))) : .structured)
        ]
    }

    static var planReview: [ConversationRequestResponse] {
        [
            .init(LocalizedText("Keep planning"), role: .destructive, route: .structured),
            .init(LocalizedText("Approve plan"), role: .primary, route: .decision(.allow))
        ]
    }

    static func plain(providerActions: [PermissionRequestAction]) -> [ConversationRequestResponse] {
        guard !providerActions.isEmpty else {
            return [
                .init(LocalizedText("Deny"), role: .destructive, route: .decision(.deny)),
                .init(LocalizedText("Allow"), role: .primary, route: .decision(.allow))
            ]
        }
        let prominent = PermissionActionPreference.preferred(from: providerActions, decision: .allow)
        let allows = providerActions.filter { $0.decision == .allow }
        let ordered = providerActions.filter { $0.decision == .deny }
            + allows.filter { $0.id != prominent?.id } + allows.filter { $0.id == prominent?.id }
        return ordered.map { action in
            let role: ConversationRequestResponse.Role = action.decision == .deny ? .destructive
                : action.id == prominent?.id ? .primary : .secondary
            return .init(title: action.label, role: role, route: .providerAction(action), text: action.labelText)
        }
    }
}

struct ConversationAllowScope: Equatable {
    let name: String
    let scope: String

    init?(_ response: ConversationRequestResponse) {
        guard let text = response.text, let wording = Self.wording(text) else { return nil }
        name = wording.name.resolved
        scope = wording.scope.resolved
    }

    private static func wording(_ text: LocalizedText) -> (name: LocalizedText, scope: LocalizedText)? {
        let argument = text.args.first
        switch text.key {
        case "Allow for session":
            return (text, LocalizedText("Applies to this session only"))
        case "Allow and switch to %@ mode for this session":
            guard let mode = argument else { return nil }
            return (LocalizedText("Allow and switch"), LocalizedText("Switches this session to %@ mode", mode))
        case "Always allow in this project (saved to %@)":
            switch argument?.key {
            case ".claude/settings.local.json":
                #if os(macOS)
                return (LocalizedText("Always allow"), LocalizedText("Saves to local project settings on this Mac"))
                #else
                return (LocalizedText("Always allow"), LocalizedText("Saves to local project settings"))
                #endif
            case "shared .claude/settings.json":
                return (LocalizedText("Always allow"), LocalizedText("Saves to shared project settings"))
            default:
                return nil
            }
        case "Always allow in every project (saved to %@)":
            return (LocalizedText("Always allow"), LocalizedText("Saves to user settings for all projects"))
        case "Always allow commands starting with “%@”":
            guard let prefix = argument else { return nil }
            return (LocalizedText("Allow similar commands"), LocalizedText("Always allows commands starting with “%@”", prefix))
        case "Always allow %@":
            guard let host = argument else { return nil }
            return (LocalizedText("Always allow host"), LocalizedText("Always allows network access to %@", host))
        default:
            return nil
        }
    }
}

extension ConversationRequest {
    var outcomeDetail: String? {
        if let message = codexContext?.messages.first { return message }
        if let detail, !detail.isEmpty { return detail }
        return nil
    }

    var descriptionHeadline: String? {
        guard form == nil, case let .command(_, description)? = preview,
              let description, !description.isEmpty else { return nil }
        return description
    }

    var stateTitle: String {
        switch (form, state) {
        case (.choices?, .pending), (.freeText?, .pending), (.mcpForm?, .pending): L10n.string("Answer required")
        case (.choices?, .allowed), (.freeText?, .allowed), (.mcpForm?, .allowed),
             (.choices?, .answered), (.freeText?, .answered), (.mcpForm?, .answered): L10n.string("Answered")
        case (.planReview?, .pending): L10n.string("Plan review")
        case (.planReview?, .allowed): L10n.string("Plan approved")
        case (.planReview?, .denied): L10n.string("Planning continued")
        case (_, .pending): L10n.string("Approval required")
        case (_, .allowed): L10n.string("Allowed")
        case (_, .denied): L10n.string("Denied")
        case (_, .answered): L10n.string("Resolved")
        case (_, .expired): L10n.string("Expired")
        case (_, .rejected): L10n.string("Rejected")
        }
    }
}

extension ConversationRequest {
    static func providerOrder(
        _ lhs: ConversationRequest, _ rhs: ConversationRequest, itemPositions: [String: Int]
    ) -> Bool {
        let left = lhs.toolCallID.flatMap { itemPositions[$0] } ?? Int.max
        let right = rhs.toolCallID.flatMap { itemPositions[$0] } ?? Int.max
        if left != right { return left < right }
        return lhs.id.compare(rhs.id, options: [.numeric, .literal]) == .orderedAscending
    }
}
