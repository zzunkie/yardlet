import Foundation
import UWP
import WinUI

@MainActor
final class BesideConversation {
    let view = Grid()
    let conversation: TaskConversationPane
    private let details: TaskDetailPanes
    private let log: QAEventLog
    private let cover = Grid()
    private let title = ComposerParts.label("", size: 12, weight: 600)
    private let back = SidePanelParts.headerButton("\u{E72B}", "Back to conversation")
    private let actions = StackPanel()
    private let slot = Border()
    private var shown: (detail: TaskSideDetail, owner: SessionRecord.ID, pane: any TaskSideDetailPane)?

    init(conversation: TaskConversationPane, agents: TaskAgentDoors, log: QAEventLog) {
        self.conversation = conversation
        details = agents.details
        self.log = log
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            cover.rowDefinitions.append(row)
        }
        let head = Grid()
        head.padding = Thickness(left: 8, top: 4, right: 8, bottom: 4)
        head.columnSpacing = 6
        head.borderBrush = WindowsTheme.separator.brush
        head.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        SidebarStyle.columns(head, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        title.verticalAlignment = .center
        title.textTrimming = .characterEllipsis
        actions.orientation = .horizontal
        actions.spacing = 2
        for (index, part) in ([back, title, actions] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(index))
            head.children.append(part)
        }
        cover.children.append(head)
        try? Grid.setRow(slot, 1)
        cover.children.append(slot)
        cover.visibility = .collapsed
        view.children.append(conversation.view)
        view.children.append(cover)
        conversation.onRead = { [weak self] in self?.keep(to: $0?.id) }
        conversation.onDraw = { [weak self, weak conversation] session in
            guard let conversation else { return }
            conversation.timeline.agents = session.map { agents.actions(for: $0, in: conversation.windowID) { self?.open($0) } }
        }
        agents.connect(conversation) { [weak self] in self?.open($0) }
        back.click.addHandler { [weak self] _, _ in self?.goBack() }
        cover.keyDown.addHandler { [weak self] _, args in
            guard let args, args.key == .escape else { return }
            args.handled = true
            self?.goBack()
        }
    }

    func setPaused(_ paused: Bool) {
        conversation.setPaused(paused)
        shown?.pane.setPaused(paused)
    }

    var searched: ConversationTimeline? { shown.map { $0.pane.searched } ?? conversation.timeline }

    func openFind() -> Bool {
        shown.map { $0.pane.searched?.openFind() ?? false } ?? conversation.openFind()
    }

    private func open(_ detail: TaskSideDetail) {
        guard let owner = conversation.sessionID, shown?.detail != detail || shown?.owner != owner,
              let pane = details.make(detail, in: owner, links: conversation.timeline.links) else { return }
        leave()
        shown = (detail, owner, pane)
        title.text = detail.title
        for action in pane.headerActions { actions.children.append(action) }
        slot.child = pane.view
        conversation.view.visibility = .collapsed
        cover.visibility = .visible
        log.write("conversation in the panel: opened \(QAEventLog.masked(detail.title))")
        try? view.updateLayout()
        _ = try? back.focus(.programmatic)
    }

    private func keep(to session: SessionRecord.ID?) {
        if let shown, shown.owner != session { leave() }
    }

    private func goBack() {
        guard shown != nil else { return }
        leave()
        log.write("conversation in the panel: back")
        try? view.updateLayout()
        conversation.composer.focus()
    }

    private func leave() {
        shown?.pane.close()
        shown = nil
        actions.children.clear()
        slot.child = nil
        cover.visibility = .collapsed
        conversation.view.visibility = .visible
    }
}
