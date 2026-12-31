import Foundation
import WinSDK

@MainActor
enum WindowsBeep {
    static func refuse(_ words: String, about subject: LocalRefusals.Subject = .other) {
        LocalRefusals.shared.tell(words, about: subject)
        refuse()
    }

    static func refuse(_ place: WorkspaceFilePlace, of url: URL) {
        let isFull = if case .file = place { true } else { false }
        refuse(isFull ? L10n.string("Tab limit reached. Close a tab to open a new one.")
            : L10n.format("%@ could not be opened.", url.lastPathComponent), about: .opening)
    }

    static func refuses(held isHeld: Bool) -> Bool {
        if isHeld {
            refuse(L10n.string("This task is still busy with something else. Try again in a moment."), about: .holding)
        } else {
            LocalRefusals.shared.clear(.holding)
        }
        return isHeld
    }

    static func refuse() {
        guard !QABackground.holds("a beep") else { return }
        _ = MessageBeep(UINT(MB_OK))
    }
}
