import UWP
import WinUI

@MainActor
struct ShowMoreButton {
    let view: Button
    private let words = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                               wraps: false)

    init(action: @escaping @MainActor () -> Void) {
        view = ConversationStyle.plainButton(words, name: "", action: action)
    }

    func show(_ count: Int) {
        let title = L10n.format("Show %lld more", Int64(count))
        guard words.text != title else { return }
        words.text = title
        try? AutomationProperties.setName(view, title)
    }
}
