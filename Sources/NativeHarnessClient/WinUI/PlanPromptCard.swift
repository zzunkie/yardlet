import Foundation
import WinUI

@MainActor
final class PlanPromptCard {
    let view = Border()
    var implement: @MainActor () -> Void = {}
    var askForChanges: (@MainActor (String) -> Void)? {
        didSet { if (askForChanges == nil) != (oldValue == nil) { draw() } }
    }
    var wait: String? { didSet { if wait != oldValue { refresh() } } }
    private let content = StackPanel()
    private let memory: ConversationTurnMemory
    private var field: TextBox?
    private var changes: Button?
    private var refreshers: [() -> Void] = []

    init(_ memory: ConversationTurnMemory) {
        self.memory = memory
        content.spacing = RequestLook.design.gap
        RequestDesignParts.dress(view, isFloating: false)
        view.child = content
        try? AutomationProperties.setName(view, L10n.string("Proposed plan"))
        draw()
    }

    var heldFocus: HeldFocus? { HeldFocus([field].compactMap(\.self)) }

    private func draw() {
        content.children.clear()
        refreshers = []
        field = nil
        changes = nil
        content.children.append(RequestDesignParts.header(ConversationStyle.Glyph.list, L10n.string("Proceed with this plan?"),
                                                          isWhole: true))
        if let words = memory.planWords, askForChanges != nil { explain(words) } else { ask() }
        refresh()
    }

    private func ask() {
        var items: [RequestAnswerRow.Item] = []
        if askForChanges != nil {
            let button = PlanParts.changesButton { [weak self] in self?.turn(explaining: true) }
            changes = button
            items.append(.init(button))
        }
        let button = RequestParts.button(L10n.string("Proceed"), isPrimary: true, look: .design) { [weak self] in
            guard let self, self.wait == nil else { return }
            self.implement()
        }
        RequestCard.suppressFocusVisual(button)
        items.append(held(button) { true })
        content.children.append(RequestAnswerRow.make(items))
    }

    private func explain(_ words: String) {
        let send: @MainActor () -> Void = { [weak self] in self?.sendChanges() }
        let field = TextBox(), title = L10n.string("What should change?")
        RequestCard.suppressFocusVisual(field)
        RequestParts.styleField(field, look: .design)
        field.placeholderText = title
        RequestParts.takeLines(in: field, showing: words, enter: send)
        try? AutomationProperties.setName(field, title)
        field.textChanged.addHandler { [weak self] _, _ in self?.refresh() }
        DroppedWords.take(on: field)
        self.field = field
        content.children.append(field)
        let cancel = RequestDesignParts.quietButton(L10n.string("Cancel")) { [weak self] in self?.turn(explaining: false) }
        let button = RequestParts.button(L10n.string("Send"), isPrimary: true, look: .design, action: send)
        RequestCard.suppressFocusVisual(button)
        let sending = held(button) { [weak self] in self?.typed.isEmpty == false }
        content.children.append(RequestAnswerRow.make([.init(cancel), sending]))
    }

    private func held(_ button: Button, isReady: @escaping @MainActor () -> Bool) -> RequestAnswerRow.Item {
        let waiting = WaitingButton(button)
        refreshers.append { [unowned self] in waiting.show(isReady: self.wait == nil && isReady(), reason: self.wait) }
        return .init(waiting, of: button)
    }

    private var typed: String {
        field.map { FeedbackDialog.lines($0.text).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }

    private func refresh() {
        if let field { memory.planWords = FeedbackDialog.lines(field.text) }
        for refresher in refreshers { refresher() }
    }

    private func turn(explaining: Bool) {
        memory.planWords = explaining ? "" : nil
        draw()
        try? view.updateLayout()
        let next: WinUI.Control? = explaining ? field : changes
        _ = try? next?.focus(.programmatic)
        if !explaining { changes?.leaveOutQuickPress() }
    }

    private func sendChanges() {
        let words = typed
        guard wait == nil, !words.isEmpty, let askForChanges else { return }
        turn(explaining: false)
        askForChanges(words)
    }
}
