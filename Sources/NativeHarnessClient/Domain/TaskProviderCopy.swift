import Foundation

enum TaskProviderCopy: Sendable {
    case deletedIfAttached
    case kept
    case deleted

    struct Unsupported: LocalizedError {
        let harness: HarnessKind

        var errorDescription: String? {
            L10n.format("%@ cannot delete its saved conversations from Yardlet.", harness.displayName)
        }
    }

    static func canDelete(_ harness: HarnessKind) -> Bool { harness == .codex }
}
