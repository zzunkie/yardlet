import Foundation
import UWP
import WinUI

@MainActor
final class AccountMoveLine {
    let view = Grid()
    var giveKeyboard: (@MainActor () -> Void)?
    var onLoseKeyboard: (@MainActor () -> Void)?
    private let words = MiddleLabel(size: ConversationStyle.captionSize, weight: 400)
    private var cancel: Button?
    private var notice: TaskAccountMoveNotice?
    private lazy var late = LateSign { [weak self] _ in self?.showView() }

    init(_ notice: TaskAccountMoveNotice? = nil) {
        view.columnSpacing = 8
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let mark = ConversationStyle.icon("\u{E77B}", size: 12)
        mark.verticalAlignment = .center
        view.children.append(mark)
        try? Grid.setColumn(words.view, 1)
        view.children.append(words.view)
        let title = ConversationStyle.text(L10n.string("Cancel"), size: ConversationStyle.captionSize, selectable: false,
                                           wraps: false)
        let cancel = ConversationStyle.plainButton(title, name: L10n.string("Cancel account change")) { [weak self] in
            guard let self else { return }
            if let giveKeyboard = self.giveKeyboard, KeptKeyboard.pressed(self.cancel) { Task { giveKeyboard() } }
            self.notice?.cancel()
        }
        cancel.horizontalAlignment = .left
        try? Grid.setColumn(cancel, 2)
        view.children.append(cancel)
        self.cancel = cancel
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self, let cancel = self.cancel else { return }
            let button = cancel.visibility == .visible ? cancel.actualWidth : 0
            self.words.view.maxWidth = max(60, self.view.actualWidth - button - 40)
        }
        show(notice)
    }

    private func showView() {
        let isDue = notice.map { !$0.isUnderway || view.visibility == .visible || late.isShown } ?? false
        view.visibility = isDue ? .visible : .collapsed
    }

    func show(_ notice: TaskAccountMoveNotice?) {
        self.notice = notice
        words.show(notice?.text ?? "")
        if notice?.isUnderway != false, let cancel, let held = KeptKeyboard(in: cancel) {
            let leave = held.isByPointer ? giveKeyboard : onLoseKeyboard
            leave?()
        }
        cancel?.visibility = notice?.isUnderway == true ? .collapsed : .visible
        late.show(notice?.isUnderway == true && view.visibility == .collapsed)
        showView()
    }
}
