import Foundation

enum CodexPlanImplementation {
    static let requestPrefix = "PLEASE IMPLEMENT THIS PLAN:"

    static func request(for plan: String) -> String {
        "\(requestPrefix)\n\(plan)"
    }

    static func isRequest(_ text: String) -> Bool {
        text.hasPrefix(requestPrefix)
    }

    static func offeredPlan(in turn: CodexTurnState) -> String? {
        guard turn.status == .completed else { return nil }
        for item in turn.items.reversed() {
            guard case let .plan(text) = item.content else { continue }
            let plan = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return plan.isEmpty ? nil : plan
        }
        return nil
    }
}
