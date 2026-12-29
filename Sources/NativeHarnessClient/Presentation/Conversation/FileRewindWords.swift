import Foundation

extension ClaudeConversationPoint {
    var title: String {
        guard !text.isEmpty else { return L10n.string("Attached context") }
        return String(summary.prefix(100))
    }

    private var summary: String {
        if let message = TaskMessage.parse(text) {
            return L10n.format("%@: %@", message.senderLabel, message.body)
        }
        if let notice = YardletSystemNotice.parse(text) { return notice.label }
        return ClaudeBashMessage.summary(of: text) ?? text
    }
}

extension HarnessFileRewindResult {
    var isRestored: Bool { canRewind && inFlight != true }

    var changedLines: String? {
        guard let insertions, let deletions else { return nil }
        return "+\(insertions) / −\(deletions)"
    }

    var skippedLinksText: String? {
        guard let skippedLinks, skippedLinks > 0 else { return nil }
        return L10n.format("Skipped links: %d", skippedLinks)
    }

    var spokenLines: [String] {
        let files = filesChanged.map { $0.isEmpty ? [L10n.string("No file changes.")] : Array($0.prefix(Self.spokenFiles)) }
        let running = inFlight == true ? L10n.string("File restore is still running.") : nil
        return [error].compactMap(\.self) + (files ?? []) + [changedLines, skippedLinksText, running].compactMap(\.self)
    }

    private static var spokenFiles: Int { 5 }
}
