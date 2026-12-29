import Foundation
import UWP
import WinUI

@MainActor
final class ConversationPieces {
    struct Piece {
        let source: any Equatable
        let element: UIElement
        let texts: FindableTexts
        var message: ConversationAgentMessage? = nil
    }

    private var kept: [String: Piece] = [:]
    private var used: [String: Piece] = [:]

    func element<Source: Equatable>(_ id: String, from source: Source, keepsTexts: Bool = false,
                                    before: () -> FindableTexts? = { nil }, make: (FindableTexts) -> UIElement?) -> (element: UIElement, texts: FindableTexts)? {
        let id = unused(id)
        if let piece = kept[id], piece.source as? Source == source {
            used[id] = piece
            return (piece.element, piece.texts)
        }
        let texts = (keepsTexts ? (kept[id]?.texts ?? before())?.renewed() : nil) ?? FindableTexts()
        guard let element = make(texts) else { return nil }
        used[id] = Piece(source: source, element: element, texts: texts)
        return (element, texts)
    }

    func message(_ item: ConversationItem, text: String, isCommentary: Bool, isStreaming: Bool,
                 harness: HarnessKind, links: ConversationLinks,
                 answers: ConversationDisclosureChoices) -> ConversationAgentMessage {
        let id = unused("message:" + item.id)
        let own = ConversationAgentMessage.label(item, isCommentary: isCommentary)
        let label = own.isEmpty ? item.unknownPhase ?? "" : own
        let message: ConversationAgentMessage
        if let piece = kept[id], piece.source as? String == label, let kept = piece.message {
            message = kept
            message.show(text, isStreaming: isStreaming)
        } else {
            message = ConversationAgentMessage(text, id: item.id, label: label, isPhase: own.isEmpty,
                                               isSummary: item.isSummary, isStreaming: isStreaming, harness: harness, links: links,
                                               answers: answers)
        }
        used[id] = Piece(source: label, element: message.view, texts: message.texts, message: message)
        return message
    }

    func finishDrawing() {
        kept = used
        used = [:]
    }

    func shows(_ id: String) -> Bool { kept[id] != nil }

    func left() -> [String: Piece] {
        kept.filter { used[$0.key] == nil && ($0.key.hasPrefix("item:") || $0.key.hasPrefix("message:")) }
    }

    func take(_ pieces: [String: Piece]) {
        kept.merge(pieces) { own, _ in own }
    }

    func forget() {
        kept = [:]
    }

    private func unused(_ id: String) -> String {
        var id = id
        while used[id] != nil { id += "+" }
        return id
    }
}

struct ConversationMessageButtons: Equatable {
    var copiesFullResponse = false
    var forks = false
    var restoresFiles = false
}

@MainActor
final class ConversationAgentMessage {
    let view = Grid()
    let texts: FindableTexts
    var questions: WrittenQuestions { markdown.questions }
    private(set) var labelTexts: FindableTexts?
    var details: String? {
        get { texts.menu?.details }
        set { texts.menu?.details = newValue }
    }
    private let actions: StackPanel
    private let time = MessageTimeLabel()
    private var buttons = ConversationMessageButtons()
    private let markdown: GrowingMarkdown
    private let shown: Shown
    private var isStreaming: Bool

    static func label(_ item: ConversationItem, isCommentary: Bool) -> String {
        var words: [String] = []
        if isCommentary { words.append(L10n.string("Commentary")) }
        if item.isSummary { words.append(L10n.string("Summarized")) }
        return words.joined(separator: " · ")
    }

    init(_ text: String, id: String, label: String, isPhase: Bool, isSummary: Bool, isStreaming: Bool, harness: HarnessKind,
         links: ConversationLinks, answers: ConversationDisclosureChoices) {
        let dialect = TranscriptMarkdownDialect(messagesOf: harness)
        let shown = Shown(text)
        self.shown = shown
        self.isStreaming = isStreaming
        texts = FindableTexts()
        texts.menu = MessageTextMenu(details: nil) { dialect.copyText(shown.text) }
        markdown = GrowingMarkdown(id: id, choices: answers, dialect: dialect, texts: texts, links: links)
        markdown.show(text, isStreaming: isStreaming)
        actions = ConversationStyle.row([ConversationStyle.copyButton(L10n.string("Copy response")) {
            dialect.copyText(shown.text)
        }, time.view], spacing: 6)
        actions.margin = Thickness(left: -2, top: 0, right: 0, bottom: 0)
        time.view.margin = Thickness(left: 2, top: 0, right: 0, bottom: 0)
        actions.visibility = isStreaming ? .collapsed : .visible
        let body = StackPanel()
        body.spacing = 4
        if !label.isEmpty {
            let words = isPhase ? ConversationStyle.text(label, size: ConversationStyle.captionSize, tone: .tertiary)
                : ConversationStyle.prose(label, size: ConversationStyle.captionSize, tone: .secondary)
            if isPhase {
                words.fontFamily = ConversationStyle.codeFont()
            } else {
                let labels = FindableTexts()
                labels.menu = texts.menu
                labels.add(words, at: .text, showing: label)
                labelTexts = labels
            }
            if isSummary {
                try? ToolTipService.setToolTip(words, L10n.string(
                    "A summary that came as thinking. Claude's own wording did not come through."))
            }
            body.children.append(words)
        }
        body.children.append(markdown.view)
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(body)
        stack.children.append(actions)
        view.background = ConversationStyle.clear.brush
        view.children.append(stack)
        ConversationStyle.revealOnHover(actions, in: view, time: time)
        try? AutomationProperties.setName(view, harness.displayName)
    }

    func show(_ text: String, isStreaming: Bool) {
        actions.visibility = isStreaming ? .collapsed : .visible
        guard text != shown.text || isStreaming != self.isStreaming else { return }
        shown.text = text
        self.isStreaming = isStreaming
        markdown.show(text, isStreaming: isStreaming)
    }

    func offer(_ buttons: ConversationMessageButtons, sentAt: Date?, make: (ConversationMessageButtons) -> [UIElement]) {
        time.show(sentAt)
        guard buttons != self.buttons else { return }
        self.buttons = buttons
        while actions.children.size > 2 { actions.children.removeAt(1) }
        for button in make(buttons) { actions.children.insertAt(actions.children.size - 1, button) }
    }

    private final class Shown {
        var text: String
        init(_ text: String) { self.text = text }
    }
}
