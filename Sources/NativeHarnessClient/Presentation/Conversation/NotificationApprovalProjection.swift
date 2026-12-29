import Foundation

enum NotificationApprovalProjection {
    struct PendingRequest: Equatable, Sendable {
        let id: String
        let allowOnce: ConversationRequestRoute?
        var deny: ConversationRequestRoute? = nil
        var asksQuestion = false
        var declinedByMessage: ConversationRequestRoute? = nil
    }

    static func isRaisedBySubagent(_ requestID: String, codex: CodexTaskState?) -> Bool {
        guard let thread = codex?.serverRequestsByID[requestID]?.threadID, let main = codex?.thread?.id else { return false }
        return thread != main
    }

    static func asksQuestion(_ request: PermissionRequest) -> Bool {
        request.structured?.takesAnswer == true
    }

    static func asksQuestion(_ request: CodexServerRequestState) -> Bool {
        request.kind == .toolUserInput || request.kind == .mcpElicitation
    }

    static func pendingRequests(
        harness: HarnessKind,
        transcript: [TranscriptEntry],
        codex: CodexTaskState?
    ) -> [PendingRequest] {
        if harness == .codex {
            return (codex?.serverRequestsByID.values.filter { $0.resolution == .pending } ?? [])
                .sorted { $0.id.compare($1.id, options: [.numeric, .literal]) == .orderedAscending }
                .map { PendingRequest(id: $0.id, allowOnce: allowOnce(for: $0), deny: deny(for: $0),
                                      asksQuestion: asksQuestion($0), declinedByMessage: messageDecline(for: $0)) }
        }
        return transcript.compactMap { entry in
            guard case let .permission(request, .pending) = entry.content else { return nil }
            return PendingRequest(id: request.id, allowOnce: allowOnce(for: request), deny: deny(for: request),
                                  asksQuestion: asksQuestion(request), declinedByMessage: messageDecline(for: request))
        }
    }

    static func pendingRequest(for request: ConversationRequest) -> PendingRequest? {
        guard request.state == .pending, request.form == nil else { return nil }
        switch request.source {
        case let .transcript(entry):
            guard case let .permission(permission, _) = entry.content else { return nil }
            return PendingRequest(id: request.id, allowOnce: allowOnce(for: permission), deny: deny(for: permission),
                                  declinedByMessage: messageDecline(for: permission))
        case let .codexServerRequest(state):
            return PendingRequest(id: request.id, allowOnce: allowOnce(for: state), deny: deny(for: state),
                                  declinedByMessage: messageDecline(for: state))
        case .codexApproval:
            return nil
        }
    }

    static func messageDecline(for request: ConversationRequest) -> ConversationRequestRoute? {
        guard request.state == .pending else { return nil }
        switch request.source {
        case let .transcript(entry):
            guard case let .permission(permission, _) = entry.content else { return nil }
            return messageDecline(for: permission)
        case let .codexServerRequest(state):
            return messageDecline(for: state)
        case .codexApproval:
            return nil
        }
    }

    static func allowOnce(for request: PermissionRequest) -> ConversationRequestRoute? {
        guard request.structured == nil, !request.requiresInAppAnswer,
              request.detail != modeSwitchKind else { return nil }
        let route: ConversationRequestRoute
        if request.actions.isEmpty {
            route = .decision(.allow)
        } else {
            guard let action = PermissionActionPreference.preferred(from: request.actions, decision: .allow),
                  PermissionActionPreference.scope(id: action.id, intent: action.kind) == .once
            else { return nil }
            route = .providerAction(action)
        }
        let offered = ConversationRequestResponses.plain(providerActions: request.actions).map(\.route)
        return offered.contains(route) ? route : nil
    }

    static func deny(for request: PermissionRequest) -> ConversationRequestRoute? {
        allowOnce(for: request) == nil ? nil : messageDecline(for: request)
    }

    static func messageDecline(for request: PermissionRequest) -> ConversationRequestRoute? {
        guard !request.actions.isEmpty else { return .decision(.deny) }
        guard let action = PermissionActionPreference.preferred(from: request.actions, decision: .deny),
              PermissionActionPreference.scope(id: action.id, intent: action.kind) != .broad else { return nil }
        return .providerAction(action)
    }

    static func messageDecline(for request: CodexServerRequestState) -> ConversationRequestRoute? {
        guard request.resolution == .pending else { return nil }
        return CodexAdapter.stopAnswer(for: request.method).map { .codex($0) }
    }

    static func deny(for request: CodexServerRequestState) -> ConversationRequestRoute? {
        guard allowOnce(for: request) != nil else { return nil }
        let denials = CodexRequestResponseProjection.responses(for: request)
            .filter { $0.role == .destructive }.map(\.route)
        let plain: [ConversationRequestRoute] = [
            .codex(.command(.decline)), .codex(.fileChange(.decline)), .codex(.command(.cancel)),
            .codex(.fileChange(.cancel)), .codex(.legacyReview(.abort))
        ]
        return plain.first(where: denials.contains) ?? denials.first { route in
            if case .codex(.legacyReview(.denied)) = route { true } else { false }
        }
    }

    static func allowOnce(for request: CodexServerRequestState) -> ConversationRequestRoute? {
        guard request.resolution == .pending else { return nil }
        let route: ConversationRequestRoute
        switch request.kind {
        case .commandExecutionApproval: route = .codex(.command(.accept))
        case .fileChangeApproval: route = .codex(.fileChange(.accept))
        case .applyPatchApproval, .execCommandApproval: route = .codex(.legacyReview(.approved))
        case .permissionsApproval, .toolUserInput, .mcpElicitation, .dynamicToolCall,
             .authenticationRefresh, .attestation, .currentTime, .unknown:
            return nil
        }
        let offered = CodexRequestResponseProjection.responses(for: request).map(\.route)
        return offered.contains(route) ? route : nil
    }

    private static let modeSwitchKind = "switch_mode"
}

enum PersonsMessageAnswer {
    static let followUp = "Go by their message rather than this request; if it did not reach you with this result, "
        + "end your turn to receive it."

    static let denial = "The person sent a message instead of answering this request, so it did not run. They did not "
        + "refuse it. " + followUp + " Ask again if it is still needed."
}
