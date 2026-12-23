import Foundation
import UWP
import WinUI

@MainActor
final class SplitTitle {
    let view = DropDownButton()
    private let text = TextBlock()
    private var title: String?

    init(menu: MenuFlyout) {
        text.fontSize = 13
        text.fontWeight = UWP.FontWeight(weight: 500)
        text.foreground = WindowsTheme.text.brush
        text.textWrapping = .noWrap
        text.textTrimming = .characterEllipsis
        text.maxLines = 1
        view.content = text
        SidebarStyle.stylePlain(view)
        view.horizontalAlignment = .left
        view.verticalAlignment = .center
        view.cornerRadius = ConversationStyle.corners(6)
        view.padding = Thickness(left: 8, top: 4, right: 6, bottom: 4)
        view.margin = Thickness(left: 4, top: 0, right: 12, bottom: 0)
        view.maxWidth = 560
        view.flyout = menu
        view.visibility = .collapsed
    }

    func show(_ next: String?) {
        guard next != title else { return }
        title = next
        view.visibility = next == nil ? .collapsed : .visible
        guard let next else { return }
        text.text = next
        try? AutomationProperties.setName(view, L10n.format("Split view: %@", next))
        try? ToolTipService.setToolTip(view, next)
    }
}
