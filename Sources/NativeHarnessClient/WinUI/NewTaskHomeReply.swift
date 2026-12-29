import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class NewTaskHomeReplyPane {
    let view = Grid()
    var onOpen: (SessionRecord.ID) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onReplied: () -> Void = {}
    var onTab: (SessionRecord.ID) -> Bool = { _ in false }
    private(set) var sessionID: SessionRecord.ID?
    private(set) var hasKeyboard = false

    private let model: AppModel
    private lazy var pace = RedrawPace { [view] in WindowCover.shared.isBehind(view) }
    private let header = Grid()
    private let conversation: TaskConversationPane
    private let log: QAEventLog
    private lazy var beside = BesideConversation(conversation: conversation, agents: makeAgents(), log: log)
    private var generation = 0
    private var shownHeader: Header?

    private struct Header: Equatable {
        var title: String
        var harness: HarnessKind
        var status: String?
        var place: String
    }

    init(model: AppModel, conversation: TaskConversationPane, log: QAEventLog) {
        self.model = model
        self.conversation = conversation
        self.log = log
        make()
    }

    var links: ConversationLinks {
        get { conversation.timeline.links }
        set { conversation.timeline.links = newValue }
    }

    private func makeAgents() -> TaskAgentDoors {
        TaskAgentDoors(model: model, conversations: conversation.conversations, controls: TaskAgentControls(),
                       root: { [weak self] in self?.view })
    }

    private func make() {
        SidebarStyle.columns(view, [SidebarStyle.star])
        for _ in 0..<2 {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            view.rowDefinitions.append(row)
        }
        view.rowSpacing = 4
        header.columnSpacing = 8
        header.padding = Thickness(left: 10, top: 0, right: 0, bottom: 0)
        view.children.append(header)
        try? Grid.setRow(beside.view, 1)
        view.children.append(beside.view)

        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        conversation.onReplied = { [weak self] in self?.onReplied() }
        conversation.composer.onSent = { [weak self] in self?.onReplied() }
        conversation.composer.onEscape = { [weak self] in self?.onClose() }
        conversation.composer.onTab = { [weak self] in
            guard let self, let id = self.sessionID else { return false }
            return self.onTab(id)
        }
        conversation.composer.onContinueElsewhere = { [weak self] in self?.onOpen($0) }
    }

    func setHeight(_ height: Double) {
        if beside.view.height != height { beside.view.height = height }
    }

    var field: TextBox { conversation.composer.field }

    func focus() {
        conversation.composer.focus()
    }

    func openFind() -> Bool { beside.openFind() }

    func findNext(backward: Bool) -> Bool { beside.searched?.findNext(backward: backward) ?? false }

    func add(_ text: String) {
        conversation.composer.add(text)
    }

    func setPaused(_ paused: Bool) {
        beside.setPaused(paused)
    }

    func end() {
        show(nil)
        conversation.end()
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != sessionID else { return }
        sessionID = id
        generation += 1
        shownHeader = nil
        conversation.show(id)
        guard id != nil else { return }
        follow()
    }

    private func follow() {
        pace.draw { draw() }
    }

    private func draw() {
        guard let id = sessionID else { return }
        let current = generation
        let line = withObservationTracking {
            model.store.sessions.first { $0.id == id }.map { session in
                Header(title: session.title, harness: session.harness, status: SidebarTaskIndicatorProjection.status(
                    of: session, detail: model.taskAttentionDetails[id],
                    isShellBusy: model.shellBusySessionIDs.contains(id))?.accessibilityName,
                    place: model.taskPlaceNames()(session))
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.pace.drawSoon { [weak self] in self?.follow() }
            }
        }
        guard let line, line != shownHeader else { return }
        shownHeader = line
        drawHeader(line)
    }

    private func drawHeader(_ line: Header) {
        header.children.clear()
        header.columnDefinitions.clear()
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.star,
                                      SidebarStyle.auto, SidebarStyle.auto])
        header.children.append(ComposerParts.glyph(Self.replyGlyph, size: 11, color: WindowsTheme.accent))
        if let icon = HarnessIcon.element(for: line.harness, size: 14) {
            icon.verticalAlignment = .center
            try? Grid.setColumn(icon, 1)
            header.children.append(icon)
        }
        let title = ComposerParts.label(line.title, size: 14, color: WindowsTheme.text, weight: 600)
        HomeRows.shareRoom(of: header, name: title, column: 2)
        try? Grid.setColumn(title, 2)
        header.children.append(title)
        let facts = MiddleLabel(([line.place] + (line.status.map { [$0] } ?? [])).joined(separator: " · "),
                                size: 12, weight: 400, ending: line.status == nil ? .automatic : .from(" · ")).view
        try? Grid.setColumn(facts, 3)
        header.children.append(facts)
        let open = MailParts.iconButton(Self.openGlyph, name: L10n.string("Open task")) { [weak self] in
            guard let self, let id = self.sessionID else { return }
            self.onOpen(id)
        }
        try? Grid.setColumn(open, 4)
        header.children.append(open)
        let close = MailParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Close preview")) { [weak self] in
            self?.onClose()
        }
        try? Grid.setColumn(close, 5)
        header.children.append(close)
        try? AutomationProperties.setName(header, L10n.string("Conversation preview"))
    }

    private static let replyGlyph = "\u{E97A}"
    private static let openGlyph = "\u{E8A7}"
}
