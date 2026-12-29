import Foundation

enum BotOutgoingRules {
    static let neverForBots: Set<String> = [
        "payment", "purchase", "pay", "buy", "checkout", "order", "transfer", "approval", "approve", "permission"
    ]

    static func kind(named name: String) throws -> BotDraftKind {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let kind = BotDraftKind(rawValue: key) else {
            throw BotDraftRefusal.notOutgoing(neverForBots.contains(key)
                ? "A bot can never make payments or purchases, or answer another task's requests"
                : "Unknown kind \(name); use mail, invite, message or post")
        }
        return kind
    }

    static func forBotSession(_ request: PermissionRequest) -> PermissionRequest {
        PermissionRequest(id: request.id, title: request.title, detail: request.detail, command: request.command,
                          actions: request.actions.filter { !grantsBeyondThisCall($0) },
                          structured: request.structured, toolCallID: request.toolCallID, preview: request.preview,
                          requiresInAppAnswer: request.requiresInAppAnswer)
    }

    static func grantsBeyondThisCall(_ action: PermissionRequestAction) -> Bool {
        guard action.decision == .allow else { return false }
        let words = [action.id, action.kind ?? ""].joined(separator: " ").lowercased()
        return standingWords.contains { words.contains($0) }
    }

    static func choice(for request: PermissionRequest, decision: PermissionDecision) -> BotPermissionChoice {
        guard decision == .allow else { return .deny }
        guard !request.actions.isEmpty else { return .allow }
        let kept = forBotSession(request).actions.filter { $0.decision == .allow }
        guard let action = PermissionActionPreference.preferred(from: kept, decision: .allow) else { return .deny }
        return .allowOnly(action.id)
    }

    private static let standingWords = [
        "always", "session", "persist", "remember", "forever", "rule", "project", "policy", "amend", "task",
        "conversation", "trust", "workspace", "folder"
    ]
}

enum BotPermissionChoice: Equatable, Sendable {
    case deny
    case allow
    case allowOnly(String)
}
