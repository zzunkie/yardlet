import Foundation

struct ConversationRequestControls: Equatable {
    var denials: [ConversationRequestResponse] = []
    var widerAllows: [ConversationRequestResponse] = []
    var primary: ConversationRequestResponse?
    var others: [ConversationRequestResponse] = []

    init(_ responses: [ConversationRequestResponse]) {
        for response in responses {
            switch response.role {
            case .destructive: denials.append(response)
            case .secondary: widerAllows.append(response)
            case .primary where primary == nil: primary = response
            case .primary: others.append(response)
            }
        }
        if let index = denials.firstIndex(where: \.route.isPlainDenial), index > 0 {
            denials.insert(denials.remove(at: index), at: 0)
        }
    }

    var primaryTitle: String? {
        guard let primary else { return nil }
        return Self.allowsOnce(primary.route) ? L10n.string("Allow once") : primary.title
    }

    static func allowsOnce(_ route: ConversationRequestRoute) -> Bool {
        switch route {
        case .decision(.allow): true
        case let .providerAction(action):
            action.decision == .allow && PermissionActionPreference.scope(id: action.id, intent: action.kind) == .once
        case .codex(.command(.accept)), .codex(.fileChange(.accept)), .codex(.legacyReview(.approved)):
            true
        case let .codex(.permissions(_, scope, _)): scope == .turn
        default: false
        }
    }

    static func scopeLine(_ response: ConversationRequestResponse) -> (name: String, scope: String?) {
        guard let scope = ConversationAllowScope(response) else { return (response.title, nil) }
        return (scope.name, scope.scope)
    }
}

enum ConversationRequestClosure: Equatable {
    case handledElsewhere
    case timedOut
    case runtimeStopped(String)

    var title: String {
        switch self {
        case .handledElsewhere: L10n.string("Handled elsewhere")
        case .timedOut: L10n.string("Timed out")
        case .runtimeStopped: L10n.string("Expired")
        }
    }
}

extension ConversationRequest {
    var closure: ConversationRequestClosure? {
        switch state {
        case let .expired(message):
            guard let message, !message.isEmpty else { return .handledElsewhere }
            return Self.mentionsTimeout(message) ? .timedOut : .runtimeStopped(message)
        case let .rejected(message):
            return Self.mentionsTimeout(message) ? .timedOut : nil
        default:
            return nil
        }
    }

    var isPlainProviderPermission: Bool {
        guard form == nil, case let .transcript(entry) = source, case let .permission(permission, _) = entry.content
        else { return false }
        return permission.structured == nil
    }

    var workingDirectory: String? {
        codexContext?.fields.first { $0.id == "cwd" }?.text
    }

    private static func mentionsTimeout(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("timed out") || lowered.contains("timeout")
    }
}

struct ConversationPlanProceed: Equatable {
    struct Mode: Equatable, Identifiable {
        let value: String
        let name: String
        var id: String { value }
        var proceedTitle: String { L10n.format("Proceed with “%@”", name) }
    }

    let modes: [Mode]

    static let claude = ConversationPlanProceed(modes: ClaudePermissionMode.selectable.compactMap { value in
        guard value != ClaudePermissionMode.plan, let name = ClaudePermissionMode.displayName(value) else { return nil }
        return Mode(value: value, name: name)
    })
}

extension ConversationPlanProceed {
    static func offered(by harness: HarnessKind) -> ConversationPlanProceed? {
        harness == .claudeCode ? claude : nil
    }
}

extension ConversationRequestControls {
    static func takesDenialReasons(_ harness: HarnessKind) -> Bool {
        harness == .claudeCode
    }
}
