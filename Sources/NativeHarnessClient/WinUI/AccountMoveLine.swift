import Foundation
import UWP
import WinUI

@MainActor
final class AccountMoveLine {
    let view = Grid()
    private let words = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, wraps: false)
    private var cancel: Button?
    private var notice: TaskAccountMoveNotice?

    init(_ notice: TaskAccountMoveNotice? = nil) {
        view.columnSpacing = 8
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let mark = ConversationStyle.icon("\u{E77B}", size: 12)
        mark.verticalAlignment = .center
        view.children.append(mark)
        words.textTrimming = .characterEllipsis
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        view.children.append(words)
        let title = ConversationStyle.text(L10n.string("Cancel"), size: ConversationStyle.captionSize, selectable: false,
                                           wraps: false)
        let cancel = ConversationStyle.plainButton(title, name: L10n.string("Cancel account change")) { [weak self] in
            self?.notice?.cancel()
        }
        cancel.horizontalAlignment = .left
        try? Grid.setColumn(cancel, 2)
        view.children.append(cancel)
        self.cancel = cancel
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self, let cancel = self.cancel else { return }
            self.words.maxWidth = max(60, self.view.actualWidth - cancel.actualWidth - 40)
        }
        show(notice)
    }

    func show(_ notice: TaskAccountMoveNotice?) {
        self.notice = notice
        view.visibility = notice == nil ? .collapsed : .visible
        words.text = notice?.text ?? ""
    }
}
