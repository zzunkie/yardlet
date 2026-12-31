import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class SideChatPane {
    let view = Grid()
    private let model: AppModel
    let beside: BesideConversation
    private let log: QAEventLog
    private let identity = StackPanel()
    private let slot = Border()
    private lazy var start = ConversationStyle.grayButton(L10n.string("Side chat")) { [weak self] in self?.open() }
    private var startHolder: StackPanel?
    private var parentID: SessionRecord.ID?
    private var asking: Set<SessionRecord.ID> = []
    private var reads = 0
    private var shown: SideChatReading?
    private var keyboard: KeyboardPromise?

    private var conversation: TaskConversationPane { beside.conversation }

    init(model: AppModel, beside: BesideConversation, log: QAEventLog) {
        self.model = model
        self.beside = beside
        self.log = log
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        identity.orientation = .horizontal
        identity.spacing = 6
        identity.margin = Thickness(left: 20, top: 6, right: 20, bottom: 6)
        view.children.append(identity)
        try? Grid.setRow(slot, 1)
        view.children.append(slot)
        start.horizontalAlignment = .center
        view.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
        KeyboardRest.prepare(view)
        conversation.onResume = { [weak self] in self?.markRead() }
    }

    func show(_ parent: SessionRecord.ID?) {
        guard parent != parentID else { return }
        parentID = parent
        shown = nil
        keyboard = nil
        read()
    }

    func open() {
        guard let parentID, let parent = model.store.sessions.first(where: { $0.id == parentID }),
              asking.insert(parentID).inserted else { return }
        keyboard = WindowKeyboard.promise()
        read()
        giveKeyboard()
        Task {
            await model.branch(parent, placement: .sidePanel)
            asking.remove(parentID)
            read()
        }
    }

    private func read() {
        reads += 1
        let read = reads
        guard let parentID else { return draw(nil) }
        let next = withObservationTracking {
            SideChatReading(of: parentID, in: model, isAsking: asking.contains(parentID))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.read()
            }
        }
        draw(next)
    }

    private func draw(_ next: SideChatReading?) {
        guard next != shown || next == nil else { return }
        let before = shown
        shown = next
        drawIdentity(next?.harness)
        if next?.child != before?.child || next == nil { conversation.show(next?.child) }
        if next?.child != nil {
            if before?.child == nil { slot.child = beside.view }
            markRead()
        } else {
            if next?.isOpening == true, KeptKeyboard(in: start) != nil { KeyboardRest.take(in: view) }
            slot.child = next.map(placeholder)
        }
        if let next, next.child != nil || !next.isOpening, KeyboardRest.has(view) { keyboard = WindowKeyboard.promise() }
        giveKeyboard()
    }

    private func markRead() {
        guard let shown, shown.isUnread, let child = shown.child, !conversation.isPaused else { return }
        if let window = TaskKeys.window(of: view), !WindowsSight.isSeen(window) {
            return WindowsSight.shared.whenSeen(window, .panel, child) { [weak self] in self?.markRead() }
        }
        Task { await model.store.markRead(id: child) }
    }

    private func drawIdentity(_ harness: HarnessKind?) {
        identity.children.clear()
        guard let harness else { return }
        if let icon = HarnessIcon.element(for: harness, size: 14) {
            icon.verticalAlignment = .center
            identity.children.append(icon)
        }
        identity.children.append(ComposerParts.label(harness.displayName, size: 12, weight: 400))
    }

    private func placeholder(_ reading: SideChatReading) -> UIElement {
        guard !reading.isOpening else { return SidePanelParts.loading(L10n.string("Loading…")) }
        let title = L10n.string(reading.error == nil ? "Side chat" : "Retry")
        start.content = title
        try? AutomationProperties.setName(start, title)
        startHolder?.children.clear()
        let stack = reading.error.map { SidePanelParts.emptyState(title: $0, detail: nil, glyph: nil) } ?? StackPanel()
        stack.verticalAlignment = .center
        stack.children.append(start)
        startHolder = stack
        return stack
    }

    func takeKeyboard() {
        keyboard = WindowKeyboard.promise()
        giveKeyboard()
    }

    private func giveKeyboard() {
        guard let keyboard, view.isLoaded, let shown, shown.child != nil || !shown.isOpening,
              WindowKeyboard.keeps(keyboard, in: view, later: { [weak self] in self?.giveKeyboard() }) else { return }
        self.keyboard = nil
        try? view.updateLayout()
        if shown.child != nil {
            conversation.composer.focus()
        } else {
            _ = try? start.focus(.programmatic)
        }
    }
}

struct SideChatReading: Equatable {
    var harness: HarnessKind
    var child: SessionRecord.ID?
    var isOpening: Bool
    var error: String?
    var isUnread: Bool

    @MainActor
    init?(of parentID: SessionRecord.ID, in model: AppModel, isAsking: Bool) {
        guard let parent = model.store.sessions.first(where: { $0.id == parentID }) else { return nil }
        let childID = model.taskWorkspaces.state(for: parentID).sideChatSessionID
        let child = model.store.sessions.first { $0.id == childID && $0.id != parentID }
        harness = child?.harness ?? parent.harness
        self.child = child?.id
        isOpening = isAsking || model.openingSideChats.contains(parentID)
        error = model.sideChatErrors[parentID]
        isUnread = child?.hasUnreadUpdate == true
    }
}
