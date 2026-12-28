import Observation
import UWP
import WinUI

@MainActor
final class AgentOptionQuestion {
    typealias Ask = @MainActor (PersonalAgentConfirmation, _ confirm: @escaping @MainActor () -> Void) -> Void

    struct Doors {
        var choose: @MainActor (_ messageID: String, _ index: Int) -> Void
        var retry: @MainActor () -> Void
        var ask: Ask
    }

    private struct Reading: Equatable {
        var isEnabled = false
        var chosen: Int?
        var isSending = false
        var problem: String?
        var waitsHere = false
    }

    private static let widest: Double = 420

    let view = Grid()
    private let rows = StackPanel()
    private lazy var place = KeyboardPlace(rows)
    private var buttons: [Button] = []
    private var recovery: [Button] = []
    private(set) var state: PersonalAgentOptionState
    private let messageID: String
    let reply: PersonalAgentOptionReply
    private let doors: Doors
    private var host: StackPanel?
    private var reading: Reading?
    private var isClosed = false

    init(_ state: PersonalAgentOptionState, messageID: String, reply: PersonalAgentOptionReply, doors: Doors) {
        self.state = state
        self.messageID = messageID
        self.reply = reply
        self.doors = doors
        let column = ColumnDefinition()
        column.width = SidebarStyle.star
        column.maxWidth = Self.widest
        view.columnDefinitions.append(column)
        rows.spacing = 6
        view.children.append(place.view)
        follow()
    }

    func show(_ next: PersonalAgentOptionState) {
        guard next != state else { return }
        state = next
        reading = nil
        follow()
    }

    func claimed(by panel: StackPanel) -> FrameworkElement {
        if let host, host !== panel { place.move(holding: buttons + recovery) }
        host = ConversationCardPlacement.claim(view, for: panel, from: host)
        return view
    }

    func close() { isClosed = true }

    private func follow() {
        guard !isClosed else { return }
        let next = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard next != reading else { return }
        reading = next
        draw(next)
    }

    private func read() -> Reading {
        let waitsHere = reply.pending?.replyToMessageID == messageID, isAsked = reply.question == messageID
        var next = Reading(chosen: state.chosen ?? (waitsHere ? reply.pending?.optionSelection : nil), waitsHere: waitsHere)
        next.isEnabled = !state.isAnswered && reply.pending == nil && !reply.isSending && !reply.storageFailed
        if reply.isSending, waitsHere || isAsked {
            next.isSending = true
        } else if waitsHere, let problem = reply.problem {
            next.problem = PersonalAgentOptionReply.words(whileWaiting: problem)
        } else if reply.pending == nil, isAsked, let problem = reply.problem {
            next.problem = PersonalAgentOptionReply.words(for: problem)
        }
        return next
    }

    private var focused: Int? { buttons.firstIndex { $0.focusState != .unfocused } }

    private func draw(_ next: Reading) {
        let index = focused, hadKeyboard = place.hasKeyboard || HeldFocus(buttons + recovery) != nil
        if hadKeyboard { place.hold() }
        fill(next)
        guard hadKeyboard, next.isEnabled, let index = index ?? next.chosen, buttons.indices.contains(index) else { return }
        try? view.updateLayout()
        _ = try? buttons[index].focus(.programmatic)
    }

    private func fill(_ next: Reading) {
        let options = state.picker.options, chosen = next.chosen.flatMap { options.indices.contains($0) ? options[$0] : nil }
        try? AutomationProperties.setName(place.view, chosen ?? "")
        rows.children.clear()
        recovery = []
        buttons = options.enumerated().map { index, option in
            row(option, index: index, isChosen: next.chosen == index, isEnabled: next.isEnabled)
        }
        for button in buttons { rows.children.append(button) }
        if next.isSending {
            let words = Self.note(L10n.string("Sending your answer…"))
            rows.children.append(ConversationStyle.line(ConversationStyle.spinner(size: 12), words))
        } else if let problem = next.problem {
            rows.children.append(Self.note(problem))
            guard next.waitsHere else { return }
            recovery = [
                ConversationStyle.grayButton(L10n.string("Send the same answer again")) { [doors] in doors.retry() },
                ConversationStyle.grayButton(L10n.string("Stop waiting")) { [doors, reply] in
                    guard let id = reply.pending?.requestID else { return }
                    doors.ask(.stopWaiting(id)) { reply.discard(requestID: id) }
                }
            ]
            rows.children.append(WrappingRow(spacing: 6, recovery).view)
        }
    }

    private static func note(_ words: String) -> TextBlock {
        ConversationStyle.prose(words, size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
    }

    private func row(_ option: String, index: Int, isChosen: Bool, isEnabled: Bool) -> Button {
        let content = Grid()
        content.columnSpacing = 8
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star])
        let mark = ComposerParts.glyph(isChosen ? "\u{EC61}" : ConversationStyle.Glyph.circle, size: 13,
                                       color: isChosen ? WindowsTheme.accent : WindowsTheme.secondaryText)
        mark.verticalAlignment = .center
        content.children.append(mark)
        let words = ConversationStyle.prose(option, size: ConversationStyle.calloutSize, semibold: isChosen, selectable: false)
        try? Grid.setColumn(words, 1)
        content.children.append(words)
        let button = Button()
        ComposerParts.styleFlat(button, rest: (isChosen ? WindowsTheme.selectedFill : WindowsTheme.subtleFill).brush, radius: 8)
        button.content = content
        button.padding = Thickness(left: 10, top: 7, right: 10, bottom: 7)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.isEnabled = isEnabled
        try? AutomationProperties.setName(button, option)
        if isChosen { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
        button.click.addHandler { [messageID, doors] _, _ in doors.choose(messageID, index) }
        return button
    }
}

@MainActor
enum AgentOptionStatus {
    static func view(_ reply: PersonalAgentOptionReply, showsQuestion: Bool,
                     ask: @escaping AgentOptionQuestion.Ask) -> Grid {
        var buttons: [FrameworkElement] = []
        if reply.needsRecovery {
            buttons.append(ConversationStyle.grayButton(L10n.string("Keep as a backup")) {
                ask(.keepUnreadableAnswer) { _ = reply.recoverStorage() }
            })
        } else if reply.storageFailed {
            buttons.append(ConversationStyle.grayButton(L10n.string("Try again")) { _ = reply.retrySave() })
        }
        if let id = reply.pending?.requestID, !showsQuestion {
            buttons.append(ConversationStyle.grayButton(L10n.string("Stop waiting")) {
                ask(.stopWaiting(id)) { reply.discard(requestID: id) }
            })
        }
        for button in buttons { (button as? Control)?.isEnabled = !reply.isSending }
        return AgentParts.line(ConversationStyle.prose(reply.waitingWords, size: ConversationStyle.captionSize, tone: .secondary),
                               buttons: buttons)
    }
}
