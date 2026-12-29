import UWP
import WinUI

@MainActor
final class FolderMissingLine {
    let view = Border()
    var giveKeyboard: (@MainActor () -> Void)?
    private let detail = ConversationStyle.prose("", size: ConversationStyle.captionSize, tone: .secondary)
    private let row = WrappingRow(spacing: 6)
    private var buttons: [Button] = []
    private var titles: [String] = []
    private var notice: TaskFolderMissingNotice?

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
        words.children.append(ConversationStyle.prose(L10n.string("Task folder not found"), size: ConversationStyle.calloutSize,
                                                      semibold: true))
        words.children.append(detail)
        words.children.append(self.row.view)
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
        self.notice = notice
        if notice == nil, view.visibility == .visible, KeptKeyboard(in: row.view) != nil { handOnKeyboard() }
        view.visibility = notice == nil ? .collapsed : .visible
        guard let notice else { return }
        WholeWords.show(notice.detail, in: detail)
        let next = notice.actions.map(\.title), held = next == titles ? nil : KeptKeyboard(in: row.view)
        if next != titles {
            titles = next
            buttons = next.indices.map { index in
                SettingsGroup.button(next[index]) { [weak self] in self?.run(index) }
            }
            row.fill(buttons)
        }
        for button in buttons {
            let isKept = notice.isRecreating && button.focusState != .unfocused
            button.isEnabled = !notice.isRecreating || isKept
            button.opacity = isKept ? 0.5 : 1
        }
        if let held, !held.returns(to: row.view) { handOnKeyboard() }
    }

    private func handOnKeyboard() {
        if let giveKeyboard, !WindowKeyboard.waits(for: view, giveKeyboard) { giveKeyboard() }
    }

    private func run(_ index: Int) {
        guard let notice, !notice.isRecreating, notice.actions.indices.contains(index) else { return }
        notice.actions[index].run()
    }
}
