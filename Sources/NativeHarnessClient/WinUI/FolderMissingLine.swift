import UWP
import WinUI

@MainActor
final class FolderMissingLine {
    let view = Border()
    private let detail = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary)
    private let buttons = WrappingRow(spacing: 6)

    init(_ notice: TaskFolderMissingNotice? = nil) {
        let row = Grid()
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        let mark = ConversationStyle.icon(ComposerParts.Glyph.folder, size: 14)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        row.children.append(mark)
        let words = StackPanel()
        words.spacing = 4
        words.children.append(ConversationStyle.text(L10n.string("Task folder not found"), size: ConversationStyle.calloutSize,
                                                     semibold: true))
        words.children.append(detail)
        words.children.append(buttons.view)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        view.child = row
        view.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        view.cornerRadius = ComposerParts.corners(10)
        view.background = WindowsTheme.subtleFill.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        show(notice)
    }

    func show(_ notice: TaskFolderMissingNotice?) {
        view.visibility = notice == nil ? .collapsed : .visible
        guard let notice else { return }
        detail.text = notice.detail
        buttons.fill(notice.actions.map { action in
            let button = SettingsGroup.button(action.title, action: action.run)
            button.fontSize = 12
            button.isEnabled = !notice.isRecreating
            return button
        })
    }
}
