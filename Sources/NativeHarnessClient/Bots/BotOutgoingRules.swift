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

    private static let standingWords = ["always", "session", "persist", "remember", "forever", "rule", "project"]
}
