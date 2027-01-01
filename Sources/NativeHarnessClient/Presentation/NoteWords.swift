import Foundation

enum NoteWords {
    static func status(_ status: NoteBook.Status, isOpen: Bool) -> String? {
        switch status {
        case .idle, .saved: isOpen ? L10n.string("Saved") : nil
        case .edited: L10n.string("Edited")
        case .saving: L10n.string("Saving…")
        case let .failed(message): message
        }
    }

    static func conflict(_ conflict: NoteBook.Conflict) -> String {
        conflict == .changed ? L10n.string("This note changed in another app. Your edits are kept here.")
            : L10n.string("This note was moved or deleted in another app. Your edits are kept here.")
    }

    static func request(isAsking: Bool, hasSelection: Bool) -> String {
        if isAsking { return L10n.string("Revising the selection…") }
        return L10n.string(hasSelection ? "Ask to revise the selection" : "Ask about this note")
    }
}
