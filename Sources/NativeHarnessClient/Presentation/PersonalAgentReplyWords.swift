import Foundation

extension PersonalAgentReplyQuote {
    var words: String {
        switch self {
        case let .text(text): text
        case .attachment: L10n.string("Attachment")
        case .deleted: L10n.string("Message deleted")
        }
    }

    var line: String { words.split(whereSeparator: \.isNewline).joined(separator: " ") }
}

enum PersonalAgentReplyWords {
    static func title(_ count: Int?) -> String {
        switch count {
        case nil: L10n.string("View replies")
        case 1?: L10n.string("1 reply")
        case let value?: L10n.format("%lld replies", Int64(value))
        }
    }
}

@MainActor
struct PersonalAgentReplyReadAhead {
    private var last: (cursor: PersonalAgentReplyThread.Cursor, count: Int)?

    mutating func shouldRead(_ thread: PersonalAgentReplyThread) -> Bool {
        guard thread.hasRead, !thread.isLoadingOlder, thread.olderFailure == nil, case .before = thread.cursor else { return false }
        if let last, last.cursor == thread.cursor || thread.messages.count <= last.count { return false }
        last = (thread.cursor, thread.messages.count)
        return true
    }
}
