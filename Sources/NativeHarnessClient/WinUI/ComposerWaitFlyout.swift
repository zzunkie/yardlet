import UWP
import WinUI

@MainActor
final class ComposerWaitFlyout {
    let view = Flyout()
    private let content = StackPanel()

    init() {
        content.width = 200
        content.spacing = 8
        view.placement = .top
        InterfaceFonts.shared.fill(view, with: content)
    }

    func sayLoading() {
        let ring = ConversationStyle.spinner(size: 16)
        ring.horizontalAlignment = .center
        ring.isTabStop = true
        try? AutomationProperties.setName(ring, L10n.string("Loading"))
        ring.loaded.addHandler { sender, _ in _ = try? (sender as? ProgressRing)?.focus(.programmatic) }
        content.children.clear()
        content.children.append(ring)
    }

    func sayUnavailable(retry: @escaping @MainActor () -> Void) {
        let words = ConversationStyle.prose(L10n.string("Models unavailable"), size: 12, tone: .secondary, selectable: false)
        words.horizontalAlignment = .center
        let button = ConversationStyle.grayButton(L10n.string("Retry"), action: retry)
        button.horizontalAlignment = .center
        content.children.clear()
        content.children.append(words)
        content.children.append(button)
    }
}
