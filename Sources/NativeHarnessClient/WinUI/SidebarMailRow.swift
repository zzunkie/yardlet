import UWP
import WinUI

@MainActor
final class SidebarMailRow {
    let entry: SidebarItem
    private let mark = Ellipse()
    private var isMarked = false

    init() {
        entry = SidebarList.actionRow(glyph: MailParts.Glyph.mail, title: L10n.string("Mail"),
                                      height: SidebarStyle.homeRowHeight, glyphSize: 12,
                                      glyphColor: WindowsTheme.secondaryText)
        mark.width = 6
        mark.height = 6
        mark.fill = WindowsTheme.accent.brush
        mark.horizontalAlignment = .right
        mark.verticalAlignment = .center
        mark.margin = Thickness(left: 0, top: 0, right: 6, bottom: 0)
        mark.isHitTestVisible = false
        mark.visibility = .collapsed
        guard let row = entry.view.content as? Grid else { return }
        try? Grid.setColumn(mark, 1)
        row.children.append(mark)
    }

    func show(hasUnseenMail: Bool) {
        guard hasUnseenMail != isMarked else { return }
        isMarked = hasUnseenMail
        mark.visibility = hasUnseenMail ? .visible : .collapsed
        try? AutomationProperties.setItemStatus(entry.view, hasUnseenMail ? L10n.string("Unread") : "")
    }
}
